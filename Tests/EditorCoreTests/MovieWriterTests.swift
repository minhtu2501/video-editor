@preconcurrency import AVFoundation
import os
import Testing
@testable import EditorCore

/// Saves real files and checks what a player would decode from them. One at a time, like the app itself:
/// dozens of saves at once can use up every thread macOS has for reading video, and then none of them moves on.
@Suite(.serialized, .timeLimit(.minutes(5))) struct MovieWriterTests {
    let folder = try! TemporaryFolder()

    private func save(_ clips: [Clip], areas: [Int: CGRect] = [:]) async throws -> DecodedVideo {
        let url = folder.url.appending(path: "result.mp4")
        try? FileManager.default.removeItem(at: url)
        try await MovieWriter.write(try await Assembly(clips), to: url) { _ in }
        return try await DecodedVideo(url, areas: areas)
    }

    private func frames(_ clip: Int, _ range: Range<Int>) -> [Marker] { range.map { Marker(clip: clip, frame: $0) } }

    /// Compressed sound smears a little around a sudden start; 5 ms is far below one picture (33 ms).
    private func expectTones(_ found: [ClosedRange<Double>], _ expected: [ClosedRange<Double>],
                             sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(found.count == expected.count, "\(found)", sourceLocation: sourceLocation)
        for (found, expected) in zip(found, expected) {
            #expect(abs(found.lowerBound - expected.lowerBound) < 0.005, "\(found) not \(expected)", sourceLocation: sourceLocation)
            #expect(abs(found.upperBound - expected.upperBound) < 0.005, "\(found)", sourceLocation: sourceLocation)
        }
    }

    @Test func cutAwayFromAKeyPictureIsExactInPictureAndSound() async throws {
        var clip = try await Fixture(sound: .init(tones: [1.0...1.5])).clip(in: folder)
        clip.keepFromHere(at: CMTime(value: 17, timescale: 30))
        clip.stopKeepingHere(at: CMTime(value: 71, timescale: 30))
        let result = try await save([clip])
        #expect(result.markers == frames(1, 17..<71)) // 71 itself is not kept
        #expect(result.pictureTimes == (0..<54).map { CMTime(value: $0, timescale: 30) })
        #expect(result.duration == CMTime(value: 54, timescale: 30))
        #expect(result.left.count == 54 * 1600)
        expectTones(result.tones(), [1.0 - 17.0 / 30...1.5 - 17.0 / 30])
    }

    @Test func reorderedClipsAndTwoMomentsFromOneClipKeepSoundInStep() async throws {
        var first = try await Fixture(id: 1, sound: .init(tones: [0.5...0.6, 2.5...2.6])).clip(in: folder)
        first.keepFromHere(at: CMTime(value: 60, timescale: 30)); first.stopKeepingHere(at: CMTime(value: 85, timescale: 30))
        first.keepFromHere(at: CMTime(value: 10, timescale: 30)); first.stopKeepingHere(at: CMTime(value: 25, timescale: 30))
        let second = try await Fixture(id: 2, frames: 45, sound: .init(tones: [1.0...1.1])).clip(in: folder)
        var plan = EditPlan(clips: [first, second])
        plan.move(second.id, by: -1)
        let result = try await save(plan.clips)
        #expect(result.markers == frames(2, 0..<45) + frames(1, 10..<25) + frames(1, 60..<85))
        expectTones(result.tones(), [1.0...1.1,
                                     1.5 + 0.5 - 10.0 / 30...1.5 + 0.6 - 10.0 / 30,
                                     2.0 + 2.5 - 2.0...2.0 + 2.6 - 2.0])
    }

    /// Like a video from the web that could not be saved: its pictures are counted 220,999 times a second. When sound is cut
    /// at such times, macOS leaves out some of it, or stops reading for good if the file has the sound scattered between its pictures.
    private func clipWithAnOddClock(soundAt sampleRate: Double) async throws -> Clip {
        let clip = try await Fixture(frameDuration: CMTime(value: 7374, timescale: 220_999), frames: 90,
                                     sound: .init(sampleRate: sampleRate, tones: [0.5...0.6, 2.5...2.6], isScattered: true)).clip(in: folder)
        #expect(try await SourceTracks(url: clip.url).video.load(.naturalTimeScale) == 220_999)
        return clip
    }

    @Test(arguments: [44_100.0, 48_000]) func aVideoWithAnOddClockIsSavedWithItsSoundInStep(sampleRate: Double) async throws {
        var clip = try await clipWithAnOddClock(soundAt: sampleRate)
        let times = clip.pictureStarts
        clip.moments = [Moment(start: times[10], end: times[40]), Moment(start: times[40], end: times[89])]
        let video = try await MovieSaver.save([clip], to: .init(folder: folder.url, name: "odd"), patience: 5, progress: { _ in }) { _ in }
        let result = try await DecodedVideo(video.url)
        #expect(result.markers.count == 79 && result.left.count == 79 * 1600)
        let first = times[10].seconds, second = times[40].seconds - 1 // where the first part, which lasts 30 pictures, is over
        expectTones(result.tones(), [0.5 - first...0.6 - first, 2.5 - second...2.6 - second])
    }

    /// Each part begins where its picture does, so whatever is rounded never adds up. Five minutes, in 400 parts that
    /// follow each other in the clip without a gap. Only the plan for it is looked at, nothing is saved.
    @Test(arguments: [44_100.0, 48_000]) func roundingTheSoundNeverAddsUpOrOpensAGap(sampleRate: Double) async throws {
        var clip = try await clipWithAnOddClock(soundAt: sampleRate)
        let times = clip.pictureStarts, sample = CMTime(value: 1, timescale: 48_000), half = CMTime(value: 1, timescale: 96_000)
        clip.moments = [(0, 7), (7, 31), (31, 50), (50, 89)].map { Moment(start: times[$0], end: times[$1]) }
        let assembly = try await Assembly(Array(repeating: clip, count: 100))
        func parts(_ type: AVMediaType) -> [CMTimeMapping] {
            assembly.composition.tracks(withMediaType: type)[0].segments.filter { !$0.isEmpty }.map(\.timeMapping)
        }
        let pictures = parts(.video), sounds = parts(.audio)
        #expect(pictures.count == 400 && sounds.count == 400)
        for (picture, sound) in zip(pictures, sounds) {
            #expect(sound.target.start == picture.target.start)
            #expect(sound.target.duration == sound.source.duration) // neither faster nor slower
            for time in [sound.source.start, sound.source.end, sound.target.end] {
                #expect(CMTimeConvertScale(time, timescale: sample.timescale, method: .default) == time)
            }
            #expect(CMTimeAbsoluteValue(sound.source.start - picture.source.start) <= half)
            #expect(CMTimeAbsoluteValue(sound.source.end - picture.source.end) <= half)
        }
        for (sound, next) in zip(sounds, sounds.dropFirst()) {
            // Up to a picture of silence is there by intention, because parts last whole pictures. There is no overlap.
            #expect(sound.target.end <= next.target.start && next.target.start - sound.target.end < Assembly.frameDuration)
        }
    }

    /// The picture at the edge of a part is the one the finished video begins or ends with, whatever the rhythm of the clip.
    @Test(arguments: [(60, false), (50, false), (30, false), (25, false), (600, true)], [0, 7, 13])
    func theEdgesShowTheFirstAndTheLastPictureOfTheSavedVideo(rate: (perSecond: Int32, isUneven: Bool), offset: Int) async throws {
        let fixture = rate.isUneven ? Fixture(frameDuration: CMTime(value: 10, timescale: 600), frames: 80, stretch: Fixture.phoneRhythm)
            : Fixture(frameDuration: CMTime(value: 1, timescale: rate.perSecond), frames: Int(rate.perSecond) * 5 / 2)
        let edges = fixture.pictureEdges
        var clip = try await fixture.clip(in: folder)
        // Begins between two pictures of the result, seen from the start of the clip, unless the offset is 0.
        // An even and an odd number of pictures: of 60 a second only every other one is saved.
        clip.keepFromHere(at: edges[offset]); clip.stopKeepingHere(at: edges[offset + 20])
        clip.keepFromHere(at: edges[offset + 25]); clip.stopKeepingHere(at: edges[offset + 48])
        let whole = try await Assembly([Clip(media: clip.media, duration: clip.duration, pictureStarts: clip.pictureStarts)])
        let pictures = AVAssetImageGenerator(asset: whole.composition)
        pictures.videoComposition = whole.videoComposition
        pictures.requestedTimeToleranceBefore = .zero
        pictures.requestedTimeToleranceAfter = .zero
        for moment in clip.moments {
            var alone = clip
            alone.moments = [moment]
            let saved = try await save([alone]).markers
            #expect(Marker(reading: try await pictures.image(at: clip.picture(at: .start, of: moment)).image) == saved.first)
            #expect(Marker(reading: try await pictures.image(at: clip.picture(at: .end, of: moment)).image) == saved.last)
        }
        // Joined, every part still begins with a picture of its own.
        let last = try #require(clip.moments.last)
        #expect(try await save([clip]).markers.last == Marker(reading: try await pictures.image(at: clip.picture(at: .end, of: last)).image))
    }

    @Test func missedEndMarkSavesToTheEndOfTheClip() async throws {
        var clip = try await Fixture().clip(in: folder)
        clip.keepFromHere(at: CMTime(value: 50, timescale: 30))
        #expect(try await save([clip]).markers == frames(1, 50..<90))
    }

    @Test func undoneCutIsNotSaved() async throws {
        let clip = try await Fixture(frames: 30).clip(in: folder)
        var session = EditSession()
        session.change { $0.clips = [clip] }
        session.change { $0[clip.id]?.keepFromHere(at: CMTime(value: 20, timescale: 30)) }
        session.undo()
        #expect(try await save(session.plan.clips).markers == frames(1, 0..<30))
    }

    @Test func shortestMomentIsASinglePicture() async throws {
        var clip = try await Fixture(sound: .init()).clip(in: folder)
        clip.keepFromHere(at: CMTime(value: 41, timescale: 30))
        clip.stopKeepingHere(at: CMTime(value: 42, timescale: 30))
        let result = try await save([clip])
        #expect(result.markers == frames(1, 41..<42))
        #expect(result.left.count == 1600)
    }

    @Test func silentClipBetweenSoundsStaysSilentAndDoesNotShiftWhatFollows() async throws {
        let loud = try await Fixture(id: 1, frames: 30, sound: .init(tones: [0.5...0.7])).clip(in: folder)
        let silent = try await Fixture(id: 2, frames: 30).clip(in: folder)
        let result = try await save([silent, loud, silent, loud, silent])
        #expect(result.markers.count == 150)
        #expect(result.left.count == 150 * 1600)
        expectTones(result.tones(), [1.5...1.7, 3.5...3.7])
    }

    @Test func clipsWithoutAnySoundStillGetASilentSoundtrack() async throws {
        let result = try await save([try await Fixture(frames: 30).clip(in: folder)])
        #expect(result.left.count == 48_000)
        #expect(result.left.allSatisfy { $0 == 0 })
    }

    @Test func soundThatEndsBeforeThePictureIsFollowedBySilence() async throws {
        let clip = try await Fixture(id: 1, frames: 60, sound: .init(tones: [0.2...0.4], length: 0.5)).clip(in: folder)
        let result = try await save([clip, clip])
        #expect(result.markers.count == 120)
        expectTones(result.tones(), [0.2...0.4, 2.2...2.4])
    }

    @Test func clipTimeStartsAtTheFirstPictureWhenSoundStartsEarlier() async throws {
        var clip = try await Fixture(sound: .init(tones: [1.0...1.2]), pictureDelay: CMTime(value: 12, timescale: 30)).clip(in: folder)
        clip.keepFromHere(at: CMTime(value: 6, timescale: 30))
        let result = try await save([clip])
        #expect(result.markers == frames(1, 6..<90))
        expectTones(result.tones(), [1.0 - 18.0 / 30...1.2 - 18.0 / 30])
    }

    @Test(arguments: [(1.0, 24.0), (1, 25), (1001, 30_000), (1, 60)])
    func otherSteadyRhythmsBecomeThirtyPicturesPerSecondWithoutDrifting(value: Double, scale: Double) async throws {
        let frameDuration = CMTime(value: CMTimeValue(value), timescale: CMTimeScale(scale))
        let count = Int((3 / frameDuration.seconds).rounded())
        var clip = try await Fixture(frameDuration: frameDuration, frames: count,
                                     sound: .init(tones: [2.0...2.2])).clip(in: folder)
        clip.keepFromHere(at: CMTimeMultiply(frameDuration, multiplier: 7))
        let result = try await save([clip, clip])
        let kept = CMTimeMultiply(frameDuration, multiplier: Int32(count - 7))
        let pictures = Int(CMTimeConvertScale(kept, timescale: 30, method: .roundTowardPositiveInfinity).value)
        #expect(result.markers.count == 2 * pictures)
        for (index, marker) in result.markers.enumerated() {
            let time = Double(index % pictures) / 30
            #expect(marker.frame == 7 + Int((time / frameDuration.seconds + 1e-6).rounded(.down)), "at \(index)")
        }
        let tone = 2.0 - 7 * frameDuration.seconds, second = Double(pictures) / 30 + tone
        expectTones(result.tones(), [tone...tone + 0.2, second...second + 0.2])
    }

    /// Part lengths in 25-per-second pictures, and how many 30-per-second pictures each becomes.
    @Test(arguments: [(1, 2), (3, 4), (7, 9)])
    func pictureAndSoundChangeTogetherWhenAPartEndsBetweenTwoPictures(length: Int32, pictures: Int) async throws {
        let rhythm = CMTime(value: 1, timescale: 25)
        var clips: [Clip] = []
        for id in 1...3 {
            var clip = try await Fixture(id: id, frameDuration: rhythm, frames: 40,
                                         sound: .init(isAAC: false, tones: [0...2], pitch: Double(id) * 1000)).clip(in: folder)
            clip.keepFromHere(at: CMTimeMultiply(rhythm, multiplier: 10))
            clip.stopKeepingHere(at: CMTimeMultiply(rhythm, multiplier: 10 + length))
            clips.append(clip)
        }
        let result = try await save(clips)
        let shown = (0..<pictures).map { 10 + $0 * 25 / 30 }
        #expect(result.markers == (1...3).flatMap { id in shown.map { Marker(clip: id, frame: $0) } })
        #expect(result.left.count == 3 * pictures * 1600)
        // Sound starts with its first picture, ends where the part ends, and the rest of the last picture is silent.
        let starts = (0..<3).map { Double($0 * pictures) / 30 }
        expectTones(result.tones(), starts.map { $0...$0 + Double(length) / 25 })
        for (index, start) in starts.enumerated() {
            let middle = start + Double(length) / 50
            #expect(abs(result.pitch(at: middle) - Double(index + 1) * 1000) < 150, "\(result.pitch(at: middle))")
        }
    }

    /// A gap of ten seconds and a bit: the clip before it ends inside a picture, and then comes a photo. The first moment of what
    /// follows is there, in what the mix hands over and in the file alike. Lengths are in 25-per-second pictures.
    @Test(arguments: zip([1, 3, 3, 7], [44_100.0, 48_000, 44_100, 48_000]))
    func nothingIsLostAfterALongGapAndABit(length: Int32, sampleRate: Double) async throws {
        let rhythm = CMTime(value: 1, timescale: 25), small = CGSize(width: 160, height: 90)
        var clips: [Clip] = []
        for id in 1...3 {
            var clip = try await Fixture(id: id, size: small, frameDuration: rhythm, frames: 40,
                                         sound: .init(sampleRate: sampleRate, isAAC: false, tones: [0...2], pitch: Double(id) * 1000)).clip(in: folder)
            clip.keepFromHere(at: CMTimeMultiply(rhythm, multiplier: 10))
            clip.stopKeepingHere(at: CMTimeMultiply(rhythm, multiplier: 10 + length))
            var photo = Clip(photo: try Fixture(size: small).writePhoto(in: folder))
            photo.duration = CMTime(value: 10, timescale: 1)
            clips += [clip, photo]
        }
        let schedule = Schedule(EditPlan(clips: clips, look: .plain)), begins = [0, 2, 4].map { schedule.entries[$0].first * 1600 }
        let short = (Int(length) * 1920 + 1599) / 1600 * 1600 - Int(length) * 1920
        #expect((640...1280).contains(short) && begins[1] - Int(length) * 1920 == 480_000 + short)
        // The last piece of silence is no shorter than what is left alone.
        let assembly = try await Assembly(clips), pieces = assembly.composition.tracks(withMediaType: .audio)[0].segments.map(\.timeMapping.target)
        #expect(pieces.count == 5 && [1, 3].allSatisfy { pieces[$0].duration > CMTime(value: 10, timescale: 1) })
        for gap in stride(from: 24_000, through: 3_000_000, by: 7_919) {
            var left = CMTime(value: CMTimeValue(gap), timescale: 48_000)
            while left > .zero {
                let piece = Silence.piece(of: left)
                #expect(piece >= Silence.leastGap && piece <= Silence.length && piece <= left)
                left = left - piece
            }
        }
        let mixed = try await mixedSound(of: assembly), saved = try await save(clips).left
        try #require(saved.count == schedule.pictureCount * 1600 && mixed.count >= begins[2] + Int(length) * 1920 - 240)
        for (index, begin) in begins.enumerated() {
            for (name, sound) in [("mixed", mixed), ("saved", saved)] {
                let first = try #require((max(begin - 4800, 0)..<begin + 4800).first { abs(sound[$0]) > 0.2 }, "\(name) \(index)")
                // 1 ms, and 5 for compressed sound.
                #expect(abs(first - begin) < (name == "mixed" ? 48 : 240), "\(name) \(index): \(first - begin)")
                let part = sound[begin + 240..<begin + Int(length) * 1920 - 240]
                #expect(strength(of: Double(index + 1) * 1000, in: part) > 0.4, "\(name) \(index)")
                // And before it nothing, however long the gap. Compressed sound smears a little around a sudden start.
                let room = name == "saved" ? 2400 : 48, silent = (index == 0 ? 0 : begins[index - 1] + Int(length) * 1920) + room
                let heard = (silent..<max(silent, begin - room)).filter { abs(sound[$0]) > 0.02 }
                #expect(heard.isEmpty, "\(name) \(index): \(heard.count) loud samples in the gap, from \((heard.first ?? 0) - begin) to \((heard.last ?? 0) - begin)")
            }
        }
    }

    /// Many programs round a file's length to 1/1000 s, which turns 20 pictures into slightly more than 20.
    @Test(arguments: [20, 10])
    func aRoundedFileLengthDoesNotAddAPicture(frames: Int) async throws {
        let url = try await Fixture(frames: frames, sound: .init(tones: [0.1...0.2]), lengthScale: 1000).write(in: folder)
        let clip = try await Clip(at: url)
        #expect(clip.duration != CMTime(value: CMTimeValue(frames), timescale: 30))
        let result = try await save([clip, clip, clip])
        #expect(result.markers == (1...3).flatMap { _ in self.frames(1, 0..<frames) })
        expectTones(result.tones(), (0..<3).map { Double($0 * frames) / 30 }.map { $0 + 0.1...$0 + 0.2 })
    }

    /// Every length from a cut at picture 23, so the last picture of the result is hit at many different places.
    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 30])
    func unevenPicturesAppearWhenTheyShouldAndNothingAfterTheEndGetsIn(length: Int) async throws {
        let sound = Fixture.Sound(isAAC: false, tones: [0...9], delay: 1.137)
        let fixture = Fixture(frameDuration: CMTime(value: 10, timescale: 600), frames: 80, sound: sound, stretch: Fixture.phoneRhythm)
        let edges = fixture.pictureEdges, start = edges[23], end = edges[23 + length]
        var clip = try await Clip(at: fixture.write(in: folder))
        clip.keepFromHere(at: start)
        clip.stopKeepingHere(at: end)
        let result = try await save([clip, clip])

        let pictures = Int(((end - start).seconds * 30 - 0.06).rounded(.up))
        let shown = (0..<pictures).map { index in
            let time = start + CMTime(value: CMTimeValue(index), timescale: 30)
            return Marker(clip: 1, frame: edges.lastIndex { $0 <= time }!)
        }
        #expect(result.markers == shown + shown)
        #expect(!result.markers.contains(Marker(clip: 1, frame: 23 + length)))
        let soundStart = 1.137 - start.seconds, partEnd = (end - start).seconds, second = Double(pictures) / 30
        expectTones(result.tones(), soundStart > partEnd ? [] : [soundStart...partEnd, second + soundStart...second + partEnd])
    }

    @Test func soundJustAfterTheEndMarkIsNotHeard() async throws {
        let rhythm = CMTime(value: 1, timescale: 25)
        var clip = try await Fixture(frameDuration: rhythm, frames: 50, sound: .init(isAAC: false, tones: [0.44...2])).clip(in: folder)
        clip.keepFromHere(at: CMTimeMultiply(rhythm, multiplier: 4))
        clip.stopKeepingHere(at: CMTimeMultiply(rhythm, multiplier: 11))
        let result = try await save([clip, clip])
        #expect(result.markers.count == 18)
        #expect(result.left.map(abs).max()! < 0.001)
    }

    @Test(arguments: [(44_100.0, 1, true), (44_100, 2, false), (48_000, 1, false), (22_050, 2, true)])
    func everySupportedSoundBecomes48kStereo(rate: Double, channels: Int, isAAC: Bool) async throws {
        let odd = try await Fixture(id: 1, frames: 30, sound: .init(sampleRate: rate, channels: channels, isAAC: isAAC,
                                                                   tones: [0.5...0.7])).clip(in: folder)
        let usual = try await Fixture(id: 2, frames: 30, sound: .init(tones: [0.5...0.7])).clip(in: folder)
        let result = try await save([odd, usual, odd])
        for (channel, pitches) in [(result.left, [1000.0, 1000, 1000]),
                                   (result.right, channels == 1 ? [1000, 1500, 1000] : [1500, 1500, 1500])] {
            expectTones(result.tones(in: channel), [0.5...0.7, 1.5...1.7, 2.5...2.7])
            for (second, pitch) in pitches.enumerated() {
                #expect(abs(result.pitch(at: Double(second) + 0.6, in: channel) - pitch) < 60)
            }
        }
    }

    @Test func soundThatStartsAfterThePictureKeepsItsPlace() async throws {
        let sound = Fixture.Sound(tones: [0...0.6, 1.0...1.2], delay: 0.5)
        var clip = try await Fixture(frames: 60, sound: sound).clip(in: folder)
        clip.keepFromHere(at: CMTime(value: 6, timescale: 30))
        expectTones(try await save([clip, clip]).tones(), [0.3...0.4, 0.8...1.0, 2.1...2.2, 2.6...2.8])
    }

    @Test func otherShapesArePaddedNotCropped() async throws {
        // These clip and picture numbers have white squares in all four corners.
        var clips = [try await Fixture(id: 9, size: CGSize(width: 1280, height: 540), frames: 10).clip(in: folder),
                     try await Fixture(id: 15, size: CGSize(width: 640, height: 480), frames: 10,
                                       codec: .hevc, fileType: .mp4).clip(in: folder),
                     try await Fixture(id: 11, frames: 10).clip(in: folder)]
        for index in clips.indices { clips[index].keepFromHere(at: CMTime(value: 9, timescale: 30)) }
        let result = try await save(clips, areas: [9: CGRect(x: 0, y: 135, width: 1920, height: 810),
                                                   15: CGRect(x: 240, y: 0, width: 1440, height: 1080)])
        #expect(result.markers == [9, 15, 11].map { Marker(clip: $0, frame: 9) })
        #expect(result.cornersFit == [true, true, true])
    }

    static let landscape = CGSize(width: 1920, height: 1080), upright = CGSize(width: 1080, height: 1920)

    /// One picture that looks different in every turned or mirrored position and has white squares in all four corners.
    private func corners(_ clip: Int, _ size: CGSize, turns: Int = 0, mirrored: Bool = false, frames: Int = 10,
                         keeping first: Int = 9) async throws -> Clip {
        var clip = try await Fixture(id: clip, size: size, turns: turns, mirrored: mirrored, frames: frames).clip(in: folder)
        clip.keepFromHere(at: CMTime(value: CMTimeValue(first), timescale: 30))
        return clip
    }
    private let wide = CGSize(width: 640, height: 360), tall = CGSize(width: 360, height: 640)

    @Test(arguments: 0..<4, [false, true])
    func everyWayOfHoldingThePhoneIsShownUpright(turns: Int, mirrored: Bool) async throws {
        for (shape, expected) in [(wide, Self.landscape), (tall, Self.upright)] {
            let result = try await save([corners(11, shape, turns: turns, mirrored: mirrored)])
            #expect(result.size == expected)
            #expect(result.markers == [Marker(clip: 11, frame: 9)])
            #expect(result.cornersFit == [true])
        }
    }

    /// Where a picture of the other orientation sits in the finished one.
    static let tallInLandscape = CGRect(x: 656.25, y: 0, width: 607.5, height: 1080)
    static let wideInUpright = CGRect(x: 0, y: 656.25, width: 1080, height: 607.5)

    @Test func mixedClipsFollowTheOrientationThatIsShownLongest() async throws {
        let wideClip = try await corners(11, wide), tallClip = try await corners(13, tall, turns: 1)
        let markers = [11: Marker(clip: 11, frame: 9), 13: Marker(clip: 13, frame: 9)]
        for (order, expected) in [([13, 11, 11], Self.landscape), ([13, 11], Self.landscape), ([11, 13, 13], Self.upright)] {
            let areas = expected == Self.landscape ? [13: Self.tallInLandscape] : [11: Self.wideInUpright]
            let result = try await save(order.map { $0 == 11 ? wideClip : tallClip }, areas: areas)
            #expect(result.size == expected, "\(order)")
            #expect(result.markers == order.map { markers[$0]! })
            #expect(result.cornersFit.allSatisfy { $0 }, "\(order)")
        }
    }

    @Test func onlyKeptPartsCountForTheOrientation() async throws {
        let long = try await corners(11, wide, frames: 90, keeping: 88), short = try await corners(13, tall, keeping: 7)
        #expect(try await save([long, short], areas: [11: Self.wideInUpright]).size == Self.upright)
    }

    private func photo(_ id: Int, _ size: CGSize, turns: Int = 0, mirrored: Bool = false, seconds: Int) async throws -> Clip {
        var clip = try await Clip(at: Fixture(id: id, size: size, turns: turns, mirrored: mirrored).writePhoto(in: folder))
        while clip.duration.seconds > Double(seconds) { clip.showLonger(by: -1) }
        while clip.duration.seconds < Double(seconds) { clip.showLonger(by: 1) }
        return clip
    }

    @Test(arguments: 0..<4, [false, true])
    func photosAreShownUprightAndWhole(turns: Int, mirrored: Bool) async throws {
        for (shape, expected) in [(wide, Self.landscape), (tall, Self.upright)] {
            let result = try await save([photo(11, shape, turns: turns, mirrored: mirrored, seconds: 2)])
            #expect(result.size == expected)
            #expect(result.markers == Array(repeating: Marker(clip: 11, frame: 9), count: 60))
            #expect(result.cornersFit.allSatisfy { $0 })
            #expect(result.left.count == 96_000 && result.left.allSatisfy { $0 == 0 })
        }
    }

    @Test func photosAndVideosFollowEachOtherWithTheSoundInPlace() async throws {
        let video = try await Fixture(id: 2, frames: 30, sound: .init(tones: [0.2...0.4])).clip(in: folder)
        let clips = [try await photo(13, tall, turns: 1, seconds: 2), video, try await photo(11, wide, seconds: 3), video,
                     try await photo(9, wide, seconds: 2), try await photo(15, wide, seconds: 2)]
        let result = try await save(clips, areas: [13: Self.tallInLandscape])
        func shown(_ id: Int, _ seconds: Int) -> [Marker] { Array(repeating: Marker(clip: id, frame: 9), count: seconds * 30) }
        #expect(result.size == Self.landscape)
        #expect(result.markers == shown(13, 2) + frames(2, 0..<30) + shown(11, 3) + frames(2, 0..<30) + shown(9, 2) + shown(15, 2))
        #expect(result.pictureTimes == (0..<330).map { CMTime(value: $0, timescale: 30) })
        #expect(result.duration == CMTime(value: 11, timescale: 1))
        #expect(result.left.count == 11 * 48_000)
        expectTones(result.tones(), [2.2...2.4, 6.2...6.4])
    }

    @Test func photosCountForTheOrientationAsLongAsTheyAreShown() async throws {
        let video = try await corners(11, wide, frames: 90, keeping: 0)
        #expect(try await save([video, photo(13, tall, seconds: 4)], areas: [11: Self.wideInUpright]).size == Self.upright)
        #expect(try await save([video, photo(13, tall, seconds: 3)], areas: [13: Self.tallInLandscape]).size == Self.landscape)
    }

    @Test func photoThatWentAwayIsMissing() async throws {
        let clip = try await photo(11, wide, seconds: 2)
        try FileManager.default.removeItem(at: clip.url)
        await #expect(throws: ClipProblem.missing) { try await save([clip]) }
    }

    /// Six upright parts of 0.04 s are on screen for two pictures each, which is longer than nine landscape pictures.
    @Test func theOrientationFollowsWhatIsReallyOnScreen() async throws {
        var parts = try await Fixture(id: 13, size: tall, frameDuration: CMTime(value: 40, timescale: 1000), frames: 20).clip(in: folder)
        for index in 0..<6 {
            parts.keepFromHere(at: parts.pictureStarts[index * 3])
            parts.stopKeepingHere(at: parts.pictureStarts[index * 3 + 1])
        }
        let landscape = try await corners(11, wide, frames: 18, keeping: 9)
        #expect(parts.keptDuration < landscape.keptDuration)
        #expect(try await save([parts, landscape], areas: [11: Self.wideInUpright]).size == Self.upright)
    }

    /// Newer iPhones store their sound twice: around the listener, which few apps can play, and as plain stereo. The stereo
    /// one is switched off and marked as standing in for the other.
    @Test(arguments: [true, false])
    func iPhoneSpatialSoundUsesItsStereoVersion(belongTogether: Bool) async throws {
        let spatial = try await Fixture(id: 1, frames: 30, sound: .init(channels: 4, isAAC: false, tones: [0.1...0.2])).write(in: folder)
        let stereo = try await Fixture(id: 2, frames: 30, sound: .init(isAAC: false, tones: [0.3...0.4])).write(in: folder)
        let url = try edit(try await combine([(spatial, true), (stereo, false)], in: folder), in: folder) {
            for track in $0.tracks(withMediaType: .audio) { track.alternateGroupID = belongTogether ? 1 : 0 }
        }
        guard belongTogether else {
            await #expect(throws: ClipProblem.unsupported) { try await Clip(at: url) }
            return
        }
        let result = try await save([try await Clip(at: url)])
        #expect(result.markers == frames(1, 0..<30))
        expectTones(result.tones(), [0.3...0.4])
    }

    /// A player shows and plays the first track that is switched on, so that is the one to keep.
    @Test(arguments: [[true, true], [false, true]])
    func theFirstTrackThatIsSwitchedOnIsUsed(enabled: [Bool]) async throws {
        let first = try await Fixture(id: 1, frames: 15, sound: .init(isAAC: false, tones: [0.1...0.2])).write(in: folder)
        let second = try await Fixture(id: 2, frames: 15, sound: .init(isAAC: false, tones: [0.3...0.4])).write(in: folder)
        let clip = try await Clip(at: combine([(first, enabled[0]), (second, enabled[1])], in: folder))
        let result = try await save([clip])
        let usesSecond = enabled == [false, true]
        #expect(result.markers == frames(usesSecond ? 2 : 1, 0..<15))
        expectTones(result.tones(), [usesSecond ? 0.3...0.4 : 0.1...0.2])
    }

    /// The other side goes on writing all the time, and nothing that is called ever fails to come back.
    @Test(arguments: [AVMediaType.video, .audio]) func aSideThatNeverHasRoomAgainIsStuck(side: AVMediaType) async throws {
        let assembly = try await Assembly([try await Fixture(frames: 300, sound: .init()).clip(in: folder)])
        let url = folder.url.appending(path: "result.mp4"), hasEnded = OSAllocatedUnfairLock(initialState: false), other = LastTime()
        await #expect(throws: Attempt.Stuck.self) {
            try await Attempt.run(patience: 3) { attempt in
                defer { hasEnded.withLock { $0 = true } }
                try await MovieWriter.write(assembly, to: url, for: attempt, hasRoom: {
                    guard $0.mediaType != side, $0.isReadyForMoreMediaData else { return false }
                    usleep(250_000) // slowly enough that there is more to write all the time
                    other.now()
                    return true
                })
            }
        }
        #expect(other.age < .seconds(1.5)) // so it was not everything that had stopped
        try await waitUntil { hasEnded.withLock { $0 } } // until it has let go of the file
    }

    private final class LastTime: @unchecked Sendable {
        private let lock = NSLock()
        private var last = ContinuousClock.now
        func now() { lock.withLock { last = .now } }
        var age: Duration { lock.withLock { last.duration(to: .now) } }
    }

    /// Pictures as busy as they get, so that nothing but the settings keeps the file small.
    @Test func aBusyVideoStaysSmallEnoughToSend() async throws {
        let seconds = 4
        let clip = try await noise(seconds: seconds)
        let url = folder.url.appending(path: "small.mp4")
        try await MovieWriter.write(try await Assembly([clip]), to: url) { _ in }
        let bitRate = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) * 8 / seconds
        // The first pictures of a video take more than their share, which only shows in one as short as this.
        #expect(bitRate < 4_500_000, "\(bitRate)")
        #expect(bitRate > 2_500_000, "\(bitRate)") // the source really was hard to keep small
        let original = try clip.url.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        #expect(original * 8 / seconds > 8_000_000)
    }

    /// Grain that changes with every picture.
    private func noise(seconds: Int) async throws -> Clip {
        let url = folder.url.appending(path: "noise.mov"), width = 1920, height = 1080
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var random: UInt64 = 1 // the same grain every time
        for frame in 0..<seconds * 30 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            let picture = try #require(buffer)
            CVPixelBufferLockBaseAddress(picture, [])
            for plane in 0..<2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(picture, plane)!
                let count = CVPixelBufferGetBytesPerRowOfPlane(picture, plane) * CVPixelBufferGetHeightOfPlane(picture, plane)
                memset(base, 128, count)
                guard plane == 0 else { continue }
                let words = base.assumingMemoryBound(to: UInt64.self)
                for index in 0..<count / 8 {
                    random ^= random << 13; random ^= random >> 7; random ^= random << 17
                    words[index] = 0x6060_6060_6060_6060 + (random & 0x1F1F_1F1F_1F1F_1F1F)
                }
            }
            CVPixelBufferUnlockBaseAddress(picture, [])
            try await waitUntil(pause: .milliseconds(1)) { input.isReadyForMoreMediaData }
            #expect(adaptor.append(picture, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return try await Clip(at: url)
    }

    @Test func fileIsAnOrdinaryMP4() async throws {
        _ = try await save([try await Fixture(frames: 30, sound: .init(sampleRate: 44_100, channels: 1)).clip(in: folder)])
        let asset = AVURLAsset(url: folder.url.appending(path: "result.mp4"))
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let picture = try await video.load(.formatDescriptions)[0], sound = try await audio.load(.formatDescriptions)[0]
        #expect(picture.mediaSubType == .h264)
        #expect(picture.dimensions.width == 1920 && picture.dimensions.height == 1080)
        #expect(try await video.load(.nominalFrameRate) == 30)
        #expect(sound.mediaSubType == .mpeg4AAC)
        #expect(sound.audioStreamBasicDescription?.mSampleRate == 48_000)
        #expect(sound.audioStreamBasicDescription?.mChannelsPerFrame == 2)
        #expect(try await video.load(.timeRange) == audio.load(.timeRange))
    }
}
