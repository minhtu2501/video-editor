@preconcurrency import AVFoundation

/// The clips joined together, ready to be watched or saved. Preview and saving both use this,
/// so what the user watches is what gets saved.
///
/// Every kept part starts exactly on one of the result's 30 pictures per second and gets as many whole pictures
/// as it needs, rounded up. Picture and sound therefore always change together, nothing kept is lost, and nothing
/// after the end mark gets in: when a part ends between two pictures, the rest of its last picture is silent. The sound is
/// cut to the nearest of its 48,000 samples per second.
///
/// The result is upright when upright clips fill most of its time, and otherwise landscape. The other clips are
/// shown whole, with a backdrop beside them.
public struct Assembly: @unchecked Sendable {
    public static let frameDuration = CMTime(value: 1, timescale: 30)

    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    /// How loud everything is while one part turns into the next, and the music always. Nil if nothing ever changes.
    public let audioMix: AVAudioMix?
    /// The kept parts and cards in the order they are shown.
    public let pieces: [Piece]
    public let pictureSize: CGSize
    /// What is on screen, one after the other without a gap.
    let scenes: [Scene]
    /// How many pictures the result has.
    let pictureCount: Int

    public struct Piece: Equatable, Sendable {
        public enum Content: Equatable, Sendable { case title, note, part(Clip.ID) }
        public let content: Content
        /// In the joined video: the first moment at which nothing else is seen any more.
        public let start: CMTime
        public var clip: Clip.ID? { if case .part(let id) = content { id } else { nil } }
    }

    /// The clips by themselves, with nothing added. While parts are picked, every picture has to be where the clip has it.
    public init(_ clips: [Clip], goingOn: @escaping @Sendable () -> Void = {}) async throws { try await self.init(EditPlan(clips: clips, look: .plain), goingOn: goingOn) }

