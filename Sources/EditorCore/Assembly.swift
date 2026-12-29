@preconcurrency import AVFoundation

/// The clips joined together, ready to be watched or saved. Preview and saving both use this,
/// so what the user watches is what gets saved.
public struct Assembly: @unchecked Sendable {
    public static let pictureSize = CGSize(width: 1920, height: 1080)
    public static let frameDuration = CMTime(value: 1, timescale: 30)

    public let composition: AVComposition
    public let videoComposition: AVVideoComposition

    public init(_ clips: [Clip]) async throws {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClipProblem.unreadable }
        var audio: AVMutableCompositionTrack?
        var instructions: [AVVideoCompositionInstruction] = []
        var cursor = CMTime.zero

        for clip in clips {
            let source = try await SourceTracks(url: clip.url)
            let transform = Self.aspectFit(source.pictureSize)
            for kept in clip.keptRanges {
                let sourceRange = CMTimeRange(start: source.origin + kept.start, duration: kept.duration)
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
                instruction.timeRange = CMTimeRange(start: cursor, duration: kept.duration)
                instruction.layerInstructions = [layer]
                instructions.append(instruction)
                cursor = cursor + kept.duration
            }
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = Self.pictureSize
        videoComposition.frameDuration = Self.frameDuration
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        videoComposition.instructions = instructions
        self.composition = composition
        self.videoComposition = videoComposition
    }

    /// Scales the whole picture to fit and centers it, leaving black bars instead of cropping.
    static func aspectFit(_ size: CGSize) -> CGAffineTransform {
        let scale = min(pictureSize.width / size.width, pictureSize.height / size.height)
        return CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(
            translationX: (pictureSize.width - size.width * scale) / 2,
            y: (pictureSize.height - size.height * scale) / 2))
    }
}
