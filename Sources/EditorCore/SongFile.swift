@preconcurrency import AVFoundation
import os

extension Music {
    /// Opens a song the user has chosen and checks that a video can be made with it. All of it is listened to once, in the way
    /// that saving will read it.
    public init(at url: URL) async throws(SongProblem) {
        self = try await Self.timed { attempt in
            guard !url.isOnlyOnline else { throw SongProblem.notOnThisMac }
            let stamp = try FileStamp(of: url)
            attempt.isAlive()
            let file = try await SongFile(url: url)
            attempt.isAlive()
            let loudness = try await MovieWriter.aside {
                var loudness = Loudness()
                try file.sound.readAll {
                    attempt.isAlive()
                    try attempt.checkIsWanted()
                    loudness.add($0)
                }
                return loudness
            }
            guard let level = loudness.level else { throw SongProblem.unreadable } // nothing to hear in it
            // What was heard has to be what the file still is.
            guard try stamp.isStillTrue(of: url) else { throw SongProblem.anotherSong }
            return Music(song: .own(url, stamp), loudness: level, peak: loudness.peak)
        }
    }

    /// What is to be played, from a file that is still the chosen one.
    func sound() async throws(SongProblem) -> SoundTrack {
        try await Self.timed { attempt in
            let url = try self.place()
            attempt.isAlive()
            return try await SongFile(url: url).sound
        }
    }
}

/// The sound of a song, from its first sample to its last on the clock of the result.
struct SongFile {
    static let shortest = CMTime(value: 5, timescale: 1)

    let sound: SoundTrack

    init(url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        // Should macOS not even get far enough to say so, the name does: music apps lend their songs as “m4p”.
        if (try? await asset.load(.hasProtectedContent)) ?? (url.pathExtension.lowercased() == "m4p") { throw SongProblem.protected }
        guard let track = try await SourceTracks.mainTrack(of: .audio, in: asset),
              let range = try await SourceTracks.presentedRange(of: track) else { throw SongProblem.unreadable }
        sound = SoundTrack(asset: asset, track: track, range: Assembly.onSoundClock(range, isInside: true))
        guard sound.range.duration >= Self.shortest else { throw SongProblem.tooShort }
    }
}

/// A stretch of the sound of a file.
struct SoundTrack: @unchecked Sendable {
    /// Tracks only hold their file weakly, so it has to be kept here.
    let asset: AVAsset
    let track: AVAssetTrack
    let range: CMTimeRange

