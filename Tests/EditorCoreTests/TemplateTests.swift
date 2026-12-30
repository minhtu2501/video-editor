@preconcurrency import AVFoundation
import Testing
import UniformTypeIdentifiers
@testable import EditorCore
@testable import VideoEditor

/// Everything for one occasion at once.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct TemplateTests {
    let folder = try! TemporaryFolder()
    /// The songs that come with the app.
    private let songs = SongCatalog(folder: URL(filePath: #filePath).appending(path: "../../../Sources/VideoEditor/Resources/Music").standardized)

    private func model(reducesMotion: Bool = false) async throws -> AppModel {
        let model = AppModel(updates: UpdateModel(updater: nil), reducesMotion: { reducesMotion })
        await model.open([try Fixture().writePhoto(in: folder)])
        return model
    }
    private func withSongs(_ body: () async throws -> Void) async throws { try await SongCatalog.$current.withValue(songs) { try await body() } }

    @Test func eachSetsWhatItSaysAndOneUndoTakesItBack() async throws {
        try await withSongs {
            let expected: [(Template, Look.Backdrop, String?, Look.Accent)] = [
                (.birthday, .soft, "happy-day", .balloons), (.travel, .soft, "warm-guitar", .journey), (.tet, .cream, nil, .blossoms),
            ]
            #expect(Template.allCases == expected.map(\.0))
            for (template, backdrop, song, accent) in expected {
                let model = try await model()
                model.changeLook { ($0.hasFades, $0.hasPhotoMotion, $0.backdrop) = (false, false, .black) }
                let before = model.session.plan
                model.choose(template)
                #expect(model.look == look(backdrop, template.titles[0], accent) && model.session.plan.template == template)
                #expect(model.music?.song == song.map { .builtIn($0) } && model.clips == before.clips)
                model.undo()
                #expect(model.session.plan == before)
                // Suggestions are as short as what can be typed.
                for words in template.titles + template.notes { #expect(Look.tidy(words) == words && words.count <= Look.mostLetters && !words.isEmpty) }
            }
        }
    }

    private func look(_ backdrop: Look.Backdrop, _ title: String, _ accent: Look.Accent?) -> Look {
        var look = Look()
        (look.backdrop, look.title, look.accent, look.hasFades, look.hasPhotoMotion) = (backdrop, title, accent, true, true)
        return look
    }

    @Test func whatTheUserHasDecidedStays() async throws {
        try await withSongs {
            let model = try await model(), own = Music(song: .own(folder.url, try FileStamp(of: Fixture().writePhoto(in: folder))), gain: 1, height: 0.5)
            model.changeLook { ($0.title, $0.note) = ("Mừng thọ bà", "Cảm ơn mọi người") }
            model.use(own)
            for template in [Template.birthday, .tet, .travel, nil] {
                model.choose(template)
                #expect(model.look.title == "Mừng thọ bà" && model.look.note == "Cảm ơn mọi người" && model.music == own && model.look.accent == template?.accent)
            }
            // Another built-in song is a decision as well.
            let calm = Music(try #require(songs.songs.first { ![Template.birthday.song, Template.travel.song].contains(Music($0)) }))
            model.use(calm)
            model.choose(.birthday)
            #expect(model.music == calm)
        }
    }

    /// Only what came from the last one is exchanged.
    @Test func oneTakesThePlaceOfTheOther() async throws {
        try await withSongs {
            let model = try await model()
            model.choose(.birthday)
            model.choose(.birthday) // nothing happens
            model.choose(.travel)
            #expect(model.look.title == Template.travel.titles[0] && model.music == Template.travel.song && model.look.note.isEmpty)
            model.choose(.tet)
            #expect(model.look.title == Template.tet.titles[0] && model.music == nil && model.look.backdrop == .cream)
            model.choose(.travel) // Tet has brought no song, which is not the same as wanting none
            #expect(model.music == Template.travel.song)
            // Another of the suggestions, for the end as well: that is what the user has chosen.
            model.changeLook { ($0.title, $0.note) = (Template.travel.titles[2], Template.travel.notes[1]) }
            model.choose(nil)
            #expect(model.look.title == Template.travel.titles[2] && model.look.note == Template.travel.notes[1])
            #expect(model.music == nil && model.look.accent == nil && model.look.backdrop == .soft)
            for _ in 0..<6 { model.undo() }
            #expect(model.look == Look() && model.music == nil && model.session.plan.fromTemplate.isEmpty)
        }
    }

    /// It happens to be what a template would bring, but the user was first, or has decided it again.
    @Test func whatIsTheSameIsStillTheUsersOwn() async throws {
        try await withSongs {
            let words = Template.birthday.titles[0], end = Template.birthday.notes[0], song = try #require(Template.birthday.song)
            let before = try await model()
            before.changeLook { ($0.title, $0.note) = (words, end) }
            before.use(song)
            let after = try await model()
            after.choose(.birthday)
            after.changeLook { $0.note = end }
            let plan = after.session.plan
            after.changeLook(decided: [.title, .backdrop]) { $0.title = words }
            after.use(song)
            #expect(after.look == plan.look && after.music == plan.music)
            after.undo() // nothing that could be seen has changed since the words at the end
            #expect(after.look.note.isEmpty && after.session.plan.template == .birthday)
            after.changeLook { $0.note = end }
            after.changeLook(decided: [.title, .backdrop]) { $0.title = words }
            after.use(song)
            for model in [before, after] {
                for template in [Template.birthday, .tet, .travel, nil] {
                    let last = model.session.plan
                    model.choose(template)
                    #expect(model.look.title == words && model.look.note == end && model.music == song && model.look.accent == template?.accent)
                    guard model.session.plan != last else { continue }
                    model.undo()
                    #expect(model.session.plan == last)
                    model.choose(template)
                }
            }
        }
    }

    /// The way there is in the window: the song is in the video already, so there is a button to keep it.
    @Test func theSongOfATemplateCanBeKept() async throws {
        try await withSongs {
            let model = try await model()
            #expect(!model.isSongFromTemplate)
            model.choose(.birthday)
            #expect(model.isSongFromTemplate)
            model.keepSong()
            #expect(!model.isSongFromTemplate && model.music == Template.birthday.song)
            for template in [Template.tet, .travel, nil] {
                model.choose(template)
                #expect(model.music == Template.birthday.song && !model.isSongFromTemplate)
            }
            // Tet has none, so there is nothing to keep. And who wants none can say so before there is any.
            let other = try await self.model()
            other.choose(.tet)
            #expect(!other.isSongFromTemplate)
            other.keepSong()
            #expect(!other.session.plan.hasDeclinedMusic)
            other.use(nil)
            other.choose(.travel)
            #expect(other.music == nil && other.look.title == Template.travel.titles[0])
        }
    }

    @Test func noMusicAndABackgroundAreDecisionsToo() async throws {
        try await withSongs {
            let model = try await model()
            model.choose(.birthday)
            model.use(nil)
            for template in [Template.travel, .tet, .birthday] {
                model.choose(template)
                #expect(model.music == nil && model.look.title == template.titles[0])
            }
            model.changeLook { $0.backdrop = .slate }
            model.choose(nil)
            #expect(model.look.backdrop == .slate && model.look.title.isEmpty && model.music == nil)
        }
    }

    /// Who has decided what is kept with the work. Work that says nothing about it is all the user's own.
    @Test func whoHasDecidedIsKept() async throws {
        try await withSongs {
            let model = try await model(), file = folder.url.appending(path: "support/unfinished.json")
            model.choose(.birthday)
            model.use(nil)
            let work = UnfinishedWork(file: file)
            try work.keep(model.session.plan)
            work.handOver()
            @MainActor func found() throws -> EditPlan {
                let next = UnfinishedWork(file: file)
                defer { next.handOver() }
                guard case .plan(let plan) = next.find() else { throw CocoaError(.fileReadCorruptFile) }
                return plan
            }
            var plan = try found()
            #expect(plan.look == model.look && plan.fromTemplate == [.title, .backdrop] && plan.hasDeclinedMusic)
            plan.use(.travel, hasPhotoMotion: true)
            #expect(plan.look.title == Template.travel.titles[0] && plan.music == nil)

            var fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]), all = try #require(fields["plan"] as? [String: Any])
            #expect(all.removeValue(forKey: "fromTemplate") != nil && all.removeValue(forKey: "hasDeclinedMusic") != nil)
            fields["plan"] = all
            try JSONSerialization.data(withJSONObject: fields).write(to: file)
            plan = try found()
            plan.use(.travel, hasPhotoMotion: true)
            #expect(plan.look.title == Template.birthday.titles[0] && plan.music == Template.travel.song)
        }
    }

    @Test func nobodyGetsMotionWhoHasAskedForLess() async throws {
        let model = try await model(reducesMotion: true)
        model.choose(.travel)
        #expect(!model.look.hasPhotoMotion && model.look.hasFades)
    }

    // MARK: The drawings

    /// Something is drawn, near the edges, and the words are as easy to read as without.
    @Test(arguments: Look.Accent.allCases, [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920)])
    func theDrawingLeavesTheWordsAlone(accent: Look.Accent, size: CGSize) throws {
        for backdrop in Look.Backdrop.allCases {
            for text in ["Tết", "Chuyến đi Đà Lạt của cả gia đình mình – mùa hè năm hai nghìn không trăm hai mươi"] {
                let card = Card(text: text, backdrop: backdrop, neighbor: nil, size: size, accent: accent), (words, area) = card.layout()
                let plain = try #require(Card(text: "", backdrop: backdrop, neighbor: nil, size: size).image()).pixels
                let drawn = try #require(Card(text: "", backdrop: backdrop, neighbor: nil, size: size, accent: accent).image()).pixels
                #expect(card.lines(words, width: area.width).joined() == card.text)
                var inside = 0, outside = 0
                for x in stride(from: 5, to: Int(size.width), by: 10) {
                    for y in stride(from: 5, to: Int(size.height), by: 10) where abs(brightness(of: plain, x: x, y: y) - brightness(of: drawn, x: x, y: y)) > 12 {
                        // Letters are placed from the bottom, and the area lies in the middle, so that makes no difference.
                        if area.contains(CGPoint(x: x, y: Int(size.height) - y)) { inside += 1 } else { outside += 1 }
                    }
                }
                #expect(outside > 100 && inside == 0, "\(accent), \(backdrop), \(text.count) letters: \(inside) inside, \(outside) outside")
            }
        }
    }

    // MARK: Earlier versions

    /// Written by version 1.5, with the names changed: a look, and a song from the internet.
    @Test func workOfVersion15IsFoundWithoutATemplate() throws {
        let clip = #"{"id":"6C0B1F9E-5B0F-4C39-9C3B-2D7C0E1A0003","media":{"photo":{"_0":"file:///tmp/b.jpg"}},"duration":{"value":5,"timescale":1},"pictureStarts":[],"moments":[]}"#
        let look = #"{"backdrop":"cream","hasFades":true,"hasPhotoMotion":false,"title":"Tết","note":""}"#
        let song = #"{"id":"sea","title":{"en":"Sea","vi":"Biển"},"mood":"calm","size":1000,"seconds":60,"sha256":"\#(String(repeating: "a", count: 64))"}"#
        let old = #"{"version":1,"name":"Tết ở quê","plan":{"clips":[\#(clip)],"look":\#(look),"music":{"song":{"online":{"_0":\#(song)}},"gain":1.25,"height":0.875}}}"#
        let file = folder.url.appending(path: "support/unfinished.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(old.utf8).write(to: file)
        let work = UnfinishedWork(file: file)
        guard case .plan(var plan) = work.find() else { Issue.record("not found"); return }
        #expect(plan.look.title == "Tết" && plan.look.accent == nil && plan.template == nil && plan.music?.online?.id == "sea" && work.name == "Tết ở quê" && plan.clips.count == 1)
        // And with a template it is kept and found again.
        plan.look.accent = .blossoms
        try work.keep(plan)
        work.handOver()
        let next = UnfinishedWork(file: file)
        #expect(next.find() == .plan(plan) && plan.template == .tet)
        next.handOver()
        // One that this version does not know is from a later one, and stays where it is.
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(text.contains("\"blossoms\""))
        try Data(text.replacing("\"blossoms\"", with: "\"lanterns\"").utf8).write(to: file)
        #expect(UnfinishedWork(file: file).find() == .unreadable)
    }

    /// Written by version 1.6, with the place of the photo changed. The song was called "Festive" then. The work only says its id, so it
    /// is the same recording, as loud as before, under its new name.
    @Test func workOfVersion16KeepsTheSongThatWasRenamed() async throws {
        let photo = #""media":{"photo":{"_0":"file:\/\/\/tmp\/b.jpeg"}},"duration":{"value":5,"timescale":1},"id":"B82148FC-C41B-4BBD-9068-A8EB7016863D""#
        let stamp = #"{"contents":"HdtVmvsSFeWTCY8H0Q98lnwbYiYmiJ97T4QHtRSQsLc=","trace":{"size":5837,"modified":1798640078247584570,"number":359476680,"device":16777234,"touched":1798640078247756487}}"#
        let look = #"{"title":"Happy New Year","note":"","accent":"blossoms","hasFades":true,"backdrop":"cream","hasPhotoMotion":true}"#
        let music = #"{"height":0.8195966446293296,"gain":0.8035261221856173,"song":{"builtIn":{"_0":"festive"}}}"#
        let old = #"{"plan":{"clips":[{\#(photo),"file":\#(stamp),"moments":[],"pictureStarts":[]}],"look":\#(look),"fromTemplate":["backdrop","title"],"hasDeclinedMusic":false,"music":\#(music)},"version":1}"#
        let file = folder.url.appending(path: "support/unfinished.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(old.utf8).write(to: file)
        try await withSongs {
            let work = UnfinishedWork(file: file)
            guard case .plan(let plan) = work.find(), let music = plan.music else { Issue.record("not found"); return }
            let song = try #require(songs.songs.first { $0.id == "festive" })
            #expect(song.title(in: "en") == "Medieval Feast" && song.title(in: "vi") == "Yến tiệc châu Âu xưa" && music.name == song.title(in: Locale.appLanguage))
            #expect(plan.template == .tet && music.isSame(as: Music(song)) && music.gain == Music(song).gain && music.height == Music(song).height)
            #expect(try await music.file().lastPathComponent == "festive.m4a")
            #expect(try await music.sound().range.duration >= SongFile.shortest)
            // What is written next says the same about the song.
            try work.keep(plan)
            #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains(#""builtIn":{"_0":"festive"}"#))
        }
    }

    // MARK: A whole video

    /// From picked items to the finished file: a photo as HEIC and a Live Photo's picture, a video with sound and an HDR one, with a
    /// template on top. What is watched is what is saved, in pictures and in sound.
    @Test func aVideoOfPickedItemsWithATemplate() async throws {
        try await withSongs {
            let size = CGSize(width: 640, height: 360), copies = PhotosCopies(folder: folder.url.appending(path: "From Photos"))
            func item(_ name: String, _ types: [UTType], _ url: URL) -> PhotosItem {
                let provider = NSItemProvider()
                provider.suggestedName = name
                for type in types { provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { $0(url, false, nil); return nil } }
                return PhotosItem(provider)
            }
            let items = [
                item("IMG_1", [.heic], try Fixture(size: CGSize(width: 900, height: 1200), showsStripes: true).writePhoto(as: .heic, in: folder)),
                item("IMG_2", [.quickTimeMovie], try await Fixture(size: size, frames: 60, sound: .init(tones: [0...2]), showsStripes: true).write(in: folder)),
                item("IMG_3", [.quickTimeMovie, .heic], try Fixture(size: size, showsStripes: true).writePhoto(as: .heic, in: folder)),
                item("IMG_4", [.quickTimeMovie], try await Fixture(size: size, frames: 60, codec: .hevc, light: .hlg, showsStripes: true).write(in: folder)),
            ]
            let model = AppModel(updates: UpdateModel(updater: nil), copies: copies, reducesMotion: { false })
            await model.take(items, for: .more)
            #expect(model.rejections.isEmpty && model.clips.map(\.isPhoto) == [true, false, true, false])
            model.choose(.birthday)
            model.changeLook { $0.note = Template.birthday.notes[0] }
            let assembly = try await Assembly(model.session.plan)
            #expect(assembly.pieces.map(\.content).first == .title && assembly.pieces.map(\.content).last == .note)
            model.save(to: .init(folder: folder.url, name: "Birthday"))
            try await waitUntil { !model.isSaving }
            guard case .done(let url) = model.saving else { Issue.record("\(model.saving as Any)"); return }

            let saved = try await decodedPictures(of: url)
            #expect(saved.count == assembly.pictureCount)
            let generator = AVAssetImageGenerator(asset: assembly.composition)
            generator.videoComposition = assembly.videoComposition
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
            let count = saved.count
            for index in [0, 40, 100, 115, 180, 260, count / 2, count - 150, count - 60, count - 1] {
                let shown = try await generator.image(at: CMTime(value: CMTimeValue(index), timescale: 30)).image.pixels
                for x in stride(from: 40, to: Int(assembly.pictureSize.width), by: 80) {
                    for y in [20, 300, 540, Int(assembly.pictureSize.height) - 20] {
                        let (one, other) = (brightness(of: shown, x: x, y: y), brightness(of: saved[index], x: x, y: y))
                        #expect(abs(one - other) <= 12, "at \(index), \(x), \(y): \(one) and \(other)")
                    }
                }
            }
            let watched = try await mixedSound(of: assembly), heard = try await DecodedVideo(url).left
            #expect(heard.count == count * 1600)
            func levels(_ samples: [Float]) -> [Float] { stride(from: 0, to: min(samples.count, watched.count) - 4799, by: 4800).map { start in
                (samples[start..<start + 4800].reduce(0) { $0 + $1 * $1 } / 4800).squareRoot()
            } }
            let (one, other) = (levels(watched), levels(heard))
            #expect(one.max()! > 0.05 && zip(one, other).allSatisfy { abs($0 - $1) < 0.02 }, "\(zip(one, other).map { abs($0 - $1) }.max()!)")
        }
    }

    private func decodedPictures(of url: URL) async throws -> [CVPixelBuffer] {
        let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        #expect(reader.startReading())
        var pictures: [CVPixelBuffer] = []
        while let sample = output.copyNextSampleBuffer() { if let picture = sample.imageBuffer { pictures.append(picture) } }
        return pictures
    }
}
