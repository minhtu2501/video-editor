@preconcurrency import AVFoundation
import os

extension Music {
    /// Opens a song the user has chosen and checks that a video can be made with it. All of it is listened to once, in the way
    /// that saving will read it. One that came from the internet has to be as long as was said, before all of it is read.
    public init(at url: URL, as online: OnlineSong? = nil) async throws(SongProblem) {
        self = try await Self.timed { attempt in
            guard !url.isOnlyOnline else { throw SongProblem.notOnThisMac }
            let stamp = try FileStamp(of: url)
            attempt.isAlive()
            let file = try await SongFile(url: url, isClosed: online != nil)
            if let online, !online.lasts(file.sound.range.duration) { throw SongProblem.damagedOnTheWay }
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
            return Music(song: online.map { .online($0) } ?? .own(url, stamp), loudness: level, peak: loudness.peak)
        }
    }

    /// To be played by itself. It is exactly what was listened to when the song was opened, and what a video gets: one track, from
    /// its first sound to its last. A file may hold more than that, such as a long silence before it or another track.
    public func recording() async throws(SongProblem) -> AVAsset {
        try await Self.timed { attempt in
            let sound = try await openedSound(attempt), result = AVMutableComposition()
            guard let track = result.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw SongProblem.unreadable }
            try track.insertTimeRange(sound.range, of: sound.track, at: .zero)
            return result
        }
    }

    /// What is to be played, from a file that is still the chosen one.
    func sound() async throws(SongProblem) -> SoundTrack { try await Self.timed(openedSound) }

    @Sendable private func openedSound(_ attempt: Attempt) async throws -> SoundTrack {
        let url = try place()
        attempt.isAlive()
        return try await SongFile(url: url, isClosed: online != nil).sound
    }
}

/// The sound of a song, from its first sample to its last on the clock of the result.
struct SongFile {
    static let shortest = CMTime(value: 5, timescale: 1)

    let sound: SoundTrack

    /// A sound file can say that its sound is in another one. One that is `isClosed` may not: only this very file was checked. macOS
    /// 27.3 plays a file next to it all the same, whatever these restrictions say, so `init` looks for itself.
    static func asset(_ url: URL, isClosed: Bool) -> AVURLAsset {
        var options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        if isClosed { options[AVURLAssetReferenceRestrictionsKey] = AVAssetReferenceRestrictions.forbidAll.rawValue }
        return AVURLAsset(url: url, options: options)
    }

