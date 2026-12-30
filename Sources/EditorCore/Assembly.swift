@preconcurrency import AVFoundation

/// The clips joined together, ready to be watched or saved. Preview and saving both use this,
/// so what the user watches is what gets saved.
///
/// Every kept part starts exactly on one of the result's 30 pictures per second and gets as many whole pictures
/// as it needs, rounded up. Picture and sound therefore always change together, nothing kept is lost, and nothing
/// after the end mark gets in: when a part ends between two pictures, the rest of its last picture is silent.
///
/// The result is upright when upright clips fill most of its time, and otherwise landscape. The other clips are
/// shown whole, with black beside them.
public struct Assembly: @unchecked Sendable {
    public static let frameDuration = CMTime(value: 1, timescale: 30)

    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    /// The kept parts in the order they are shown.
    public let pieces: [Piece]
    let pictureSize: CGSize
    /// What is on screen, one after the other without a gap.
    let shots: [Shot]
    /// How many pictures the result has.
    let pictureCount: Int

    public struct Piece: Equatable, Sendable {
        public let clip: Clip.ID
        /// In the joined video.
        public let start: CMTime
    }

    /// `goingOn` is called before every clip that is looked at, because each may take a while.
    public init(_ clips: [Clip], goingOn: () -> Void = {}) async throws {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClipProblem.unreadable }
        var audio: AVMutableCompositionTrack?
        var shots: [Shot] = []
        var pieces: [Piece] = []
        var pictureCount = 0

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
        let pictureSize = Self.pictureSize(for: zip(clips, sources).map { clip, source in
            (source.pictureSize, clip.keptRanges.reduce(0) { $0 + Self.pictures(for: $1.duration) })
        })
        let blank = clips.contains(where: \.isPhoto) ? try await BlankMovie.track() : nil

        for (clip, source) in zip(clips, sources) {
            try Task.checkCancellation()
            let placement = source.turn.concatenating(Self.aspectFit(source.pictureSize, in: pictureSize))
            for kept in clip.keptRanges {
                let cursor = CMTimeMultiply(Self.frameDuration, multiplier: Int32(pictureCount))
                let pictures = Self.pictures(for: kept.duration)
                let duration = CMTimeMultiply(Self.frameDuration, multiplier: Int32(pictures))
                func show(_ content: Shot.Content) {
                    pieces.append(Piece(clip: clip.id, start: cursor))
                    shots.append(Shot(timeRange: CMTimeRange(start: cursor, duration: duration), content: content, placement: placement))
                    pictureCount += pictures
                }
                guard case .video(let source) = source else {
                    if case .photo(let photo) = source, let blank {
                        try video.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: blank.track, at: cursor)
                        show(.photo(photo))
                    }
                    continue
                }
                let sourceRange = CMTimeRange(start: source.origin + kept.start, duration: min(kept.duration, duration))
                try video.insertTimeRange(sourceRange, of: source.video, at: cursor)

                // Wherever the clip has no sound, nothing is inserted and that stretch stays silent.
                if let sound = source.audio {
                    let wanted = Self.onSoundClock(sourceRange), audible = wanted.intersection(Self.onSoundClock(sound.range, isInside: true))
                    if audible.duration > .zero {
                        if audio == nil {
                            audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                        }
                        try audio?.insertTimeRange(audible, of: sound.track, at: cursor + (audible.start - wanted.start))
                    }
                }

                show(.video(video.trackID, source.colors))
            }
        }

        try video.labelAsOrdinaryColors()

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = Composer.self
        videoComposition.renderSize = pictureSize
        videoComposition.frameDuration = Self.frameDuration
        videoComposition.colorPrimaries = StoredColors.ordinary.primaries
        videoComposition.colorTransferFunction = StoredColors.ordinary.transfer
        videoComposition.colorYCbCrMatrix = StoredColors.ordinary.matrix
        videoComposition.instructions = shots
        self.pictureSize = pictureSize
        self.shots = shots
        self.pictureCount = pictureCount
        self.pieces = pieces
        self.composition = composition
        self.videoComposition = videoComposition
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
    private static func onSoundClock(_ range: CMTimeRange, isInside: Bool = false) -> CMTimeRange {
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
