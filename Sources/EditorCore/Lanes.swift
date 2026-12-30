@preconcurrency import AVFoundation

/// The tracks of an assembly. Without music, one for pictures and one for sound are enough as long as each part ends
/// where the next one begins. While one turns into the other, both are needed at once, so there the parts change to a second
/// pair and back.
final class Lanes {
    private let composition = AVMutableComposition()
    private var video: [AVMutableCompositionTrack?] = [nil, nil]
    /// One for each number of samples a second. Where that changes within a track, macOS tears off the first moment of what
    /// follows, plays it a second or two too early, and puts the rest a little beside its place.
    private var audio: [[Int: AVMutableCompositionTrack]] = [[:], [:]]
    private var lane = 0
    private var blank: (asset: AVURLAsset, track: AVAssetTrack)?, silence: [Int: (asset: AVURLAsset, track: AVAssetTrack)] = [:]
    /// When the sound of a lane becomes louder or quieter, in the order it happens.
    private var ramps: [[(range: CMTimeRange, isRising: Bool)]] = [[], []]
    /// The volume of what cannot be heard, about -80 dB. After a fade to exactly 0 macOS no longer counts right in a gap of more
    /// than two seconds, and sound with 44,100 samples a second came back up to 14 ms beside its place, and further every time.
    private static let nothing: Float = 0.0001
    /// What clips and music are both turned down to, so that they fit into the file together.
    var level = 1.0
    /// Whether there is any sound of clips.
    var hasSound: Bool { audio.contains { !$0.isEmpty } }
    /// How loud the music is, on tracks of its own.
    private var music: [AVMutableAudioMixInputParameters] = []

    init() throws { video[0] = try newTrack(.video) }

    /// What comes next goes to the other pair.
    func change() { lane = 1 - lane }

    private func newTrack(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
        guard let new = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ClipProblem.unreadable }
        return new
    }

    func show(_ range: CMTimeRange, of source: AVAssetTrack, at time: CMTime) throws -> AVCompositionTrack {
        let track = try video[lane] ?? newTrack(.video)
        video[lane] = track
        try track.insertTimeRange(range, of: source, at: time)
        return track
    }

    func play(_ range: CMTimeRange, of source: AVAssetTrack, at time: CMTime) async throws {
        let sampleRate = try await Silence.sampleRate(of: source), track = try audio[lane][sampleRate] ?? newTrack(.audio)
        audio[lane][sampleRate] = track
        try await play(range, of: source, at: time, on: track)
    }

    /// With silence before it, if there is nothing yet for a while.
    private func play(_ range: CMTimeRange, of source: AVAssetTrack, at time: CMTime, on track: AVMutableCompositionTrack) async throws {
        var end = track.segments.last?.timeMapping.target.end ?? .zero
        let isLong = time - end >= Silence.leastGap, sampleRate = try await Silence.sampleRate(of: source)
        while isLong, end < time {
            let silence = if let known = silence[sampleRate] { known } else { try await Silence.track(sampleRate) }
            self.silence[sampleRate] = silence
            let count = Silence.piece(of: time - end)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: count), of: silence.track, at: end)
            end = end + count
        }
        try track.insertTimeRange(range, of: source, at: time)
    }

    /// Takes up the time for something that is not a video.
    func fill(_ range: CMTimeRange) async throws {
        let blank = if let blank { blank } else { try await BlankMovie.track() }
        self.blank = blank
        _ = try show(CMTimeRange(start: .zero, duration: range.duration), of: blank.track, at: range.start)
    }

    /// The sound that begins in `range` becomes louder in it, and the one from before quieter.
    func soften(_ range: CMTimeRange) {
        guard range.duration > .zero else { return }
        ramps[1 - lane].append((range, false))
        ramps[lane].append((range, true))
    }

    /// Puts a song under everything. Its rounds change between two tracks, because each begins before the last one is over.
    func play(_ bed: MusicBed, of song: SoundTrack) async throws {
        func time(_ place: Int) -> CMTime { CMTime(value: CMTimeValue(place), timescale: CMTimeScale(MovieWriter.sampleRate)) }
        for lane in 0..<min(bed.rounds.count, 2) {
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw SongProblem.unreadable }
            let volume = AVMutableAudioMixInputParameters(track: track)
            volume.setVolume(0, at: .zero) // see `audioMix`
            for index in stride(from: lane, to: bed.rounds.count, by: 2) {
                let round = bed.rounds[index], curve = bed.curve(of: index)
                try await play(CMTimeRange(start: song.range.start, duration: time(round.count)), of: song.track, at: time(round.start), on: track)
                for (one, other) in zip(curve, curve.dropFirst()) {
                    volume.setVolumeRamp(fromStartVolume: Float(one.volume * level), toEndVolume: Float(other.volume * level),
                                         timeRange: CMTimeRange(start: time(one.place), end: time(other.place)))
                }
            }
            music.append(volume)
        }
    }

    func finished() throws -> AVComposition {
        for track in video { try track?.labelAsOrdinaryColors() }
        return composition
    }

    func audioMix(opening: CMTimeRange, closing: CMTimeRange) -> AVAudioMix? {
        let mix = AVMutableAudioMix()
        mix.inputParameters = audio.enumerated().flatMap { index, tracks in tracks.values.compactMap { track in
            var ramps = ramps[index]
            if opening.duration > .zero, index == 0 { ramps.insert((opening, true), at: 0) }
            if closing.duration > .zero { ramps.append((closing, false)) }
            guard !ramps.isEmpty || level < 1 else { return nil }
            let volume = AVMutableAudioMixInputParameters(track: track)
            // A ramp only takes hold after the first sample. Without this, that one would be heard as loud as ever: a click.
            let full = Float(level), beginsSoftly = index > 0 || opening.duration > .zero
            volume.setVolume(beginsSoftly ? Self.nothing : full, at: .zero)
            for ramp in ramps {
                volume.setVolumeRamp(fromStartVolume: ramp.isRising ? Self.nothing : full, toEndVolume: ramp.isRising ? full : Self.nothing, timeRange: ramp.range)
            }
            return volume
        } } + music
        return mix.inputParameters.isEmpty ? nil : mix
    }
}