    init(url: URL, isClosed: Bool = false) async throws {
        let asset = Self.asset(url, isClosed: isClosed)
        if isClosed {
            for track in try await asset.load(.tracks) {
                guard try await track.load(.isSelfContained) else { throw SongProblem.unreadable }
            }
        }
        // Should macOS not even get far enough to say so, the name does: music apps lend their songs as “m4p”.
        if (try? await asset.load(.hasProtectedContent)) ?? (url.pathExtension.lowercased() == "m4p") { throw SongProblem.protected }
        guard let track = try await SourceTracks.mainTrack(of: .audio, in: asset),
              let range = try await SourceTracks.presentedRange(of: track) else { throw SongProblem.unreadable }
        _ = try await track.load(.formatDescriptions) // for `SoundTrack.edge`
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
    /// right, and where on that clock they belong, counted from the start of `range`. Blocks its thread.
    private func read(_ body: ([Float], Int) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: MovieWriter.sampleRate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.timeRange = range
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? SaveProblem.failed }
        while let sample = output.copyNextSampleBuffer() {
            let samples = try sample.dataBuffer?.dataBytes().withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } ?? []
            guard !samples.isEmpty else { continue }
            try body(samples, Self.place(of: sample.presentationTimeStamp - range.start))
        }
        guard reader.status == .completed else { throw reader.error ?? SaveProblem.failed }
    }

    private static func place(of time: CMTime) -> Int { Int(time.convertScale(CMTimeScale(MovieWriter.sampleRate), method: .default).value) }

    /// How many samples may be missing at either end, because the ends are counted in different ways. Compressed sound comes in
    /// packets, and what the first or last one holds is not always all meant to be heard. Changing the number of samples a second
    /// costs a few more.
    var edge: Int {
        let format: AudioStreamBasicDescription? = if case .loaded(let formats) = track.status(of: .formatDescriptions) { formats.first?.audioStreamBasicDescription } else { nil }
        if format?.mFormatID == kAudioFormatLinearPCM { return 64 }
        // Where packets differ, the file does not say how long they are. These are the longest that are usual.
        let packet = format.map(\.mFramesPerPacket).flatMap { $0 > 0 ? min($0, 4096) : nil } ?? 4096
        return 64 + Int((Double(packet) * Double(MovieWriter.sampleRate) / max(format?.mSampleRate ?? 0, 8000)).rounded(.up))
    }

    /// All of it in one piece, or an error. macOS may stop early, or leave something out, without calling it one.
    func readAll(_ body: ([Float]) throws -> Void) throws {
        var coverage = Coverage(count: Self.place(of: range.duration), edge: edge)
        // Files can say that nothing is played for a while.
        if case .loaded(let segments) = track.status(of: .segments) {
            coverage.pauses = segments.filter(\.isEmpty).map(\.timeMapping.target).map { Self.place(of: $0.start - range.start)..<Self.place(of: $0.end - range.start) }
        }
        try read { samples, place in
            guard samples.allSatisfy(\.isFinite), coverage.add(place..<place + samples.count / 2) else { throw SongProblem.unreadable }
            try body(samples)
        }
        guard coverage.isComplete else { throw SongProblem.unreadable }
    }

    /// Whether what has been read so far is everything there should be, in samples.
    struct Coverage {
        let count: Int
        /// See `SoundTrack.edge`.
        let edge: Int
        /// Where the file itself says that there is nothing. That is no hole.
        var pauses: [Range<Int>] = []
        private var next = 0

        init(count: Int, edge: Int) { (self.count, self.edge) = (count, edge) }

        private func isPause(_ hole: Range<Int>) -> Bool { pauses.contains { $0.lowerBound - edge <= hole.lowerBound && hole.upperBound <= $0.upperBound + edge } }

        /// False if this does not follow what came before. A sample more or less is rounding.
        mutating func add(_ part: Range<Int>) -> Bool {
            let place = part.lowerBound
            guard abs(place - next) <= 1 || next == 0 && abs(place) <= edge || place > next && isPause(next..<place) else { return false }
            next = part.upperBound
            return true
        }
        var isComplete: Bool { next + edge >= count || isPause(next..<count) }
    }

    // MARK: Whether anybody talks

    private struct Place: Hashable { let url: URL, stamp: FileStamp?, start: CMTime, duration: CMTime }
    /// Watching and saving have to agree, and looking once is enough.
    private static let known = OSAllocatedUnfairLock<[Place: Heard]>(initialState: [:])

    struct Heard {
        /// Whether there is something in it that music should make room for.
        var isTalking: Bool
        /// Its highest sample. More than 1 is possible: compressed sound often comes out a little higher than it went in, and
        /// some files store numbers without a limit.
        var peak: Double
    }

    /// Quieter than this, in the loudest second of a clip, is only the hum of a room.
    static let quietest = -42.0
    /// But a single sample that is higher than this always counts, however short it is. So a clip that music plays over at its
    /// full level leaves enough room for it, see `MusicBed.level`.
    static let highest: Float = 0.5

    /// The tests let macOS fail, or take too long, at some place of a clip.
    @TaskLocal static var whileHearing: @Sendable (Int) throws -> Void = { _ in }

    /// All of it is listened to. One loud second is enough to make room for, or music would cover the one sentence of a long
    /// quiet clip. `goingOn` is called all the while.
    ///
    /// What was only heard in part says nothing about how high the rest gets. So then there is no answer, and nothing is
    /// remembered: the next time may go well.
    func heard(in url: URL, stamp: FileStamp?, goingOn: @escaping @Sendable () -> Void = {}) async throws -> Heard {
        let place = Place(url: url, stamp: stamp, start: range.start, duration: range.duration)
        if let known = Self.known.withLock({ $0[place] }) { return known }
        let heard: Heard
        do {
            heard = try await Attempt.result(patience: Music.patience) { [whileHearing = Self.whileHearing] attempt in
                try await MovieWriter.aside {
                    // Half a second at a time, together with the half before, so that no word falls between two seconds.
                    var before = (energy: 0.0, count: 0), now = before, isLoud = false, highest: Float = 0
                    func isLoudEnough() -> Bool { (before.energy + now.energy) / Double(before.count + now.count) > pow(10, Self.quietest / 10) }
                    try read { samples, place in
                        attempt.isAlive()
                        goingOn()
                        try whileHearing(place)
                        try attempt.checkIsWanted()
                        highest = samples.reduce(highest) { $1.isFinite ? max($0, abs($1)) : $0 }
                        if highest > Self.highest { isLoud = true }
                        guard !isLoud else { return }
                        for sample in samples {
                            now.energy += Double(sample * sample)
                            now.count += 1
                            guard now.count == MovieWriter.sampleRate else { continue }
                            if before.count > 0, isLoudEnough() { isLoud = true }
                            (before, now) = (now, (0, 0))
                        }
                    }
                    // The end of it, or all of a very short part.
                    if !isLoud, before.count + now.count > 0, isLoudEnough() { isLoud = true }
                    return Heard(isTalking: isLoud, peak: Double(highest))
                }
            }
        } catch is CancellationError {
            throw CancellationError() // nobody wants to know any more
        } catch {
            throw SongProblem.clipNotHeard
        }
        Self.known.withLock { $0[place] = heard }
        return heard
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
