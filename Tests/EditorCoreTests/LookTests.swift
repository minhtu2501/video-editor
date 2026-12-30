@preconcurrency import AVFoundation
import CoreImage
import CoreText
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditorCore

/// What the app adds to the photos and videos. Nearly all of it is drawn here picture by picture, without saving a video.
@Suite(.serialized, .timeLimit(.minutes(5))) struct LookTests {
    let folder = try! TemporaryFolder()

    private func pictures(_ count: Int) -> CMTime { CMTime(value: CMTimeValue(count), timescale: 30) }

    /// A photo of one single grey, shown for as many pictures as wanted.
    private func photo(_ gray: Double, size: CGSize = CGSize(width: 1920, height: 1080), shown count: Int = 150) throws -> Clip {
        let url = folder.url.appending(path: "\(UUID()).png"), space = StoredColors.ordinary.colorSpace!
        let canvas = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        canvas.setFillColor(CGColor(colorSpace: space, components: [gray, gray, gray, 1])!)
        canvas.fill(CGRect(origin: .zero, size: size))
        let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(file, canvas.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(file))
        return Clip(media: .photo(url), duration: pictures(count), pictureStarts: [.zero])
    }

    /// Nothing but what `change` adds.
    private func look(_ change: (inout Look) -> Void) -> Look {
        var look = Look.plain
        change(&look)
        return look
    }

    /// One picture of a video that is made of photos and words only.
    private func draw(_ assembly: Assembly, _ index: Int, with composer: Composer = Composer()) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(assembly.pictureSize.width), Int(assembly.pictureSize.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let scene = try #require(assembly.scenes.last { $0.timeRange.start <= pictures(index) })
        try composer.draw(scene, at: pictures(index), from: [:], into: #require(buffer))
        return buffer!
    }

    // MARK: The plan

    @Test func aNewVideoIsSoftWithoutWords() {
        let look = EditPlan(clips: []).look
        #expect(look.backdrop == .soft && look.hasFades && look.hasPhotoMotion)
        #expect(look.title.isEmpty && look.note.isEmpty)
    }

    /// Written by version 1.2, with the names changed.
    @Test func workFromBeforeThereWasALookGoesOnLikeANewOne() throws {
        let old = #"""
        {"clips":[{"id":"6C0B1F9E-5B0F-4C39-9C3B-2D7C0E1A0001","media":{"video":{"_0":"file:///tmp/a.mov"}},"duration":{"value":6000,"timescale":600},
        "pictureStarts":[{"value":0,"timescale":600},{"value":20,"timescale":600}],
        "moments":[{"id":"6C0B1F9E-5B0F-4C39-9C3B-2D7C0E1A0002","start":{"value":0,"timescale":600},"end":{"value":1200,"timescale":600}}]},
        {"id":"6C0B1F9E-5B0F-4C39-9C3B-2D7C0E1A0003","media":{"photo":{"_0":"file:///tmp/b.jpg"}},"duration":{"value":5,"timescale":1},
        "pictureStarts":[{"value":0,"timescale":1}],"moments":[]}]}
        """#
        let plan = try JSONDecoder().decode(EditPlan.self, from: Data(old.utf8))
        #expect(plan.clips.map(\.keptDuration.seconds) == [2, 5])
        #expect(plan.clips.allSatisfy { !$0.isMuted && $0.hasSound == nil })
        #expect(plan.look == Look())
        // Or like a new one of someone who has asked the Mac for less motion.
        let decoder = JSONDecoder()
        decoder.userInfo[.newLook] = Look(hasPhotoMotion: false)
        let still = try decoder.decode(EditPlan.self, from: Data(old.utf8))
        #expect(!still.look.hasPhotoMotion && still.look.hasFades && still.clips == plan.clips)
        // What has been decided already stays.
        #expect(try decoder.decode(EditPlan.self, from: JSONEncoder().encode(plan)).look.hasPhotoMotion)
    }

    @Test func everythingAboutTheLookIsKept() throws {
        var plan = EditPlan(clips: [try photo(0.5)])
        plan.look = Look(backdrop: .cream, hasFades: false, hasPhotoMotion: false, title: "Tết ở quê", note: "Hẹn gặp lại")
        plan.clips[0].isMuted = true
        #expect(try JSONDecoder().decode(EditPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    /// Unmuting leaves no trace, or work that was never changed would count as changed.
    @Test func aClipIsMutedAndHeardAgain() throws {
        var session = EditSession(EditPlan(clips: [try photo(0.5), try photo(0.6)]))
        let before = session.plan, id = before.clips[1].id
        session.change { $0[id]?.isMuted = true }
        #expect(session.plan[id]?.isMuted == true)
        #expect(!session.undoesLook)
        #expect(session.undo() == id)
        session.change { $0[id]?.isMuted = true }
        session.change { $0[id]?.isMuted = false }
        #expect(session.plan == before)
    }

    @Test func theLookIsUndoneByItself() throws {
        var session = EditSession(EditPlan(clips: [try photo(0.5)]))
        session.change { $0.look.backdrop = .cream }
        session.change { $0.look.title = "A"; $0.look.note = "B" }
        #expect(session.undoesLook)
        #expect(session.undo() == nil)
        #expect(session.plan.look.title.isEmpty && session.plan.look.note.isEmpty && session.plan.look.backdrop == .cream)
        session.undo()
        #expect(session.plan.look == Look() && !session.canUndo && !session.undoesLook)
    }

    // MARK: Fades

    /// How long each fade is, for parts of so many pictures: the start, between each two, and the end.
    private static let fades: [([Int], [Int])] = [
        ([150, 150], [15, 15, 30]),
        ([150, 45, 150], [15, 15, 15, 30]), // the shortest part with whole fades
        ([150, 30, 150], [15, 10, 10, 30]),
        ([15, 150], [5, 5, 30]), // half a second is the shortest that fades at all
        ([150, 14, 150, 30], [15, 0, 0, 10, 10]), // what is shorter just appears
        ([1], [0, 0]), ([], [0, 0]),
    ]

    @Test(arguments: fades) func partsNeverFadeForMoreThanAThird(counts: [Int], fades: [Int]) throws {
        let clips = counts.map { Clip(media: .photo(URL(filePath: "/tmp/a.jpg")), duration: pictures($0), pictureStarts: [.zero]) }
        let schedule = Schedule(EditPlan(clips: clips))
        #expect([schedule.opening] + schedule.entries.dropFirst().map(\.fade) + [schedule.closing] == fades)
        #expect(schedule.entries.map(\.count) == counts) // nothing kept is lost
        #expect(schedule.pictureCount == counts.reduce(0, +) - schedule.entries.map(\.fade).reduce(0, +))
        #expect(zip(schedule.entries, schedule.entries.dropFirst()).allSatisfy { $0.end - $1.fade == $1.first })
        #expect((schedule.entries.last?.end ?? 0) == schedule.pictureCount)
        // Without fades everything lasts as long as before.
        let plain = Schedule(EditPlan(clips: clips, look: look { $0.hasFades = false }))
        #expect(plain.pictureCount == counts.reduce(0, +) && plain.opening == 0 && plain.closing == 0)
    }

    /// From one grey to the next with a step for every picture. Nothing is lighter or darker than both: that would be a flash.
    @Test func onePartTurnsIntoTheNextWithoutAFlash() async throws {
        let assembly = try await Assembly(EditPlan(clips: [photo(0.3, shown: 60), photo(0.8, shown: 60)], look: look { $0.hasFades = true }))
        #expect(assembly.pictureCount == 105)
        #expect(assembly.pieces.map(\.start) == [.zero, pictures(60)]) // the second begins where the first is gone
        let composer = Composer()
        let light = try (0..<105).map { brightness(of: try draw(assembly, $0, with: composer), x: 960, y: 540) }
        #expect(abs(light[0] - 31) <= 2) // chat apps and Finder show this one
        #expect(zip(light[0...15], light[1...15]).allSatisfy { $0 < $1 })
        #expect(light[15...44].allSatisfy { abs($0 - 77) <= 1 }, "\(light)")
        #expect(zip(light[44...59], light[45...60]).allSatisfy { $0 < $1 })
        #expect(light[60...84].allSatisfy { abs($0 - 204) <= 1 })
        #expect(zip(light[85...103], light[86...104]).allSatisfy { $0 > $1 })
        #expect(light[104] == 0)
        // Without fades, each picture is all of one or all of the other.
        let plain = try await Assembly(EditPlan(clips: [photo(0.3, shown: 60), photo(0.8, shown: 60)], look: .plain))
        #expect(try [0, 59, 60, 119].map { brightness(of: try draw(plain, $0), x: 960, y: 540) }.map { $0 > 140 } == [false, false, true, true])
    }

    /// How loud each of the two tones is, twenty times a second. They are told apart by their pitch.
    private func loudness(_ plan: EditPlan) async throws -> [(low: Double, high: Double)] {
        let samples = try await mixedSound(of: Assembly(plan))
        return stride(from: 0, to: samples.count - 2399, by: 2400).map {
            (strength(of: 400, in: samples[$0..<$0 + 2400]), strength(of: 1000, in: samples[$0..<$0 + 2400]))
        }
    }

    /// Counted like the video from the web in `MovieWriterTests`, with its sound scattered between the pictures. The tone never stops.
    private func oddTone(_ pitch: Double, at sampleRate: Double) async throws -> Clip {
        try await Fixture(size: CGSize(width: 160, height: 90), frameDuration: CMTime(value: 7374, timescale: 220_999), frames: 45,
                          sound: .init(sampleRate: sampleRate, channels: 1, tones: [0...3], pitch: pitch, isScattered: true)).clip(in: folder)
    }

    @Test(arguments: [44_100.0, 48_000]) func theSoundOfAnOddClockFadesToo(sampleRate: Double) async throws {
        let plan = EditPlan(clips: [try await oddTone(400, at: sampleRate), try await oddTone(1000, at: sampleRate)])
        #expect(Schedule(plan).entries.map(\.first) == [0, 30] && Schedule(plan).pictureCount == 75)
        let sound = try await loudness(plan), whole = sound[15].low
        // Of sound at 44,100, macOS leaves out the last 17 samples of the whole result. Saving fills them with silence.
        #expect(whole > 0.2 && (49...50).contains(sound.count), "\(whole), \(sound.count)")
        try #require(sound.count >= 49)
        // The first by itself, half of each in the middle of what they share, and the second from right after it.
        #expect(sound[11...18].allSatisfy { $0.low > whole * 0.9 && $0.high < whole * 0.1 }, "\(sound)")
        #expect(abs(sound[24].low - whole / 2) < whole * 0.15 && abs(sound[24].high - whole / 2) < whole * 0.15, "\(sound[24])")
        #expect(sound[31...38].allSatisfy { $0.high > whole * 0.9 && $0.low < whole * 0.1 }, "\(sound)")
    }

    /// Sound that begins after the picture and ends before it stays where it is in the clip, also behind a fade.
    @Test func lateAndShortSoundStaysInItsPlace() async throws {
        let late = try await Fixture(size: CGSize(width: 160, height: 90), frames: 60,
                                     sound: .init(channels: 1, isAAC: false, tones: [0...3], length: 1.5, delay: 0.75, pitch: 1000)).clip(in: folder)
        // It begins at 1.5, so its sound is heard from 2.25 to 3. The one before it is gone at 2.
        let sound = try await loudness(EditPlan(clips: [try await tone(400), late]))
        try #require(sound.count >= 60)
        #expect(sound[41...44].allSatisfy { $0.low < 0.02 && $0.high < 0.02 }, "\(sound)")
        #expect(sound[..<45].allSatisfy { $0.high < 0.02 }, "\(sound)")
        #expect(sound[46...55].allSatisfy { $0.high > 0.2 && $0.low < 0.02 }, "\(sound)")
        #expect(sound.dropFirst(60).allSatisfy { $0.high < 0.02 }, "\(sound)")
    }

    private func tone(_ pitch: Double) async throws -> Clip {
        try await Fixture(size: CGSize(width: 160, height: 90), frames: 60,
                          sound: .init(channels: 1, isAAC: false, tones: [0...3], length: 2, pitch: pitch)).clip(in: folder)
    }

    @Test func theSoundChangesWithThePicture() async throws {
        var plan = EditPlan(clips: [try await tone(400), try await tone(1000)])
        let full = try await loudness(EditPlan(clips: plan.clips, look: .plain)), whole = full[10].low
        #expect(whole > 0.2)
        #expect(full.count == 80 && full.prefix(39).allSatisfy { $0.low > whole * 0.95 && $0.high < whole * 0.05 })
        // 3.5 seconds: the first until 2.0, the second from 1.5, and the whole softer in the first half and the last two thirds of a second.
        let soft = try await loudness(plan)
        #expect(soft.count == 70)
        #expect(soft[0].low < whole * 0.15 && soft[5].low < whole * 0.65)
        #expect(soft[11...29].allSatisfy { $0.low > whole * 0.95 && $0.high < whole * 0.05 })
        #expect(abs(soft[34].low - whole / 2) < whole * 0.15 && abs(soft[34].high - whole / 2) < whole * 0.15)
        #expect(soft[41...55].allSatisfy { $0.high > whole * 0.95 && $0.low < whole * 0.05 })
        #expect(soft[69].high < whole * 0.15)
        // Of a clip without sound nothing is left, not even where it turns into the next one.
        plan.clips[0].isMuted = true
        let half = try await loudness(plan)
        #expect(half.allSatisfy { $0.low < whole * 0.05 })
        #expect(half[41...55].allSatisfy { $0.high > whole * 0.95 })
        plan.clips[1].isMuted = true
        #expect(try await loudness(plan).isEmpty)
    }

    /// Most phones record 44,100 samples a second. After a stretch without any sound macOS used to put them up to 6 ms off, and
    /// further with every such stretch.
    @Test(arguments: [true, false]) func soundStaysWithItsPictureHoweverManyPhotosComeBefore(hasFades: Bool) async throws {
        // A tone from half a second to a second and a half.
        let clip = try await Fixture(size: CGSize(width: 160, height: 90), frames: 60,
                                     sound: .init(sampleRate: 44_100, channels: 1, isAAC: false, tones: [0.5...1.5], pitch: 1000)).clip(in: folder)
        let plan = EditPlan(clips: try (0..<16).flatMap { [try photo(0.5, shown: 67 + $0 * 7), clip] }, look: look { $0.hasFades = hasFades })
        let sound = try await mixedSound(of: Assembly(plan))
        for (index, entry) in Schedule(plan).entries.enumerated() where index % 2 == 1 {
            let begins = entry.first * 1600 + 24_000
            try #require(sound.count > begins + 48_000)
            let first = try #require((begins - 4000...begins + 4000).first { abs(sound[$0]) > 0.1 })
            // 1 ms. Without the silence it was 28 ms after a minute, and with a volume of exactly 0 in the gaps 14 ms.
            #expect(abs(first - begins) < 48, "clip \(index / 2): \(first - begins)")
        }
    }

    struct Joined: CustomTestStringConvertible, Sendable {
        var testDescription: String
        var hasFades = false, isMuted = false, isAAC = false, isHalfAAC = false
        /// Samples a second of the song under it.
        var song: Double?
    }

    /// Clips with 44,100 and 48,000 samples a second, next to each other and with photos between them. Each is
    /// within 1 ms of its place and otherwise, sample by sample, what it is in its file, and where there is no sound it is silent
    /// all the time: nothing is lost or heard twice. In 1.4 the first moment of a clip was often heard a second or two before it.
    @Test(arguments: [Joined(testDescription: "cuts"), Joined(testDescription: "fades", hasFades: true), Joined(testDescription: "a muted clip", isMuted: true),
                      Joined(testDescription: "AAC", isAAC: true), Joined(testDescription: "HE-AAC", isAAC: true, isHalfAAC: true),
                      Joined(testDescription: "a song at 48,000", hasFades: true, song: 48_000), Joined(testDescription: "a song at 44,100", hasFades: true, song: 44_100)])
    func everySoundIsWhereThePlanHasIt(_ joined: Joined) async throws {
        let rhythm = CMTime(value: 1, timescale: 25), pitch = 200.0, height = 16_000.0 / 32_768
        func clip(_ sampleRate: Double, _ count: Int32) async throws -> Clip {
            var clip = try await Fixture(size: CGSize(width: 160, height: 90), frameDuration: rhythm, frames: 40, sound: .init(
                sampleRate: sampleRate, isAAC: joined.isAAC, isHalfAAC: joined.isHalfAAC && sampleRate == 44_100, tones: [0...2], pitch: pitch)).clip(in: folder)
            clip.keepFromHere(at: CMTimeMultiply(rhythm, multiplier: 10))
            clip.stopKeepingHere(at: CMTimeMultiply(rhythm, multiplier: 10 + count))
            return clip
        }
        let phone = try await clip(44_100, 12), other = try await clip(48_000, 10), short = try await clip(44_100, 3)
        var muted = other
        muted.isMuted = joined.isMuted
        var plan = EditPlan(clips: [phone, try photo(0.5, shown: 150), phone, other, phone, muted, short, muted, phone,
                                    try photo(0.5, shown: 60), other, try photo(0.5, shown: 90), phone], look: look { $0.hasFades = joined.hasFades })
        if joined.isHalfAAC, case .video(let url) = phone.media {
            let track = try #require(await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first)
            #expect(try await track.load(.formatDescriptions).first?.audioStreamBasicDescription?.mSampleRate == 22_050)
            #expect(try await Silence.sampleRate(of: track) == 44_100)
        }
        var level = 1.0
        if let sampleRate = joined.song {
            // Nothing is heard of it, but it has tracks of its own, and the clips are turned down for it.
            let url = folder.url.appending(path: "song.wav")
            func write() throws { // the file is only complete once nobody has it any more
                let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2])
                let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(9 * sampleRate))!
                silence.frameLength = silence.frameCapacity
                try file.write(from: silence)
            }
            try write()
            plan.music = Music(song: .own(url, try FileStamp(of: url)), gain: 1)
            level = MusicBed.level(for: 1, besideClips: height)
        }

        let schedule = Schedule(plan), entries = schedule.entries
        var sound = try await mixedSound(of: Assembly(plan)), silent = IndexSet(0..<schedule.pictureCount * 1600)
        // What macOS leaves out at the very end is silent in the file.
        sound += [Float](repeating: 0, count: max(0, silent.count - sound.count))
        for (index, entry) in entries.enumerated() {
            guard case .part(let place, let kept) = entry.content, case .video = plan.clips[place].media, !plan.clips[place].isMuted else { continue }
            let begin = entry.first * 1600, end = begin + Int((kept.duration.seconds * 48_000).rounded())
            silent.remove(integersIn: max(begin - 48, 0)..<end + 48)
            // Where nothing else is heard, and it is as loud as it gets.
            let rise = index == 0 ? schedule.opening : entry.fade, fall = index + 1 == entries.count ? schedule.closing : entries[index + 1].fade
            let alone = begin + rise * 1600 + 48..<min(end, (entry.end - fall) * 1600) - 48
            let shift = (-48...48).first { shift in
                alone.allSatisfy { abs(Double(sound[$0 + shift]) - height * level * sin((kept.start.seconds + Double($0 - begin) / 48_000) * 2 * .pi * pitch)) < 0.03 }
            }
            #expect(shift != nil, "part \(index) is not within 1 ms of its place, or not as it should be")
        }
        let heard = IndexSet(silent.filter { abs(sound[$0]) > 0.02 })
        #expect(heard.isEmpty, "sound where there should be none: \(heard.rangeView.map(\.description)), parts begin at \(entries.map { $0.first * 1600 })")
    }

    /// There and back again through both pairs of tracks, with a plain cut among the fades.
    @Test func everyPartIsHeardHoweverOftenTheyChange() async throws {
        let low = try await tone(400), high = try await tone(1000)
        var short = high
        short.moments = [Moment(start: .zero, end: pictures(10))]
        let plan = EditPlan(clips: [low, high, low, short, high, low])
        let sound = try await loudness(plan), schedule = Schedule(plan)
        for (index, entry) in schedule.entries.enumerated() { // the fourth is the short one, right after a fade
            let middle = sound[(entry.first + entry.count / 2) * 20 / 30], isLow = [0, 2, 5].contains(index)
            #expect((isLow ? middle.low : middle.high) > 0.2 && (isLow ? middle.high : middle.low) < 0.05, "\(index): \(middle)")
        }
    }

    // MARK: Backdrop

    /// An upright photo in a landscape video and the other way round. What is beside it, and that it is still whole and in its place.
    @Test(arguments: Look.Backdrop.allCases, [true, false]) func thereIsABackdropBesideWhatDoesNotFillTheVideo(backdrop: Look.Backdrop, isUpright: Bool) async throws {
        let across = CGSize(width: 1600, height: 900), up = CGSize(width: 900, height: 1600)
        let assembly = try await Assembly(EditPlan(clips: [photo(0.6, size: isUpright ? up : across, shown: 60), photo(0.2, size: isUpright ? across : up)],
                                                   look: look { $0.backdrop = backdrop }))
        #expect(assembly.pictureSize == (isUpright ? CGSize(width: 1920, height: 1080) : CGSize(width: 1080, height: 1920)))
        let picture = try draw(assembly, 20)
        // The photo itself is 607.5 wide, or high.
        func light(_ along: Int, _ across: Int = 540) -> Int { isUpright ? brightness(of: picture, x: along, y: across) : brightness(of: picture, x: across, y: along) }
        #expect([660, 960, 1259].allSatisfy { abs(light($0) - 153) <= 1 })
        let beside = [0, 300, 652, 1267, 1919].flatMap { along in [0, 540, 1079].map { light(along, $0) } }
        let expected = switch backdrop { case .soft: 107; case .cream: 239; case .slate: 36; case .black: 0 }
        // Ordinary video stores the light parts a little differently from screens.
        #expect(beside.allSatisfy { abs($0 - expected) <= (backdrop == .slate ? 12 : 4) }, "\(beside)")
        // Nothing beside the one that fills it all.
        #expect(try [0, 960, 1919].allSatisfy { along in
            let whole = try draw(assembly, 100)
            return abs((isUpright ? brightness(of: whole, x: along, y: 540) : brightness(of: whole, x: 540, y: along)) - 51) <= 1
        })
    }

    /// The blurred copy shows about what is in the middle of the picture, without any of its lines.
    @Test func theSoftBackdropIsTheSamePictureBlurred() async throws {
        let stripes = try await Clip(at: Fixture(size: CGSize(width: 900, height: 1600), showsStripes: true).writePhoto(as: .png, in: folder))
        let picture = try draw(try await Assembly(EditPlan(clips: [stripes, photo(0.5, shown: 300)], look: look { $0.backdrop = .soft })), 0)
        let left = (0..<650).map { brightness(of: picture, x: $0, y: 540) }
        #expect(zip(left, left.dropFirst()).allSatisfy { abs($0 - $1) <= 4 })
        #expect(left[600] > left[10] + 60) // dark on the left, lighter further in
        #expect(left.max()! < 200)
    }

    // MARK: Photos that move

    @Test func photosComeALittleCloserInTheirPlace() async throws {
        let up = try await Clip(at: Fixture(size: CGSize(width: 900, height: 1600), showsStripes: true).writePhoto(as: .png, in: folder))
        let wide = try photo(0.5, shown: 300)
        /// Where the second stripe ends and the third begins, and whether the photo still covers just its own place.
        func line(_ index: Int, in assembly: Assembly) throws -> Int {
            let picture = try draw(assembly, index)
            #expect(brightness(of: picture, x: 655, y: 540) < 5 && brightness(of: picture, x: 1265, y: 540) < 5)
            #expect(brightness(of: picture, x: 1258, y: 540) > 100)
            return try #require((660..<960).first { brightness(of: picture, x: $0, y: 540) > 96 })
        }
        let still = try await Assembly(EditPlan(clips: [up, wide], look: .plain))
        let moving = try await Assembly(EditPlan(clips: [up, wide], look: look { $0.hasPhotoMotion = true }))
        #expect(try abs(line(0, in: still) - 808) <= 1 && line(0, in: still) == line(149, in: still))
        let lines = try stride(from: 0, to: 150, by: 10).map { try line($0, in: moving) }
        #expect(abs(lines[0] - 808) <= 1)
        #expect(zip(lines, lines.dropFirst()).allSatisfy { $0 >= $1 && $0 - $1 <= 1 }, "\(lines)") // slowly, and never back
        #expect(try abs(line(149, in: moving) - 800) <= 1) // a twentieth of the 152 to the middle
    }

    // MARK: Words

    @Test(arguments: [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920)], [
        ("Tết", 1), ("Mừng thọ bà ngoại tám mươi tuổi", 3), ("Chuyến đi Đà Lạt của cả gia đình mình\u{A0}– mùa hè năm hai nghìn không trăm hai mươi", 4),
        ("Nghiêng nghiêng những đường quyển ngưỡng cửa sổ Ẵ Ặ Ỗ Ữ", 4),
    ]) func wordsWrapBetweenWords(size: CGSize, text: (String, most: Int)) throws {
        let card = Card(text: text.0, backdrop: .black, neighbor: nil, size: size), (words, area) = card.layout()
        let lines = card.lines(words, width: area.width)
        #expect(lines.count <= text.most, "\(lines)")
        #expect(lines.joined() == text.0)
        #expect(lines.dropLast().allSatisfy { $0.last == " " })
        #expect(CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.07, dy: size.height * 0.1).contains(area))
        // On a phone, the video is about a seventeenth as wide as this many points. Smaller would be hard to read.
        let height = area.height / CGFloat(lines.count)
        #expect(height > 60, "\(height)")
        // No line is much shorter than the others, as far as whole words allow.
        if lines.count > 1 { #expect(lines.map(\.count).min()! * 3 > lines.map(\.count).max()!, "\(lines)") }
    }

    /// The widest letters there are, as one word and as words that cannot share a line, and pictures made of many characters.
    @Test(arguments: [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920)],
          [String(repeating: "W", count: 80), String(repeating: "WWWWWWWWWWWWWWW ", count: 5), String(repeating: "👨‍👩‍👧‍👦", count: 80)])
    func whatDoesNotFitInFourLinesIsStillAllThere(size: CGSize, text: String) throws {
        let card = Card(text: text, backdrop: .cream, neighbor: nil, size: size), (words, area) = card.layout()
        let lines = card.lines(words, width: area.width)
        #expect(lines.joined() == card.text && card.text.count >= 79)
        #expect(area.width <= size.width * 0.84 + 1 && area.height <= size.height * 0.72)
        #expect(area.height / CGFloat(lines.count) > 40) // not smaller to make room
        if text.contains(" ") { #expect(lines.dropLast().allSatisfy { $0.last == " " }, "\(lines)") }
    }

    /// What is copied from elsewhere comes in lines. Only a file from somewhere else can say more than 80 letters.
    @Test func wordsAreOneLineAndNeverTooMany() throws {
        #expect(Look.tidy(" Mừng thọ\r\nbà\n\nngoại \n") == "Mừng thọ bà ngoại")
        #expect(Look.tidy(" \n ").isEmpty)
        #expect(Look.tidy(String(repeating: "ộ", count: 200)).count == 200) // whoever types them decides what goes
        let long = String(repeating: "Tết ", count: 50), size = CGSize(width: 1920, height: 1080)
        #expect(Card(text: long, backdrop: .black, neighbor: nil, size: size).text.count == Look.mostLetters)
        func count(_ title: String) throws -> Int { Schedule(EditPlan(clips: [try photo(0.5)], look: look { $0.title = title })).entries[0].count }
        #expect(try count(long) == count(String(repeating: "a", count: 80)))
        #expect(try count("Tết\nở quê") == 105)
    }

    /// Dark words on cream and light ones on everything else, none of them at the very edge.
    @Test(arguments: Look.Backdrop.allCases) func wordsStandOut(backdrop: Look.Backdrop) throws {
        let light = try photo(1).url, neighbor = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(light as CFURL, nil)!, 0, nil)
        let card = Card(text: "Ẵ Ặ Ỗ Ữ", backdrop: backdrop, neighbor: neighbor, size: CGSize(width: 1920, height: 1080))
        let picture = try #require(card.image()).pixels
        let seen = (0..<96).flatMap { x in (0..<54).map { brightness(of: picture, x: x * 20, y: $0 * 20) } }
        let edges = (0..<96).flatMap { [brightness(of: picture, x: $0 * 20, y: 1), brightness(of: picture, x: $0 * 20, y: 1078)] }
        #expect(edges.max()! - edges.min()! <= 2)
        if backdrop == .cream { #expect(seen.max()! > 230 && seen.min()! < 60) } else { #expect(seen.max()! > 250 && edges.max()! < 125) }
    }

    @Test func wordsComeBeforeAndAfterEverything() async throws {
        var plan = EditPlan(clips: [try photo(0.3), try photo(0.6)], look: look { $0.title = "  Tết\n"; $0.note = String(repeating: "a", count: 60) })
        var assembly = try await Assembly(plan)
        #expect(assembly.pieces.map(\.content) == [.title, .part(plan.clips[0].id), .part(plan.clips[1].id), .note])
        #expect(assembly.pieces.map(\.start) == [0, 105, 255, 405].map(pictures)) // 3.5 seconds, and longer for many letters
        #expect(assembly.pictureCount == 405 + 145)
        #expect(plan.duration == pictures(550))
        plan.look.title = " \n"
        plan.look.note = ""
        assembly = try await Assembly(plan)
        #expect(assembly.pieces.map(\.content) == [.part(plan.clips[0].id), .part(plan.clips[1].id)])
        #expect(Schedule(EditPlan(clips: [], look: look { $0.title = "Tết" })).entries.isEmpty) // no words about nothing
    }

    // MARK: Which picture is on screen where two parts meet

    /// What is shown at each picture of the result, for a part whose own pictures appear at `starts`, all in 30ths of a second.
    private func shown(_ starts: [Double], at times: Range<Int>) -> [Int?] {
        var choice = PictureChoice<Int>(), left = Array(starts.enumerated())[...]
        return times.map { time in
            choice.picture(at: pictures(time)) { left.popFirst().map { (CMTime(seconds: $0.element / 30, preferredTimescale: 90_000), $0.offset) } }
        }
    }

    @Test func thePictureOnScreenIsTheLastOneThatWasDue() {
        #expect(shown([10, 11, 12], at: 10..<14) == [0, 1, 2, 2]) // the last one stays
        #expect(shown([10, 10.5, 11, 11.5], at: 10..<12) == [0, 2]) // of twice as many, every other
        #expect(shown([10, 12.5], at: 10..<14) == [0, 0, 0, 1])
    }

    /// The first picture of a part can come a moment after the part begins. The one before it belongs to another part.
    @Test func aLateFirstPictureIsShownEarly() {
        #expect(shown([10.4, 11, 12], at: 10..<13) == [0, 1, 2])
        #expect(shown([12, 13], at: 10..<14) == [0, 0, 0, 1])
        #expect(shown([99], at: 10..<12) == [0, 0])
    }

    /// Then the save has to fail. Any other picture would be a wrong one.
    @Test func withoutAnyPictureThereIsNone() throws {
        #expect(shown([], at: 10..<12) == [nil, nil])
        let composition = AVMutableComposition(), track = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: 1))
        let part = PartPictures(of: track, in: composition, during: CMTimeRange(start: .zero, duration: pictures(30)), attributes: nil)
        #expect(throws: SaveProblem.failed) { _ = try part.picture(at: .zero) }
        part.close()
    }
}

private extension Look {
    init(backdrop: Backdrop, hasFades: Bool, hasPhotoMotion: Bool, title: String, note: String) {
        self.init()
        (self.backdrop, self.hasFades, self.hasPhotoMotion, self.title, self.note) = (backdrop, hasFades, hasPhotoMotion, title, note)
    }
}
