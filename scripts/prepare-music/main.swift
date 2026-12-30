// Used by scripts/prepare-music.sh and scripts/pack-online-music.sh, built together with the engine.
@preconcurrency import AVFoundation
import CryptoKit

if CommandLine.arguments[1] == "--check" { await checkOnlineMusic(in: URL(filePath: CommandLine.arguments[2])) }

let song = URL(filePath: CommandLine.arguments[1]), result = URL(filePath: CommandLine.arguments[2]), id = CommandLine.arguments[3]
let isOnline = CommandLine.arguments.count > 4

/// Whether the app would take the list and every song in this folder, and whether they are as their records say. Never returns.
func checkOnlineMusic(in folder: URL) async -> Never {
    struct Records: Decodable { struct Song: Decodable { let loudness, peak: Double }; let songs: [Song] }
    do {
        let list = try Data(contentsOf: folder.appending(path: OnlineMusic.listName))
        for (song, record) in zip(try OnlineMusic.songs(in: list), try JSONDecoder().decode(Records.self, from: list).songs) {
            let file = folder.appending(path: "\(song.id).m4a"), sound = try await SongFile(url: file, isClosed: true).sound, music = try await Music(at: file, as: song)
            let heard = try listen(to: sound), length = sound.range.duration.seconds
            guard abs(heard.level - record.loudness) < 0.2, abs(heard.peak - record.peak) < 0.02, song.lasts(sound.range.duration), music.gain > 0 else {
                throw Different(description: "\(song.id) is \(length) seconds long, with \(heard.level) LUFS and a peak of \(heard.peak)")
            }
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("The app could not use this: \(error)\n".utf8))
        exit(1)
    }
}

/// The same sound as everything the app saves: AAC, 48,000 samples a second, stereo, 128 kbit/s. Its last half second goes out
/// softly.
func write(_ sound: SoundTrack) throws {
    let file = try AVAudioFile(forWriting: result, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: MovieWriter.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: MovieWriter.soundBitRate,
    ], commonFormat: .pcmFormatFloat32, interleaved: true)
    var left = Int(sound.range.duration.value) // in samples, as on the clock of the result
    try sound.readAll { samples in
        guard !samples.isEmpty else { return }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count / 2))!
        buffer.frameLength = buffer.frameCapacity
        for index in samples.indices {
            buffer.floatChannelData![0][index] = samples[index] * min(1, Float(max(left - index / 2, 0)) / Float(MovieWriter.sampleRate / 2))
        }
        left -= samples.count / 2
        try file.write(from: buffer)
    }
}

/// All of a file, from the first sample to the last, or an error.
func listen(to sound: SoundTrack) throws -> (level: Double, peak: Double, heard: Range<Int>) {
    var loudness = Loudness(), count = 0, first: Int?
    /// How strong every tenth of a second is.
    var tenths: [Double] = [], energy = 0.0
    try sound.readAll { samples in
        loudness.add(samples)
        for index in stride(from: 0, to: samples.count - 1, by: 2) {
            let (one, other) = (samples[index], samples[index + 1])
            if first == nil, max(abs(one), abs(other)) > 0.001 { first = count }
            energy += Double(one * one + other * other) / 2
            count += 1
            if count % 4800 == 0 { tenths.append(10 * log10(max(energy / 4800, 1e-12))); energy = 0 }
        }
    }
    guard let level = loudness.level, let first, let last = tenths.lastIndex(where: { $0 > level - 20 }) else { throw SongProblem.unreadable }
    return (level, loudness.peak, max(first - 480, 0)..<(last == tenths.count - 1 ? count : (last + 1) * 4800))
}

struct Different: Error, CustomStringConvertible { let description: String }

func sum(_ url: URL) throws -> String { SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined() }

do {
    let original = try sum(song)
    let whole = try await SongFile(url: song).sound, before = try listen(to: whole)
    // Without the silence before it, and without the end once it is 20 dB quieter than the song: when the song begins again, that
    // would be heard as a hole.
    func time(_ place: Int) -> CMTime { CMTime(value: CMTimeValue(place), timescale: CMTimeScale(MovieWriter.sampleRate)) }
    let part = SoundTrack(asset: whole.asset, track: whole.track, range: CMTimeRange(start: whole.range.start + time(before.heard.lowerBound), duration: time(before.heard.count)))
    try write(part)
    let made = try await SongFile(url: result).sound, after = try listen(to: made)
    guard abs(part.range.duration.seconds - made.range.duration.seconds) < 0.2, abs(before.level - after.level) < 0.5 else {
        throw Different(description: "it came out as \(made.range.duration.seconds) seconds, \(after) instead of \(before)")
    }
    guard try sum(song) == original else { throw Different(description: "it was changed meanwhile") }
    let mood = isOnline ? "\"\"" : "{ \"en\": \"\", \"vi\": \"\" }"
    let more = isOnline ? ",\n  \"size\": \(try Data(contentsOf: result).count),\n  \"seconds\": \((made.range.duration.seconds * 10).rounded() / 10)" : ""
    print("""
        {
          "id": "\(id)",
          "title": { "en": "", "vi": "" },
          "mood": \(mood),
          "author": "",
          "work": "",
          "licence": "CC0 1.0 Universal",
          "licenceURL": "https://creativecommons.org/publicdomain/zero/1.0/",
          "source": "",
          "archive": "",
          "download": "",
          "downloadSHA256": "\(original)",
          "verified": "",
          "loudness": \((after.level * 10).rounded() / 10),
          "peak": \((after.peak * 100).rounded(.up) / 100),
          "sha256": "\(try sum(result))"\(more)
        }
        """)
    FileHandle.standardError.write(Data(String(format: "%.1f seconds, from %.2f to %.2f of %.2f\n", made.range.duration.seconds, Double(before.heard.lowerBound) / 48_000, Double(before.heard.upperBound) / 48_000, whole.range.duration.seconds).utf8))
} catch {
    FileHandle.standardError.write(Data("This song cannot be used: \(error)\n".utf8))
    exit(1)
}
