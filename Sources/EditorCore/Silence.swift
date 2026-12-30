import AVFoundation

/// A stretch of silence, to fill the gaps in a track with sound: photos, cards, and clips that are silent or on another track.
///
/// After a gap macOS puts sound with 44,100 samples a second, which most phones record, too early or too late: by 6 ms or
/// so each time, and in a long video that adds up. Behind silence that is really there it stays in its place, if that has as
/// many samples a second as the sound itself.
enum Silence {
    static let length = CMTime(value: 21, timescale: 2)
    /// Gaps of less than a picture stay as they are. Most parts end with one, because they end inside a picture. In all that was
    /// tried they moved nothing, but a piece of silence of 13 ms in such a gap once cost the next part its first 72 ms. Why is
    /// not known, and it never happened again. So this is what has worked, not a promise of macOS.
    static let leastGap = Assembly.frameDuration

    /// How much of it comes next in a gap that is this long. What is left for the last piece is never tiny.
    static func piece(of gap: CMTime) -> CMTime { gap <= length ? gap : length - CMTime(value: 1, timescale: 2) }

    /// How many samples a second there are once the sound is unpacked. One kind of AAC states only half as many.
    static func sampleRate(of track: AVAssetTrack) async throws -> Int {
        guard let format = try await track.load(.formatDescriptions).first else { return MovieWriter.sampleRate }
        let rate = CMAudioFormatDescriptionGetRichestDecodableFormat(format)?.pointee.mASBD.mSampleRate ?? format.audioStreamBasicDescription?.mSampleRate ?? 0
        return rate >= 1 ? Int(rate) : MovieWriter.sampleRate
    }

    /// With as many samples a second as the sound it is put next to.
    static func track(_ sampleRate: Int) async throws -> (asset: AVURLAsset, track: AVAssetTrack) {
        let size = Int(length.seconds * Double(sampleRate)) * 2
        // A plain WAV file: one channel with 16 bits a sample.
        var data = Data()
        func add(_ text: String) { data.append(contentsOf: text.utf8) }
        func add(_ number: Int, bytes: Int) {
            for index in 0..<bytes { data.append(UInt8(truncatingIfNeeded: number >> (8 * index))) }
        }
        add("RIFF"); add(36 + size, bytes: 4); add("WAVEfmt "); add(16, bytes: 4)
        add(1, bytes: 2); add(1, bytes: 2); add(sampleRate, bytes: 4); add(sampleRate * 2, bytes: 4); add(2, bytes: 2); add(16, bytes: 2)
        add("data"); add(size, bytes: 4)
        data.append(Data(count: size))
        let url = FileManager.default.temporaryDirectory.appending(path: "com.minhtu2501.video-editor.silence-\(sampleRate).wav")
        if try !FileManager.default.fileExists(atPath: url.path) || Data(contentsOf: url) != data {
            try data.write(to: url, options: .atomic)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw ClipProblem.unreadable }
        return (asset, track)
    }
}
