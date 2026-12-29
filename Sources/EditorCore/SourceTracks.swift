@preconcurrency import AVFoundation

/// The picture and sound of a source file, with the clock that both are measured against.
struct SourceTracks: @unchecked Sendable {
    /// Tracks only hold their file weakly, so it has to be kept here.
    let asset: AVURLAsset
    let video: AVAssetTrack
    /// Where the first picture appears on the file's own clock. Clip time zero.
    let origin: CMTime
    let end: CMTime
    /// How large the picture is once it is upright.
    let pictureSize: CGSize
    /// From the stored picture, seen as a square of size 1, to the upright one.
    let turn: CGAffineTransform
    let colors: StoredColors
    let audio: (track: AVAssetTrack, range: CMTimeRange)?

    init(url: URL) async throws(ClipProblem) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        self.asset = asset
        do {
            guard let video = try await Self.mainTrack(of: .video, in: asset),
                  let range = try await Self.presentedRange(of: video) else { throw ClipProblem.unreadable }
            self.video = video
            origin = range.start
            end = range.end
            let (stored, transform, formats) = try await video.load(.naturalSize, .preferredTransform, .formatDescriptions)
            let shown = CGRect(origin: .zero, size: stored).applying(transform)
            guard shown.width > 0, shown.height > 0, let format = formats.first else { throw ClipProblem.unreadable }
            pictureSize = shown.size
            turn = CGAffineTransform(scaleX: stored.width, y: stored.height).concatenating(transform)
                .concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
            colors = StoredColors(format)
            if let track = try await Self.mainTrack(of: .audio, in: asset),
               let range = try await Self.presentedRange(of: track) {
                audio = (track, range)
            } else {
                audio = nil
            }
        } catch {
            throw FileManager.default.fileExists(atPath: url.path) ? ClipProblem.unreadable : ClipProblem.missing
        }
    }

    /// The first track that is switched on, as a player would choose. Attached stills do not count.
    private static func mainTrack(of type: AVMediaType, in asset: AVAsset) async throws -> AVAssetTrack? {
        for track in try await asset.loadTracks(withMediaType: type) {
            let (isEnabled, traits) = try await track.load(.isEnabled, .mediaCharacteristics)
            if isEnabled, !traits.contains(.isAuxiliaryContent) { return track }
        }
        return nil
    }

    /// From the first to the last moment the track really shows or plays something.
    private static func presentedRange(of track: AVAssetTrack) async throws -> CMTimeRange? {
        let filled = try await track.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping.target)
        guard let first = filled.first, let last = filled.last else { return nil }
        return CMTimeRange(start: first.start, end: last.end)
    }
}