    /// Hands over everything in it, as saving would get it: 48,000 times a second one sample for the left and one for the
    /// right. Until `body` says that it has heard enough. Blocks its thread.
    func read(_ body: ([Float]) throws -> Bool) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: MovieWriter.sampleRate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.timeRange = range
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? SaveProblem.failed }
        while let sample = output.copyNextSampleBuffer() {
            let samples = try sample.dataBuffer?.dataBytes().withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } ?? []
            guard try body(samples) else { return reader.cancelReading() }
        }
        if reader.status == .failed { throw reader.error ?? SaveProblem.failed }
    }

    /// macOS may stop early without calling it an error. This little is just how the ends of compressed songs are counted.
    static let slack = MovieWriter.sampleRate / 5

    /// All of it, or an error.
    func readAll(_ body: ([Float]) throws -> Void) throws {
        var count = 0
        try read { samples in
            guard samples.allSatisfy(\.isFinite) else { throw SongProblem.unreadable }
            count += samples.count / 2
            try body(samples)
            return true
        }
        guard count + Self.slack >= Int(range.duration.convertScale(CMTimeScale(MovieWriter.sampleRate), method: .default).value) else { throw SongProblem.unreadable }
    }

    // MARK: Whether anybody talks

    private struct Place: Hashable { let url: URL, stamp: FileStamp?, start: CMTime, duration: CMTime }
    /// Watching and saving have to agree, and looking once is enough.
    private static let known = OSAllocatedUnfairLock<[Place: Bool]>(initialState: [:])

    /// Quieter than this, in the loudest second of a clip, is only the hum of a room.
    static let quietest = -42.0
    /// But a single sample that is higher than this always counts, however short it is. So a clip that music plays over at its
    /// full level leaves enough room for it, see `MusicBed.level`.
    static let highest: Float = 0.5

    /// Whether there is something in it that music should make room for. One loud second is enough, or music would cover the
    /// one sentence of a long quiet clip. If macOS cannot say, there is.
    func isHeard(in url: URL, stamp: FileStamp?) async -> Bool {
        let place = Place(url: url, stamp: stamp, start: range.start, duration: range.duration)
        if let known = Self.known.withLock({ $0[place] }) { return known }
        let found = OSAllocatedUnfairLock(initialState: true)
        do {
            try await Attempt.run(patience: 5) { attempt in
                try await MovieWriter.aside {
                    // Half a second at a time, together with the half before, so that no word falls between two seconds.
                    var before = (energy: 0.0, count: 0), now = before, isLoud = false
                    func isLoudEnough() -> Bool { (before.energy + now.energy) / Double(before.count + now.count) > pow(10, Self.quietest / 10) }
                    try read { samples in
                        attempt.isAlive()
                        for sample in samples {
                            now.energy += Double(sample * sample)
                            now.count += 1
                            if abs(sample) > Self.highest { isLoud = true; return false }
                            guard now.count == MovieWriter.sampleRate else { continue }
                            if before.count > 0, isLoudEnough() { isLoud = true; return false }
                            (before, now) = (now, (0, 0))
                        }
                        return true
                    }
                    // The end of it, or all of a very short part.
                    if !isLoud, before.count + now.count > 0, isLoudEnough() { isLoud = true }
                    found.withLock { [isLoud] in $0 = isLoud }
                }
            }
        } catch is CancellationError {
            return true // nobody wants to know any more
        } catch {}
        let isHeard = found.withLock { $0 }
        Self.known.withLock { $0[place] = isHeard }
        return isHeard
    }
}

/// How loud a song seems to people, by the usual rule for radio and music (ITU-R BS.1770): deep sounds count less and high
/// ones more, and quiet stretches do not count.
struct Loudness {
    /// What all songs are brought to, in LUFS.
    static let wanted = -16.0

    /// One filter after the other, for each side. For 48,000 samples a second.
    private struct Filter {
        let b: (Double, Double, Double), a: (Double, Double)
        var one = 0.0, two = 0.0
        mutating func pass(_ value: Double) -> Double {
            let result = b.0 * value + one
            one = b.1 * value - a.0 * result + two
            two = b.2 * value - a.1 * result
            return result
        }
    }
    private static let shelf = Filter(b: (1.53512485958697, -2.69169618940638, 1.19839281085285), a: (-1.69065929318241, 0.73248077421585))
    private static let highPass = Filter(b: (1, -2, 1), a: (-1.99004745483398, 0.99007225036621))
    private var left = (shelf, highPass), right = (shelf, highPass)
    /// Of each tenth of a second.
    private var energies: [Double] = []
    private var energy = 0.0, count = 0
    /// The highest sample.
    private(set) var peak = 0.0

    /// Left and right in turn.
    mutating func add(_ samples: [Float]) {
        for sample in samples { peak = max(peak, Double(abs(sample))) }
        for index in stride(from: 0, to: samples.count - 1, by: 2) {
            let one = left.1.pass(left.0.pass(Double(samples[index]))), other = right.1.pass(right.0.pass(Double(samples[index + 1])))
            energy += one * one + other * other
            count += 1
            guard count == 4800 else { continue }
            energies.append(energy / 4800)
            (energy, count) = (0, 0)
        }
    }

    /// Nil if there is nothing to hear.
    var level: Double? {
        func level(_ energy: Double) -> Double { -0.691 + 10 * log10(energy) }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
        guard energies.count >= 4 else { return nil }
        // Always 0.4 seconds at a time.
        let blocks = (0...energies.count - 4).map { mean(Array(energies[$0..<$0 + 4])) }.filter { level($0) > -70 }
        guard !blocks.isEmpty else { return nil }
        let least = level(mean(blocks)) - 10
        return level(mean(blocks.filter { level($0) > least }))
    }
}