    /// `goingOn` is called before every clip that is looked at, and while its sound is listened to, because each may take a while.
    public init(_ plan: EditPlan, goingOn: @escaping @Sendable () -> Void = {}) async throws {
        let clips = plan.clips, look = plan.look, schedule = Schedule(plan)
        let lanes = try Lanes()

        var sources: [Source] = []
        for clip in clips {
            try Task.checkCancellation()
            goingOn()
            try clip.checkFile()
            switch clip.media {
            case .video(let url): sources.append(.video(try await SourceTracks(url: url)))
            case .photo(let url): sources.append(.photo(try Photo(url: url, file: clip.file)))
            }
        }
        // Comes early, because without it there is no video, and what follows takes longer.
        let song = if let music = plan.music { try await music.sound() } else { SoundTrack?.none }
        /// The parts with sound that can be heard.
        var talking: Set<Int> = []
        var peak = 0.0
        let pictureSize = Self.pictureSize(for: zip(clips, sources).map { clip, source in
            (source.pictureSize, clip.keptRanges.reduce(0) { $0 + Self.pictures(for: $1.duration) })
        })
        /// The words, on what is next to them.
        func card(_ text: String, nextTo clip: Clip, at time: CMTime) async throws -> Shot.Content {
            goingOn()
            // Should this one picture not come, there is a plain colour behind the words.
            let neighbor = look.backdrop == .soft ? try? await clip.thumbnail(at: time) : nil
            try Task.checkCancellation()
            return .card(Card(text: text, backdrop: look.backdrop, neighbor: neighbor, size: pictureSize, accent: look.accent))
        }

        var shots: [Shot] = []
        var pieces: [Piece] = []
        for (place, entry) in schedule.entries.enumerated() {
            try Task.checkCancellation()
            let range = Self.time(entry.first, entry.count)
            // The next one begins before this one is over.
            if entry.fade > 0 { lanes.change() }
            let content: Shot.Content, piece: Piece.Content, placement: CGAffineTransform
            var grows = false
            switch entry.content {
            case .title, .note:
                piece = entry.content == .title ? .title : .note
                content = entry.content == .title ? try await card(look.title, nextTo: clips[0], at: clips[0].keptRanges[0].start)
                    : try await card(look.note, nextTo: clips[clips.count - 1], at: clips[clips.count - 1].lastKeptPicture)
                placement = CGAffineTransform(scaleX: pictureSize.width, y: pictureSize.height)
                try await lanes.fill(range)
            case .part(let index, let kept):
                let clip = clips[index], source = sources[index]
                piece = .part(clip.id)
                placement = source.turn.concatenating(Self.aspectFit(source.pictureSize, in: pictureSize))
                switch source {
                case .photo(let photo):
                    try await lanes.fill(range)
                    content = .photo(photo)
                    grows = look.hasPhotoMotion
                case .video(let source):
                    let sourceRange = CMTimeRange(start: source.origin + kept.start, duration: min(kept.duration, range.duration))
                    let track = try lanes.show(sourceRange, of: source.video, at: range.start)
                    // Wherever the clip has no sound, it stays silent.
                    if !clip.isMuted, let sound = source.audio {
                        let wanted = Self.onSoundClock(sourceRange), audible = wanted.intersection(Self.onSoundClock(sound.range, isInside: true))
                        if audible.duration > .zero {
                            try await lanes.play(audible, of: sound.track, at: range.start + (audible.start - wanted.start))
                            if song != nil {
                                let heard = try await SoundTrack(asset: source.asset, track: sound.track, range: audible).heard(in: clip.url, stamp: clip.file, goingOn: goingOn)
                                if heard.isTalking { talking.insert(place) }
                                peak = max(peak, heard.peak)
                            }
                        }
                    }
                    content = .video(track.trackID, source.colors)
                }
            }
            shots.append(Shot(timeRange: range, content: content, placement: placement, grows: grows))
            pieces.append(Piece(content: piece, start: Self.time(entry.first + entry.fade, 0).start))
            lanes.soften(Self.time(entry.first, entry.fade))
        }

        if let song, let music = plan.music {
            // From when nothing else is seen any more until the next one begins to come.
            let talks = schedule.entries.indices.filter(talking.contains).map { index in
                let entry = schedule.entries[index], next = index + 1 < schedule.entries.count ? schedule.entries[index + 1].first : schedule.pictureCount
                return (entry.first + entry.fade) * MovieWriter.samplesPerPicture..<next * MovieWriter.samplesPerPicture
            }
            if lanes.hasSound { lanes.level = MusicBed.level(for: music.height, besideClips: peak) }
            try await lanes.play(MusicBed(under: schedule.pictureCount * MovieWriter.samplesPerPicture, songOf: Int(song.range.duration.value),
                                    gain: music.gain, talks: talks), of: song)
        }

        let opening = Self.time(0, schedule.opening), closing = Self.time(schedule.pictureCount - schedule.closing, schedule.closing)
        var scenes: [Scene] = []
        for (index, entry) in schedule.entries.enumerated() {
            func add(_ range: CMTimeRange, _ shots: [Shot]) {
                scenes.append(Scene(timeRange: range, shots: shots, backdrop: look.backdrop, opening: opening, closing: closing))
            }
            if entry.fade > 0 { add(Self.time(entry.first, entry.fade), [shots[index - 1], shots[index]]) }
            let alone = entry.first + entry.fade, next = index + 1 < schedule.entries.count ? schedule.entries[index + 1].first : schedule.pictureCount
            add(Self.time(alone, next - alone), [shots[index]])
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = Composer.self
        videoComposition.renderSize = pictureSize
        videoComposition.frameDuration = Self.frameDuration
        videoComposition.colorPrimaries = StoredColors.ordinary.primaries
        videoComposition.colorTransferFunction = StoredColors.ordinary.transfer
        videoComposition.colorYCbCrMatrix = StoredColors.ordinary.matrix
        videoComposition.instructions = scenes
        self.pictureSize = pictureSize
        self.scenes = scenes
        self.pictureCount = schedule.pictureCount
        self.pieces = pieces
        composition = try lanes.finished()
        audioMix = lanes.audioMix(opening: opening, closing: closing)
        self.videoComposition = videoComposition
    }

    /// A stretch of the result, given in pictures.
    private static func time(_ first: Int, _ count: Int) -> CMTimeRange {
        CMTimeRange(start: CMTimeMultiply(frameDuration, multiplier: Int32(first)), duration: CMTimeMultiply(frameDuration, multiplier: Int32(count)))
    }

    private enum Source {
        case video(SourceTracks), photo(Photo)

        var pictureSize: CGSize {
            switch self {
            case .video(let tracks): tracks.pictureSize
            case .photo(let photo): photo.size
            }
        }

        /// From the picture, seen as a square of size 1, to the upright one.
        var turn: CGAffineTransform {
            switch self {
            case .video(let tracks): tracks.turn
            case .photo(let photo): CGAffineTransform(scaleX: photo.size.width, y: photo.size.height)
            }
        }
    }

    /// Files round their times, so up to 2 ms past a whole picture is not worth another one.
    static func pictures(for duration: CMTime) -> Int {
        let rounding = CMTime(value: 2, timescale: 1000)
        return max(1, Int(CMTimeConvertScale(duration - rounding, timescale: frameDuration.timescale,
                                             method: .roundTowardPositiveInfinity).value))
    }

    /// The same stretch on the clock of the result's sound. Cut at times that no clock can count together with the samples of
    /// the sound, macOS plays a little too little of it, or stops reading it for good. Every part of the result begins on this
    /// clock, too, so nothing adds up, and parts that follow each other still do. With `isInside`, the result never reaches
    /// further than the stretch itself.
    static func onSoundClock(_ range: CMTimeRange, isInside: Bool = false) -> CMTimeRange {
        let clock = CMTimeScale(MovieWriter.sampleRate)
        return CMTimeRange(start: range.start.convertScale(clock, method: isInside ? .roundTowardPositiveInfinity : .default),
                           end: range.end.convertScale(clock, method: isInside ? .roundTowardNegativeInfinity : .default))
    }

    /// Whichever orientation is on screen longest wins; landscape when it is a tie.
    private static func pictureSize(for shown: [(size: CGSize, pictures: Int)]) -> CGSize {
        let upright = shown.reduce(0) { $1.size.height > $1.size.width ? $0 + $1.pictures : $0 - $1.pictures }
        return upright > 0 ? CGSize(width: 1080, height: 1920) : CGSize(width: 1920, height: 1080)
    }

    /// Scales the whole picture to fit and centers it, leaving black bars instead of cropping.
    private static func aspectFit(_ size: CGSize, in frame: CGSize) -> CGAffineTransform {
        let scale = min(frame.width / size.width, frame.height / size.height)
        return CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(
            translationX: (frame.width - size.width * scale) / 2,
            y: (frame.height - size.height * scale) / 2))
    }
}
