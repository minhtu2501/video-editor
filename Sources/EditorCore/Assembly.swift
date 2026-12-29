@preconcurrency import AVFoundation

/// The clips joined together, ready to be watched or saved. Preview and saving both use this,
/// so what the user watches is what gets saved.
///
/// Every kept part starts exactly on one of the result's 30 pictures per second and gets as many whole pictures
/// as it needs, rounded up. Picture and sound therefore always change together, nothing kept is lost, and nothing
/// after the end mark gets in: when a part ends between two pictures, the rest of its last picture is silent.
public struct Assembly: @unchecked Sendable {
    public static let pictureSize = CGSize(width: 1920, height: 1080)
    public static let frameDuration = CMTime(value: 1, timescale: 30)

    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    /// How many pictures the result has.
    let pictureCount: Int

    public init(_ clips: [Clip]) async throws {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClipProblem.unreadable }
        var audio: AVMutableCompositionTrack?
        var instructions: [AVVideoCompositionInstruction] = []
        var pictureCount = 0

        for clip in clips {
            try Task.checkCancellation()
            let source = try await SourceTracks(url: clip.url)
            let transform = Self.aspectFit(source.pictureSize)
            for kept in clip.keptRanges {
                let cursor = CMTimeMultiply(Self.frameDuration, multiplier: Int32(pictureCount))
                let pictures = Self.pictures(for: kept.duration)
                let duration = CMTimeMultiply(Self.frameDuration, multiplier: Int32(pictures))
                let sourceRange = CMTimeRange(start: source.origin + kept.start, duration: min(kept.duration, duration))
                try video.insertTimeRange(sourceRange, of: source.video, at: cursor)

                // Wherever the clip has no sound, nothing is inserted and that stretch stays silent.
                if let sound = source.audio {
                    let audible = sourceRange.intersection(sound.range)
                    if audible.duration > .zero {
                        if audio == nil {
                            audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                        }
                        try audio?.insertTimeRange(audible, of: sound.track, at: cursor + (audible.start - sourceRange.start))
                    }
                }

                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
                layer.setTransform(transform, at: cursor)
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = CMTimeRange(start: cursor, duration: duration)
                instruction.layerInstructions = [layer]
                instructions.append(instruction)
                pictureCount += pictures
            }
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = Self.pictureSize
        videoComposition.frameDuration = Self.frameDuration
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        videoComposition.instructions = instructions
        self.pictureCount = pictureCount
        self.composition = composition
        self.videoComposition = videoComposition
    }

    /// Files round their times, so up to 2 ms past a whole picture is not worth another one.
    private static func pictures(for duration: CMTime) -> Int {
        let rounding = CMTime(value: 2, timescale: 1000)
        return max(1, Int(CMTimeConvertScale(duration - rounding, timescale: frameDuration.timescale,
                                             method: .roundTowardPositiveInfinity).value))
    }

    /// Scales the whole picture to fit and centers it, leaving black bars instead of cropping.
    static func aspectFit(_ size: CGSize) -> CGAffineTransform {
        let scale = min(pictureSize.width / size.width, pictureSize.height / size.height)
        return CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(
            translationX: (pictureSize.width - size.width * scale) / 2,
            y: (pictureSize.height - size.height * scale) / 2))
    }
}
