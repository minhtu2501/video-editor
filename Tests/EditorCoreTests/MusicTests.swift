@preconcurrency import AVFoundation
import Testing
@testable import EditorCore
@testable import VideoEditor

extension Music {
    /// Not measured, so it may be as high as a song can be.
    init(song: Song, gain: Double) { self.init(song: song, gain: gain, height: 1) }
}

/// The song under the video. The songs are made here and are nothing but tones.
@Suite(.serialized, .timeLimit(.minutes(5))) struct MusicTests {
    let folder = try! TemporaryFolder()
    private let second = MovieWriter.sampleRate

    /// `value` gives every sample, the same for both sides.
    private func song(called name: String = "\(UUID()).wav", seconds: Double = 12, sampleRate: Double = 48_000, _ value: (Int) -> Double) throws -> URL {
        let url = folder.url.appending(path: name), isAAC = url.pathExtension == "m4a"
        var settings: [String: Any] = [AVFormatIDKey: isAAC ? kAudioFormatMPEG4AAC : kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2]
        if url.pathExtension == "caf" { settings.merge([AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32]) { $1 } }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(seconds * sampleRate))!
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let value = Float(value(index))
            buffer.floatChannelData![0][index] = value
            buffer.floatChannelData![1][index] = value
        }
        try file.write(from: buffer)
        return url
    }
    private func tone(_ pitch: Double = 400, height: Double = 0.2, at sampleRate: Double = 48_000) -> (Int) -> Double {
        { height * sin(Double($0) * 2 * .pi * pitch / sampleRate) }
    }

    /// Without its sound being looked at first.
    private func untested(_ url: URL, gain: Double = 1) throws -> Music { Music(song: .own(url, try FileStamp(of: url)), gain: gain) }

    private func photo(_ seconds: Int) throws -> Clip {
        var clip = Clip(photo: try Fixture(size: CGSize(width: 160, height: 90)).writePhoto(in: folder))
        clip.duration = CMTime(value: CMTimeValue(seconds), timescale: 1)
        return clip
    }

    private func video(_ seconds: Int, tones: [ClosedRange<Double>]) async throws -> Clip {
        try await Fixture(size: CGSize(width: 160, height: 90), frames: seconds * 30,
                          sound: .init(channels: 1, isAAC: false, tones: tones, pitch: 1000)).clip(in: folder)
    }

    // MARK: The plan

    /// Written by version 1.3, with the names changed.
    @Test func workFromBeforeThereWasMusicHasNone() throws {
        let old = #"""
        {"clips":[{"id":"6C0B1F9E-5B0F-4C39-9C3B-2D7C0E1A0003","media":{"photo":{"_0":"file:///tmp/b.jpg"}},"duration":{"value":5,"timescale":1},
        "pictureStarts":[{"value":0,"timescale":1}],"moments":[]}],
        "look":{"backdrop":"cream","hasFades":true,"hasPhotoMotion":false,"title":"Tết","note":""}}
        """#
        let plan = try JSONDecoder().decode(EditPlan.self, from: Data(old.utf8))
        #expect(plan.music == nil && plan.look.backdrop == .cream && plan.look.title == "Tết" && plan.clips.count == 1)
        #expect(EditPlan(clips: []).music == nil)
    }

    @Test func theMusicIsKeptAndUndoneByItself() throws {
        let own = try untested(song(tone()), gain: 0.7), builtIn = Music(song: .builtIn("gentle-piano"), gain: 1.2)
        for music in [own, builtIn] {
            let plan = EditPlan(clips: [try photo(3)], music: music)
            #expect(try JSONDecoder().decode(EditPlan.self, from: JSONEncoder().encode(plan)) == plan)
        }
        var session = EditSession(EditPlan(clips: [try photo(3)]))
        session.change { $0.music = own }
        session.change { $0.music = builtIn }
        #expect(session.undoesLook)
        #expect(session.undo() == nil && session.plan.music == own)
        #expect(session.undoesLook)
        session.undo()
        #expect(session.plan.music == nil && !session.canUndo)
    }

    /// Work that says something impossible about the music is not opened, like any other damaged one.
    @MainActor @Test func damagedMusicIsNoticed() throws {
        let file = folder.url.appending(path: "support/unfinished.json")
        for (gain, height, isFine) in [(1.0, 0.7, true), (0.0, 0.7, false), (90.0, 0.7, false), (1, 3, false), (1, -1, false)] {
            let work = UnfinishedWork(file: file)
            try work.keep(EditPlan(clips: [try photo(3)], music: Music(song: .builtIn("a"), gain: gain, height: height)))
            work.handOver()
            let found = UnfinishedWork(file: file).find()
            #expect((found == .unreadable) == !isFine, "\(gain), \(height)")
            try FileManager.default.removeItem(at: file)
        }
    }

    // MARK: When it plays

    /// In samples: the video, the song, and when each round begins.
    private static let rounds: [(Int, Int, [Int])] = [
        (480_000, 960_000, [0]), (960_000, 960_000, [0]), // shorter, and just as long
        (960_001, 960_000, [0, 864_000]), // the next one begins 2 seconds before the end
        (4_800_000, 960_000, [0, 864_000, 1_728_000, 2_592_000, 3_456_000, 4_320_000]),
        (600_000, 240_000, [0, 180_000, 360_000]), // of 5 seconds, only a quarter is shared
    ]

    @Test(arguments: rounds) func aShortSongBeginsAgain(count: Int, length: Int, starts: [Int]) {
        let bed = MusicBed(under: count, songOf: length, gain: 1, talks: [])
        #expect(bed.rounds.map(\.start) == starts)
        #expect(bed.rounds.last?.end == count)
        #expect(bed.rounds.dropLast().allSatisfy { $0.count == length })
        // Never a third one at the same time, because there are only two tracks.
        #expect(zip(bed.rounds, bed.rounds.dropFirst(2)).allSatisfy { $0.end < $1.start })
        for index in bed.rounds.indices {
            let curve = bed.curve(of: index), round = bed.rounds[index]
            #expect(curve.first == .init(place: round.start, volume: 0) && curve.last?.place == round.end && (curve.last?.volume ?? 1) < 1e-9)
            #expect(zip(curve, curve.dropFirst()).allSatisfy { $0.place < $1.place })
        }
    }

    @Test func itStaysInStepForAnHour() {
        let bed = MusicBed(under: 3600 * second, songOf: 123 * second + 457, gain: 1, talks: [])
        #expect(bed.rounds.enumerated().allSatisfy { $0.element.start == $0.offset * (121 * second + 457) })
    }

    @Test func itComesAndGoesSoftly() {
        func volumes(_ seconds: Double, _ places: [Double]) -> [Double] {
            let bed = MusicBed(under: Int(seconds * Double(second)), songOf: 100 * second, gain: 1, talks: [])
            return places.map { (bed.volume(of: 0, at: Int($0 * Double(second))) / MusicBed.full * 100).rounded() / 100 }
        }
        #expect(volumes(20, [0, 0.75, 1.5, 10, 17.5, 18.75, 20]) == [0, 0.5, 1, 1, 1, 0.5, 0])
        #expect(volumes(6, [0, 0.25, 0.5, 3.9, 6]) == [0, 0.5, 1, 1, 0]) // the end takes a third of it
        #expect(volumes(1, [0, 0.35, 0.65, 1]) == [0, 1, 1, 0])
    }

    /// Where the music has to be low, in seconds of a minute, and how loud it is at some moments: 1 is as loud as it gets, 0 is low.
    private static let talks: [([Range<Double>], [(Double, Double)])] = [
        ([], [(0, 1), (30, 1), (60, 1)]),
        ([20..<30], [(19.4, 1), (19.7, 0.5), (20, 0), (30, 0), (30.5, 0.5), (31, 1), (60, 1)]),
        ([20..<25, 25.5..<30], [(25.2, 0), (31, 1)]), // from one clip into the next
        ([20..<25, 27..<30], [(26, 0), (31, 1)]), // too short to come up
        ([20..<25, 28..<30], [(26.2, 1), (28, 0)]),
        ([0.5..<10], [(0, 0), (10, 0), (11, 1)]), // it does not come up just to go down again
        ([50..<59], [(50, 0), (59, 0), (60, 0)]), ([0..<60], [(0, 0), (30, 0), (60, 0)]),
    ]

    @Test(arguments: talks) func itMakesRoomWithoutGoingUpAndDown(talks: [Range<Double>], levels: [(Double, Double)]) {
        func place(_ time: Double) -> Int { Int((time * Double(second)).rounded()) }
        let bed = MusicBed(under: 60 * second, songOf: 100 * second, gain: 1, talks: talks.map { place($0.lowerBound)..<place($0.upperBound) })
        for (time, wanted) in levels {
            #expect(abs((bed.level(at: place(time)) - MusicBed.low) / (MusicBed.full - MusicBed.low) - wanted) < 0.001, "\(time)")
        }
    }

    /// The song is one steady push without any wave, so every step in it, even of a single sample, can be seen.
    @Test(arguments: [48_000.0, 44_100]) func nobodyHearsWhereItBeginsAgain(sampleRate: Double) async throws {
        let sound = try await SongFile(url: song(seconds: 10, sampleRate: sampleRate) { _ in 0.5 }).sound
        let bed = MusicBed(under: 27 * second, songOf: Int(sound.range.duration.value), gain: 1, talks: [12 * second..<15 * second])
        #expect(bed.rounds.map(\.start) == [0, 8 * second, 16 * second, 24 * second])
        let lanes = try Lanes(), nothing = CMTimeRange(start: .zero, duration: .zero)
        try await lanes.play(bed, of: sound)
        let samples = try mixedSound(of: try lanes.finished(), with: lanes.audioMix(opening: nothing, closing: nothing))
        // Of sound at 44,100, macOS leaves out the last 17 samples of the whole result, where the music is gone already.
        try #require((27 * second - 17...27 * second).contains(samples.count))
        let steps = zip(samples, samples.dropFirst()).map { abs($0 - $1) }
        // This song itself begins with a jump, of which almost nothing is left where the volume starts from nothing: macOS sometimes
        // begins there with the volume it should only have 512 samples later.
        let begins = 0.5 * MusicBed.full * sin(.pi / 2 * 512 / Double(2 * second)) + 0.0002
        for (place, step) in steps.enumerated() where step >= 0.0002 {
            #expect(Double(step) < begins && bed.rounds.contains { ($0.start..<$0.start + 48).contains(place) }, "\(step) at \(place)")
        }
        // Not at the edges of the file itself, where changing 44,100 into 48,000 has nothing to go by.
        for place in stride(from: 1200, to: 27 * second - 1200, by: 2400) {
            let wanted = bed.rounds.indices.filter { bed.rounds[$0].start <= place && place < bed.rounds[$0].end }.reduce(0) { $0 + 0.5 * bed.volume(of: $1, at: place) }
            #expect(abs(Double(samples[place]) - wanted) < 0.002, "\(place)")
        }
    }

    /// One click in every second of the song, and where it comes out. Nothing slides, however often the song begins again.
    @Test(arguments: [48_000.0, 44_100]) func everyRoundIsExactlyInItsPlace(sampleRate: Double) async throws {
        let sound = try await SongFile(url: song(seconds: 10, sampleRate: sampleRate) { $0 % Int(sampleRate) == Int(sampleRate) / 2 ? 0.9 : 0 }).sound
        let bed = MusicBed(under: 60 * second, songOf: Int(sound.range.duration.value), gain: 1, talks: [])
        let lanes = try Lanes(), nothing = CMTimeRange(start: .zero, duration: .zero)
        try await lanes.play(bed, of: sound)
        let samples = try mixedSound(of: try lanes.finished(), with: lanes.audioMix(opening: nothing, closing: nothing))
        try #require(samples.count > 59 * second)
        var found: Set<Int> = []
        for (index, round) in bed.rounds.enumerated() {
            for number in 0..<10 {
                let place = round.start + number * second + second / 2
                guard place < min(round.end, 59 * second), bed.volume(of: index, at: place) > 0.02 else { continue }
                found.insert((place - 5...place + 5).max { abs(samples[$0]) < abs(samples[$1]) }! - place)
            }
        }
        let wanted: Set = [sampleRate == 48_000 ? 0 : 1]
        #expect(found == wanted)
    }

    /// The volume used to be up until the first fade took hold, which let one sample through.
    @Test func noClickWhereTheFirstPartTurnsIntoTheNext() async throws {
        let sound = try await SongFile(url: song { _ in 0.5 }).sound, lanes = try Lanes()
        func pictures(_ first: Int, _ count: Int) -> CMTimeRange {
            CMTimeRange(start: CMTime(value: CMTimeValue(first), timescale: 30), duration: CMTime(value: CMTimeValue(count), timescale: 30))
        }
        for start in [0, 75, 150] {
            if start > 0 { lanes.change() }
            try await lanes.play(pictures(0, 90), of: sound.track, at: pictures(start, 0).start)
            if start > 0 { lanes.soften(pictures(start, 15)) }
        }
        let samples = try mixedSound(of: try lanes.finished(), with: lanes.audioMix(opening: pictures(0, 15), closing: pictures(210, 30)))
        try #require(samples.count == 240 * 1600)
        // macOS sometimes begins a fade with the volume it should only have 512 samples later: here a step of 1 in 50, not of all of it.
        let step = Float(0.5 * 512 / 24_000 + 0.0005)
        let fades = [(0, 15), (75, 15), (150, 15), (210, 30)].map { first, count in first * 1600 - 512..<(first + count) * 1600 + 512 }
        for place in samples.indices.dropFirst() {
            let isFading = fades.contains { $0.contains(place) }, change = abs(samples[place] - samples[place - 1])
            // Everywhere else it stays exactly as it is.
            guard change >= (isFading ? step : 0.0001) || !isFading && abs(samples[place] - 0.5) >= 0.001 else { continue }
            Issue.record("\(samples[place - 1]), then \(samples[place]) at \(place)")
        }
        #expect(samples[24_600..<330_000].allSatisfy { abs($0 - 0.5) < step })
        // Neither where the whole video begins.
        #expect(abs(samples[0]) < 0.001 && abs(samples[12_000] - 0.25) < 0.001)
    }

    // MARK: In a video

    /// Everything a clip can be, with the song as one tone and the clips as another.
    private func variedPlan() async throws -> EditPlan {
        var muted = try await video(4, tones: [0...9])
        muted.isMuted = true
        var plan = EditPlan(clips: [try photo(5), try await video(6, tones: [0...9]), try await video(4, tones: []), muted, try photo(4)],
                            music: try untested(song(seconds: 9, tone()), gain: 0.5))
        plan.look.title = "Biển"
        return plan
    }

    /// How loud the song and the clips are, twenty times a second.
    private func loudness(_ samples: [Float]) -> [(song: Double, clip: Double)] {
        stride(from: 0, to: samples.count - 2399, by: 2400).map {
            (strength(of: 400, in: samples[$0..<$0 + 2400]), strength(of: 1000, in: samples[$0..<$0 + 2400]))
        }
    }

    /// The words, a photo, a clip with sound, a silent one, a muted one and another photo.
    @Test func itIsLowOnlyWhereAClipIsHeard() async throws {
        let plan = try await variedPlan(), schedule = Schedule(plan)
        try #require(schedule.entries.map(\.first) == [0, 90, 225, 390, 495, 600] && schedule.pictureCount == 720)
        let assembly = try await Assembly(plan), sound = loudness(try await mixedSound(of: assembly))
        try #require(sound.count == 480)
        // Fully there from 8.0, and it begins to go at 13.0. Not where two rounds share a moment, each with its own wave.
        let level = MusicBed.level(for: 1, besideClips: 1), full = 0.2 * 0.5 * MusicBed.full * level, low = 0.2 * 0.5 * MusicBed.low * level
        let bed = MusicBed(under: 24 * second, songOf: 9 * second, gain: 0.5, talks: [8 * second..<13 * second])
        #expect(bed.rounds.map(\.start) == [0, 7 * second, 14 * second, 21 * second])
        #expect(sound[30..<139].allSatisfy { abs($0.song - full) < full * 0.02 }, "\(sound[30..<139])")
        #expect(sound[181..<259].allSatisfy { abs($0.song - low) < low * 0.05 && $0.clip > 0.35 }, "\(sound[181..<259])")
        #expect(sound[321..<419].allSatisfy { abs($0.song - full) < full * 0.02 && $0.clip < 0.01 }, "\(sound[321..<419])")
        #expect(sound[479].song < full * 0.05)
        #expect(zip(sound[261..<279], sound[262..<280]).allSatisfy { $0.song < $1.song })
        // Without the music, everything else is the same, only turned down with it so that both fit in.
        var quiet = plan
        quiet.music = nil
        let before = loudness(try await mixedSound(of: Assembly(quiet)))
        #expect(zip(before, sound).allSatisfy { abs($0.clip * level - $1.clip) < 0.005 })
        #expect(assembly.pictureCount == schedule.pictureCount)
    }

    /// What is heard while watching is what is in the saved file, moment by moment.
    @Test func theSavedVideoSoundsLikeThePreview() async throws {
        let plan = try await variedPlan()
        let watched = loudness(try await mixedSound(of: Assembly(plan)))
        let saved = try await MovieSaver.save(plan, to: .init(folder: folder.url, name: "x"))
        let video = try await DecodedVideo(saved.url), heard = loudness(video.left)
        #expect(video.left.count == 24 * second && video.markers.count == 720)
        try #require(watched.count == 480 && heard.count == 480)
        for (index, (one, other)) in zip(watched, heard).enumerated() {
            #expect(abs(one.song - other.song) < 0.006 && abs(one.clip - other.clip) < 0.03, "\(Double(index) / 20) s: \(one), \(other)")
        }
    }

    /// The worst there is: a clip as loud as a file can be, under it a quiet song with single high moments, and two rounds of it
    /// that have theirs at the same time. Nothing is cut off, neither in the mix nor in the file.
    @Test func everythingTogetherFitsIntoTheFile() async throws {
        // A soft knock after one second and one second before the end, which come together in the middle of what two rounds share.
        let knocks = try song(seconds: 10) { [second] in
            let away = Double(min(abs($0 - second), abs($0 - 9 * second)))
            return 0.004 * sin(Double($0) / 8) + 0.99 * exp(-away * away / 800)
        }
        let music = try await Music(at: knocks)
        #expect(music.height > 0.98 && music.height <= 1.0001 && music.gain > 0.95)
        func loud(_ height: Double) async throws -> Clip {
            try await Fixture(size: CGSize(width: 160, height: 90), frames: 330,
                              sound: .init(channels: 1, isAAC: false, isFloat: height > 1, tones: [0...20], pitch: 1000, height: height)).clip(in: folder)
        }
        // The second one is higher than a file with whole numbers could hold.
        for (clips, wanted) in [([try await loud(1), try photo(3)], 0.9), ([try await loud(1.3), try photo(3)], 0.9), ([try photo(14)], 2.0.squareRoot() * MusicBed.full * music.height)] {
            let plan = EditPlan(clips: clips, look: .plain, music: music), mixed = try await mixedSound(of: Assembly(plan))
            let highest = Double(try #require(mixed.map(abs).max()))
            #expect(highest < wanted + 0.005 && highest > wanted - 0.04, "\(highest)")
            let saved = try await MovieSaver.save(plan, to: .init(folder: folder.url, name: "x"))
            #expect(try #require(await DecodedVideo(saved.url).left.map(abs).max()) < 1)
        }
        // Every song that can be chosen, at every moment: the clip at its highest, or one that is too quiet for music to make room.
        for (height, peak) in stride(from: 0.0, through: 1, by: 0.1).flatMap({ height in [0, 1, 1.02, 1.5, 4].map { (height, $0) } }) {
            let level = MusicBed.level(for: height, besideClips: peak), seam = 2.0.squareRoot() * height
            #expect(level * (max(peak, 1) + seam * MusicBed.low) < 0.9001 && level * (Double(SoundTrack.highest) + seam * MusicBed.full) < 0.9001)
        }
    }

    @Test func aVideoWithoutAnySoundGetsMusicToo() async throws {
        let sound = loudness(try await mixedSound(of: Assembly(EditPlan(clips: [try photo(4)], look: .plain, music: untested(song(tone()))))))
        try #require(sound.count == 80)
        #expect(sound[15..<45].allSatisfy { abs($0.song - 0.2 * MusicBed.full) < 0.002 })
        // Parts are picked without it.
        #expect(try await Assembly([photo(4)]).composition.tracks(withMediaType: .audio).isEmpty)
    }

    /// Of clips with sound: which ones are worth making room for.
    @Test func aRoomThatHumsIsNotTalking() async throws {
        func isHeard(_ value: (Int) -> Double) async throws -> Bool {
            let url = try song(seconds: 8, value)
            return try await SongFile(url: url).sound.heard(in: url, stamp: nil).isTalking
        }
        #expect(try await !isHeard { _ in 0 })
        #expect(try await !isHeard(tone(height: 0.005))) // -49 dB
        #expect(try await isHeard(tone(height: 0.02))) // -37 dB, a quiet voice
        let word = try await isHeard { [second] in $0 / second == 6 ? 0.2 * sin(Double($0) / 20) : 0 }
        #expect(word) // the only one, near the end
        // Half of it in one second, half in the next.
        let across = try await isHeard { [second] in abs($0 - 3 * second) < second / 2 ? 0.0135 * sin(Double($0) / 20) : 0 }
        #expect(across)
        #expect(try await isHeard { abs($0 - 100_000) < 20 ? 0.7 : 0 }) // a crack, for which there would be no room
        // Of a very short part all of it counts: here two pictures.
        let url = try song(seconds: 8, tone()), all = try await SongFile(url: url).sound
        let start = CMTime(value: 48_000, timescale: 48_000), two = CMTime(value: 3200, timescale: 48_000)
        let part = SoundTrack(asset: all.asset, track: all.track, range: CMTimeRange(start: start, duration: two))
        #expect(try await part.heard(in: url, stamp: nil).isTalking)
        // The highest sample counts wherever it is, also long after it is clear that somebody talks.
        let late = try song(called: "late.caf", seconds: 8) { $0 == 380_000 ? -1.25 : 0.6 * sin(Double($0) / 20) }
        let heard = try await SongFile(url: late).sound.heard(in: late, stamp: nil)
        #expect(heard.isTalking && abs(heard.peak - 1.25) < 0.001)
    }

    /// A disk that fails or stops for a while, just before the highest moment of a clip. Nothing is made of what was heard until
    /// then, and it is not remembered either.
    @Test func aClipThatWasHeardInPartIsHeardAgain() async throws {
        let clip = try await Fixture(size: CGSize(width: 160, height: 90), frames: 150,
                                     sound: .init(channels: 1, isAAC: false, isFloat: true, tones: [3...4], pitch: 1000, height: 1.3)).clip(in: folder)
        let url = try song(tone()), music = Music(song: .own(url, try FileStamp(of: url)), gain: 1, height: 1)
        let plan = EditPlan(clips: [clip], look: .plain, music: music)
        let movies = folder.url.appending(path: "Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        let fails: @Sendable (Int) throws -> Void = { if $0 > 48_000 { throw CocoaError(.fileReadUnknown) } }
        let stops: @Sendable (Int) throws -> Void = { if $0 > 48_000 { Thread.sleep(forTimeInterval: 4) } }
        for trouble in [fails, stops] {
            try await Music.$patience.withValue(1) {
                try await SoundTrack.$whileHearing.withValue(trouble) {
                    await #expect(throws: SongProblem.clipNotHeard) { try await Assembly(plan) }
                    await #expect(throws: SongProblem.clipNotHeard) { try await MovieSaver.save(plan, to: .init(folder: movies, name: "x")) }
                    // Without music nobody needs to know.
                    _ = try await Assembly(EditPlan(clips: [clip], look: .plain))
                }
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: movies.path).isEmpty)
        // The disk answers again.
        let highest = Double(try #require(try await mixedSound(of: Assembly(plan)).map(abs).max()))
        #expect(highest < 0.905 && highest > 0.75, "\(highest)")
        let saved = try await MovieSaver.save(plan, to: .init(folder: movies, name: "x"))
        #expect(try #require(await DecodedVideo(saved.url).left.map(abs).max()) < 1)
    }

    // MARK: How loud it is

    /// By definition, a tone of 997 Hz as high as it can be on both sides has 0.
    @Test func loudnessIsMeasuredAsTheRuleSays() async throws {
        for (height, wanted) in [(1.0, 0.0), (0.1, -20.0)] {
            var loudness = Loudness()
            try await SongFile(url: song(tone(997, height: height))).sound.readAll { loudness.add($0) }
            let level = try #require(loudness.level)
            #expect(abs(level - wanted) < 0.05)
        }
        // Deep sounds count for less, and a silent half not at all.
        var deep = Loudness(), half = Loudness()
        try await SongFile(url: song(tone(40, height: 0.1))).sound.readAll { deep.add($0) }
        try await SongFile(url: song { [second] in $0 < 6 * second ? 0.1 * sin(Double($0) * 2 * .pi * 997 / 48_000) : 0 }).sound.readAll { half.add($0) }
        let low = try #require(deep.level), loud = try #require(half.level)
        #expect(low < -23 && abs(loud + 20) < 0.3)
    }

    @Test func everySongGetsTheSameLevelWithinLimits() async throws {
        let quiet = try await Music(at: song(tone(997, height: 0.1))).gain
        #expect(abs(quiet - pow(10, 4.0 / 20)) < 0.01)
        let loud = try await Music(at: song(called: "a.m4a", sampleRate: 44_100, tone(997, height: 0.5, at: 44_100))).gain
        #expect(abs(loud - 0.317) < 0.01)
        let least = try await Music(at: song(tone(997, height: 0.005))).gain
        #expect(least == 2)
        #expect(Music.gain(for: 10, peak: 1) == 0.15)
        // A quiet song with a single high moment is not made louder than a file can hold.
        let sparse = try await Music(at: song { $0 == 100_000 ? 0.8 : 0.005 * sin(Double($0) / 8) })
        #expect(abs(sparse.gain - 1.25) < 0.01 && abs(sparse.height - 1) < 0.001)
    }

    // MARK: Songs that cannot be used

    private func problem(with url: URL) async -> SongProblem? {
        do { _ = try await Music(at: url); return nil } catch { return error }
    }

    /// Like the songs that music apps lend: the same sound, but marked as locked.
    private func lockedSong() throws -> URL {
        let url = try song(called: "locked.m4a", tone())
        var file = try Data(contentsOf: url)
        let table = try #require(file.range(of: Data("stsd".utf8))), kind = try #require(file.range(of: Data("mp4a".utf8), in: table.upperBound..<file.count))
        file.replaceSubrange(kind, with: Data("drms".utf8))
        try file.write(to: url)
        return url
    }

    @Test func whatCannotBeUsedIsTurnedDownForTheRightReason() async throws {
        #expect(await problem(with: try lockedSong()) == .protected)
        let text = folder.url.appending(path: "text.mp3"), named = folder.url.appending(path: "text.m4p"), empty = folder.url.appending(path: "empty.m4a")
        try Data("This is not a song.".utf8).write(to: text)
        try FileManager.default.copyItem(at: text, to: named)
        try Data().write(to: empty)
        #expect(await problem(with: text) == .unreadable)
        #expect(await problem(with: named) == .protected)
        #expect(await problem(with: empty) == .unreadable)
        // It begins well, and breaks off or is damaged further on.
        let cut = try song(called: "cut.m4a", tone()), hurt = try song(called: "hurt.m4a", seconds: 30, tone())
        var file = try Data(contentsOf: cut)
        try file.prefix(file.count / 2).write(to: cut)
        #expect(await problem(with: cut) == .unreadable)
        file = try Data(contentsOf: hurt)
        file.replaceSubrange(file.count / 2..<file.count / 2 + 40_000, with: Data(repeating: 0xFF, count: 40_000))
        try file.write(to: hurt)
        #expect(await problem(with: hurt) == .unreadable)
        #expect(await problem(with: try song { _ in 0 }) == .unreadable) // nothing to hear
        #expect(await problem(with: try song(seconds: 4.9, tone())) == .tooShort)
        let mute = try await Fixture(frames: 200).write(in: folder)
        #expect(await problem(with: mute) == .unreadable) // a video without sound
        #expect(await problem(with: folder.url.appending(path: "gone.mp3")) == .missing)
        #expect(await problem(with: folder.url) == .unreadable)
        let fine = try song(tone())
        #expect(await problem(with: fine) == nil)
        await URL.$standInsForOnlineFiles.withValue([fine]) { #expect(await problem(with: fine) == .notOnThisMac) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fine.path)
        #expect(await problem(with: fine) == .noAccess)
    }

    /// A disk that is still there but does not answer. Neither choosing nor watching waits for it, and the screen goes on.
    @MainActor @Test func aDiskThatDoesNotAnswerHoldsNobodyUp() async throws {
        let url = try song(tone()), plan = EditPlan(clips: [try photo(3)], music: try untested(url)), model = AppModel(), clock = ContinuousClock()
        await model.open([try Fixture().writePhoto(in: folder)])
        try await Music.$patience.withValue(1) {
            try await URL.$beforeLooking.withValue({ if $0 == url { Thread.sleep(forTimeInterval: 6) } }) {
                let begin = clock.now
                let choosing = Task { await model.openSong(url) }
                var turns = 0
                while model.songProblem == nil, clock.now - begin < .seconds(5) { try await Task.sleep(for: .milliseconds(20)); turns += 1 }
                await choosing.value
                #expect(model.songProblem == .unreadable && model.music == nil && turns > 20 && clock.now - begin < .seconds(4))
                await #expect(throws: SongProblem.unreadable) { try await Assembly(plan) }
                #expect(clock.now - begin < .seconds(8))
            }
        }
    }

    /// macOS may stop early and call it the end.
    @Test func aSongIsOnlyTakenIfAllOfItCanBeRead() async throws {
        let all = try await SongFile(url: song(seconds: 6, tone())).sound
        var count = 0
        try all.readAll { count += $0.count / 2 }
        #expect(count == 6 * second)
        let more = SoundTrack(asset: all.asset, track: all.track, range: CMTimeRange(start: .zero, duration: CMTime(value: 7, timescale: 1)))
        #expect(throws: SongProblem.unreadable) { try more.readAll { _ in } }
        // A twentieth of a second is missing.
        let little = SoundTrack(asset: all.asset, track: all.track, range: CMTimeRange(start: .zero, duration: CMTime(value: 605, timescale: 100)))
        #expect(throws: SongProblem.unreadable) { try little.readAll { _ in } }
        // From the middle, as for a song that does not begin at the start of its file.
        let start = CMTime(value: 1, timescale: 1), rest = SoundTrack(asset: all.asset, track: all.track, range: CMTimeRange(start: start, duration: CMTime(value: 5, timescale: 1)))
        count = 0
        try rest.readAll { count += $0.count / 2 }
        #expect(count == 5 * second)
        // The ends of compressed songs are counted in different ways, but never this much.
        for sampleRate in [44_100.0, 48_000] {
            let packed = try await SongFile(url: song(called: "\(sampleRate).m4a", seconds: 7.123, sampleRate: sampleRate, tone(at: sampleRate))).sound
            count = 0
            try packed.readAll { count += $0.count / 2 }
            #expect(abs(count - Int(packed.range.duration.value)) < 100)
            #expect(packed.edge > 1024 && packed.edge < 1300 && all.edge == 64)
            let longer = SoundTrack(asset: packed.asset, track: packed.track, range: CMTimeRange(start: .zero, duration: packed.range.duration + CMTime(value: 1, timescale: 10)))
            #expect(throws: SongProblem.unreadable) { try longer.readAll { _ in } }
        }
        // Numbers that are none.
        #expect(await problem(with: try song(called: "x.caf") { _ in 0.1 }) == nil)
        #expect(await problem(with: try song(called: "y.caf") { $0 == 100_000 ? .nan : 0.1 }) == .unreadable)
    }

    /// The number of samples alone would not show it.
    @Test func aHoleInASongIsNoticed() {
        func isComplete(_ parts: [Range<Int>], pauses: [Range<Int>] = []) -> Bool {
            var coverage = SoundTrack.Coverage(count: 10_000, edge: 100)
            coverage.pauses = pauses
            return parts.allSatisfy { coverage.add($0) } && coverage.isComplete
        }
        #expect(isComplete([0..<4000, 4000..<10_000]))
        #expect(isComplete([0..<4000, 4001..<8000, 7999..<10_000])) // rounding
        #expect(isComplete([90..<9910])) // the ends
        #expect(!isComplete([200..<10_000]) && !isComplete([0..<9800]) && !isComplete([]))
        #expect(!isComplete([0..<4000, 4050..<10_000])) // too late
        #expect(!isComplete([0..<4000, 3950..<10_000])) // too early
        #expect(!isComplete([0..<4000, 3000..<4000, 5000..<10_000])) // as many as there should be
        #expect(isComplete([0..<4000, 6000..<10_000], pauses: [4000..<6000]) && !isComplete([0..<4000, 7000..<10_000], pauses: [4000..<6000]))
        #expect(isComplete([0..<6000], pauses: [6000..<10_000]))
    }

    /// Watching and saving both say so, before anything is written.
    @Test func aSongThatIsGoneOrAnotherOneIsNeverPlayed() async throws {
        let url = try song(tone()), plan = EditPlan(clips: [try photo(3)], music: try untested(url)), movies = folder.url.appending(path: "Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        func expect(_ problem: SongProblem) async {
            await #expect(throws: problem) { try await Assembly(plan) }
            await #expect(throws: problem) { try await MovieSaver.save(plan, to: .init(folder: movies, name: "x")) }
        }
        await URL.$standInsForOnlineFiles.withValue([url]) { await expect(.notOnThisMac) }
        let away = folder.url.appending(path: "away.wav")
        try FileManager.default.moveItem(at: url, to: away)
        await expect(.missing)
        try FileManager.default.moveItem(at: try song(tone(700)), to: url)
        await expect(.anotherSong)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: away, to: url)
        _ = try await Assembly(plan)
        #expect(try FileManager.default.contentsOfDirectory(atPath: movies.path).isEmpty)
        // One that a later version of the app no longer has.
        await #expect(throws: SongProblem.missing) { try await Assembly(EditPlan(clips: plan.clips, music: Music(song: .builtIn("gone"), gain: 1))) }
    }

    // MARK: The songs that come with the app

    @Test func aBuiltInSongIsPlayedAtTheSameLevel() async throws {
        let music = folder.url.appending(path: "Music")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: try song(called: "a.m4a", tone(997, height: 0.4)), to: music.appending(path: "sea.m4a"))
        let list = #"""
        {"songs":[{"id":"sea","title":{"en":"Sea","vi":"Biển"},"mood":{"en":"Calm","vi":"Êm đềm"},"loudness":-8,"peak":0.4,"author":"me"},
        {"id":"lost","title":{"en":"Lost","vi":"Mất"},"mood":{"en":"Calm","vi":"Êm đềm"},"loudness":-16,"peak":1}]}
        """#
        try Data(list.utf8).write(to: music.appending(path: "catalog.json"))
        let catalog = SongCatalog(folder: music), sea = try #require(catalog.songs.first)
        #expect([sea.title(in: "vi"), sea.title(in: "en"), sea.title(in: "fr"), sea.mood(in: "vi")] == ["Biển", "Sea", "Sea", "Êm đềm"])
        #expect(abs(Music(sea).gain - pow(10, -8.0 / 20)) < 0.001)
        try await SongCatalog.$current.withValue(catalog) {
            let samples = try await mixedSound(of: Assembly(EditPlan(clips: [photo(4)], look: .plain, music: Music(sea))))
            try #require(samples.count > 100_000)
            #expect(abs(strength(of: 997, in: samples[60_000..<84_000]) - 0.4 * 0.398 * MusicBed.full) < 0.004)
            await #expect(throws: SongProblem.missing) { try await Music(catalog.songs[1]).file() }
        }
        #expect(SongCatalog(folder: folder.url).songs.isEmpty)
    }

    /// What will really be in the app. `scripts/check-music.py` looks at everything else about them.
    @Test func theSongsOfTheAppAreAsLoudAsTheirRecordsSay() async throws {
        let folder = URL(filePath: #filePath).appending(path: "../../../Sources/VideoEditor/Resources/Music").standardized
        struct Songs: Decodable { struct Song: Decodable { let id: String }; let songs: [Song] }
        let listed = try JSONDecoder().decode(Songs.self, from: Data(contentsOf: folder.appending(path: "catalog.json"))).songs.map(\.id)
        let catalog = SongCatalog(folder: folder)
        #expect(catalog.songs.map(\.id) == listed)
        for song in catalog.songs {
            var loudness = Loudness()
            try await SongFile(url: try #require(catalog.file(of: song.id))).sound.readAll { loudness.add($0) }
            let level = try #require(loudness.level)
            #expect(abs(level - song.loudness) < 0.2 && abs(loudness.peak - song.peak) < 0.02, "\(song.id)")
        }
    }

    // MARK: On the screen

    @MainActor private func waitUntilReady(_ player: PlayerModel) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while player.state == .loading, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    @MainActor @Test func aSongIsChosenUndoneAndFoundAgain() async throws {
        let file = folder.url.appending(path: "support/unfinished.json"), model = AppModel(unfinished: UnfinishedWork(file: file))
        await model.open([try Fixture().writePhoto(in: folder)])
        model.show(.preview)
        try await waitUntilReady(model.player)
        // While the sheet is open. A song that cannot be used changes nothing.
        model.finishing = .music
        await model.openSong(try lockedSong())
        #expect(model.songProblem == .protected && model.music == nil && model.ownSong == nil && !model.isOpeningSong)
        let url = try song(called: "Biển.wav", tone(997, height: 0.1))
        await model.openSong(url)
        let music = try #require(model.music)
        #expect(model.songProblem == nil && model.ownSong == music && music.name == "Biển" && music.gain > 1.5)
        #expect(!model.canUndo) // not behind a sheet
        model.use(nil)
        #expect(model.music == nil && model.ownSong == music) // still offered
        model.use(music)
        model.finishing = nil
        model.watchAgain()
        try await waitUntilReady(model.player)
        #expect(model.player.state == .ready && model.player.plan?.music == music)
        model.undo()
        #expect(model.step == .preview && model.music == nil && model.player.plan?.music == nil)
        model.undo()
        #expect(model.music == music)

        // It is moved away. Only the music is missing, and it says so where the music is chosen.
        let away = folder.url.appending(path: "Elsewhere.wav")
        try FileManager.default.moveItem(at: url, to: away)
        model.show(.preview)
        try await waitUntilReady(model.player)
        #expect(model.player.state == .needsSong(.missing) && model.player.hasFailed)
        await model.lookForSong()
        try await waitUntilReady(model.player)
        #expect(model.player.state == .needsSong(.missing))
        // Back again.
        try FileManager.default.moveItem(at: away, to: url)
        await model.lookForSong()
        try await waitUntilReady(model.player)
        #expect(model.player.state == .ready)
        // Chosen again in another place: nothing to undo, and going back never leads to the old place.
        model.use(nil)
        model.use(music)
        try FileManager.default.moveItem(at: url, to: away)
        await model.openSong(away)
        try await waitUntilReady(model.player)
        #expect(model.player.state == .ready && model.music?.name == "Elsewhere")
        model.undo()
        model.undo()
        #expect(model.music?.name == "Elsewhere")

        // And after the app was closed.
        model.updates.handOver()
        let next = AppModel(unfinished: UnfinishedWork(file: file))
        await next.carryOn()
        #expect(next.music == model.music && next.ownSong == next.music && next.music?.name == "Elsewhere")
        next.startNewVideo()
        #expect(next.music == nil && next.ownSong == nil)
    }

    /// Lets a song be opened only when the test says so, and then even if nobody wants it any more.
    private final class Gate: @unchecked Sendable {
        private let (stream, open) = AsyncStream.makeStream(of: Void.self)
        func wait() async {
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [open] in open.yield() } // a test that went wrong comes to an end, too
            await Task.detached { [stream] in for await _ in stream { return } }.value
        }
        func pass() { open.yield() }
    }

    /// A slow file, and meanwhile the user decides something else. That is what counts.
    @MainActor @Test func aSongThatComesTooLateChangesNothing() async throws {
        let slow = try untested(song(tone())), other = try untested(song(tone(700))), picture = try Fixture().writePhoto(in: folder)
        let decisions: [(String, Music?, @MainActor (AppModel) async -> Void)] = [
            ("no music", nil, { $0.use(nil) }), ("another song", other, { $0.use(other) }), ("done", other, { $0.finishing = nil }),
            ("stop", other, { $0.stopOpeningSong() }), ("save", other, { $0.show(.save) }),
            ("another video", nil, { $0.startNewVideo(); await $0.open([picture]) }),
        ]
        for (name, wanted, decide) in decisions {
            for problem in [nil, SongProblem.protected] {
                let model = AppModel(), gate = Gate()
                await model.open([picture])
                model.use(other)
                model.finishing = .music
                model.songOpener = { _ throws(SongProblem) in
                    await gate.wait()
                    if let problem { throw problem }
                    return slow
                }
                let choosing = Task { await model.openSong(self.folder.url) }
                try await waitUntil(pause: nil) { model.isOpeningSong }
                await decide(model)
                #expect(!model.isOpeningSong, "\(name)")
                gate.pass()
                await choosing.value
                #expect(model.music == wanted && model.ownSong == nil && model.songProblem == nil, "\(name), \(problem as Any)")
            }
        }
        // Of two that were chosen, the later one counts, whichever is quicker.
        let model = AppModel(), gate = Gate(), quick = folder.url.appending(path: "quick")
        await model.open([picture])
        model.songOpener = { url throws(SongProblem) in
            if url == quick { return other }
            await gate.wait()
            return slow
        }
        let choosing = Task { await model.openSong(self.folder.url) }
        try await waitUntil(pause: nil) { model.isOpeningSong }
        await model.openSong(quick)
        gate.pass()
        await choosing.value
        #expect(model.music == other && model.ownSong == other)
    }

    /// It goes while the video is being watched, and is missed as soon as the user comes back to the app.
    @MainActor @Test func aSongThatGoesAwayIsMissedBeforeSaving() async throws {
        let model = AppModel(), url = try song(tone())
        await model.open([try Fixture().writePhoto(in: folder)])
        await model.openSong(url)
        model.show(.preview)
        try await waitUntilReady(model.player)
        await model.lookForSong()
        #expect(model.player.state == .ready)
        try FileManager.default.removeItem(at: url)
        await model.lookForSong()
        try await waitUntilReady(model.player)
        #expect(model.player.state == .needsSong(.missing) && model.music != nil)
    }

    /// The file goes away between watching and saving.
    @MainActor @Test func aSongThatStopsTheSaveLeadsBackToTheMusic() async throws {
        let model = AppModel(), url = try song(tone())
        await model.open([try Fixture().writePhoto(in: folder)])
        await model.openSong(url)
        try FileManager.default.removeItem(at: url)
        model.save(to: .init(folder: folder.url, name: "x"))
        try await waitUntil { !model.isSaving }
        guard case .failed(SongProblem.missing) = model.saving else { Issue.record("\(model.saving as Any)"); return }
        model.goBackAndChange()
        #expect(model.step == .preview)
        try await waitUntilReady(model.player)
        #expect(model.player.state == .needsSong(.missing))
        model.use(nil)
        model.watchAgain()
        try await waitUntilReady(model.player)
        #expect(model.player.state == .ready)
    }

    /// Nothing is heard here: the player is silent.
    @MainActor @Test func listeningStopsTheVideoAndOneSongStopsTheOther() async throws {
        let model = AppModel(), one = try untested(song(tone())), other = try untested(song(tone(700)), gain: 0.4)
        model.player.player.volume = 0
        model.listening.player.isMuted = true
        await model.open([try Fixture().writePhoto(in: folder)])
        model.show(.preview)
        try await waitUntilReady(model.player)
        model.player.togglePlaying()
        await model.listen(to: one)
        #expect(model.player.player.rate == 0 && model.listening.song == one && model.listening.player.rate > 0)
        await model.listen(to: other)
        #expect(model.listening.song == other && abs(model.listening.player.volume - 0.4) < 0.001)
        await model.listen(to: other)
        #expect(model.listening.song == nil && model.listening.player.rate == 0)
        guard case .own(let url, _) = one.song else { return }
        try FileManager.default.removeItem(at: url)
        await model.listen(to: one)
        #expect(model.songProblem == .missing && model.listening.song == nil)
        // One that cannot be played after all, and one that breaks off in the middle.
        let text = folder.url.appending(path: "text.mp3")
        try Data("This is not a song.".utf8).write(to: text)
        await model.listen(to: try untested(text))
        #expect(model.songProblem == .unreadable && model.listening.song == nil)
        model.songProblem = nil
        await model.listen(to: other)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: model.listening.player.currentItem)
        try await waitUntil(within: .seconds(20)) { model.songProblem != nil }
        #expect(model.songProblem == .unreadable && model.listening.song == nil)
        // Stopped before the file was even open: nothing starts later.
        async let started: Void = model.listen(to: other)
        try await waitUntil(pause: nil) { model.listening.song != nil }
        model.listening.stop()
        await started
        #expect(model.listening.song == nil && model.listening.player.currentItem == nil)
    }
}
