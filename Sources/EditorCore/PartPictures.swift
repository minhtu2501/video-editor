@preconcurrency import AVFoundation

/// Finds the picture of a part that is on screen at a moment. Pictures come one after the other, each with the time it
/// appears, and stay until the next one is due.
struct PictureChoice<Picture> {
    private var current: Picture?
    private var waiting: (start: CMTime, picture: Picture)?
    private var isOver = false

    /// Should the first picture come late, it is shown early: there is no other one of this part. Nil if there is none at all.
    /// `next` gives the pictures in their order, and nil after the last one. Time only ever goes on.
    mutating func picture(at time: CMTime, next: () throws -> (start: CMTime, picture: Picture)?) rethrows -> Picture? {
        while !isOver, waiting.map({ $0.start <= time }) ?? true {
            if let waiting { current = waiting.picture }
            waiting = try next()
            isOver = waiting == nil
        }
        if current == nil { current = waiting?.picture }
        return current
    }
}

/// The pictures of one kept part of a video, as they are stored.
///
/// Each stretch from a single place in a single file gets a reader of its own. One reader for more than that stops for good
/// now and then where two stretches meet, if much else is going on. So does `AVAssetReaderVideoCompositionOutput`, which also
/// loses a picture at times and shows the next one in its place.
final class PartPictures {
    private let composition: AVComposition
    private let track: AVCompositionTrack
    private let attributes: [String: any Sendable]?
    private var stretches: ArraySlice<CMTimeRange>
    private var source: (reader: AVAssetReader, output: AVAssetReaderTrackOutput)?
    private var choice = PictureChoice<CVPixelBuffer>()

    init(of track: AVCompositionTrack, in composition: AVComposition, during range: CMTimeRange, attributes: [String: any Sendable]?) {
        self.composition = composition
        self.track = track
        self.attributes = attributes
        stretches = track.segments.filter { !$0.isEmpty }.map { $0.timeMapping.target.intersection(range) }.filter { $0.duration > .zero }[...]
    }

    func picture(at time: CMTime) throws -> CVPixelBuffer {
        guard let picture = try choice.picture(at: time, next: next) else { throw SaveProblem.failed }
        return picture
    }

    private func next() throws -> (start: CMTime, picture: CVPixelBuffer)? {
        while true {
            if let sample = source?.output.copyNextSampleBuffer() {
                guard let image = sample.imageBuffer else { throw SaveProblem.failed }
                return (sample.presentationTimeStamp, image)
            }
            if let reader = source?.reader, reader.status == .failed { throw reader.error ?? SaveProblem.failed }
            guard let stretch = stretches.popFirst() else { return nil }
            let reader = try AVAssetReader(asset: composition)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: attributes)
            output.alwaysCopiesSampleData = false
            reader.timeRange = stretch
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? SaveProblem.failed }
            source = (reader, output)
        }
    }

    /// Not while a picture is being read.
    func close() { if source?.reader.status == .reading { source?.reader.cancelReading() } }
}
