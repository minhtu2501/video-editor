import CoreMedia
import Foundation

/// The song under the whole video: one that came with the app, one that the app offers online, or one of the user's own.
public struct Music: Codable, Equatable, Sendable {
    public enum Song: Codable, Equatable, Sendable {
        case builtIn(SongCatalog.Song.ID)
        /// With what the file was like when it was chosen.
        case own(URL, FileStamp)
        /// With all that is needed to get it once more.
        case online(OnlineSong)
    }

    public internal(set) var song: Song
    /// Songs are recorded at very different levels. This brings all of them to the same one.
    public internal(set) var gain: Double
    /// The highest the song ever gets with it. 1 is the most a file can hold, and more it never is.
    public internal(set) var height: Double

    /// How far a song is made louder or quieter at most. A recording that is almost silent would otherwise turn into hiss.
    static let gains = 0.15...2.0

    /// For a song that is this loud, in LUFS, and whose highest sample is `peak`.
    static func gain(for loudness: Double, peak: Double) -> Double {
        min(max(pow(10, (Loudness.wanted - loudness) / 20), gains.lowerBound), gains.upperBound, 1 / max(peak, 0.001))
    }

    public init(_ song: SongCatalog.Song) { self.init(song: .builtIn(song.id), loudness: song.loudness, peak: song.peak) }

    init(song: Song, loudness: Double, peak: Double) {
        let gain = Self.gain(for: loudness, peak: peak)
        self.init(song: song, gain: gain, height: gain * peak)
    }

    init(song: Song, gain: Double, height: Double) {
        self.song = song
        self.gain = gain
        self.height = height
    }

    public var isOwn: Bool { if case .own = song { true } else { false } }

    public var online: OnlineSong? { if case .online(let song) = song { song } else { nil } }

    /// Whether this is the same recording, wherever its file is by now, and whatever it is called.
    public func isSame(as other: Music) -> Bool {
        switch (song, other.song) {
        case (.own(_, let one), .own(_, let another)): one == another
        case (.online(let one), .online(let another)): one.sha256 == another.sha256
        default: song == other.song
        }
    }

    /// Where the song is, once it is certain that it is still the chosen one. Comes before anything is read.
    public func file() async throws(SongProblem) -> URL { try await Self.timed { _ in try self.place() } }

    /// The disk may not answer, so this is only for work that is timed.
    func place() throws -> URL {
        switch song {
        case .builtIn(let id):
            guard let url = SongCatalog.current.file(of: id) else { throw SongProblem.missing }
            return url
        case .own(let url, let stamp):
            guard !url.isOnlyOnline else { throw SongProblem.notOnThisMac }
            guard try stamp.isStillTrue(of: url) else { throw SongProblem.anotherSong }
            return url
        case .online(let song):
            guard let url = try OnlineMusic.current.file(of: song) else { throw SongProblem.notHereAnyMore }
            return url
        }
    }

    /// How long a song may go without any sign of life, in seconds. The tests do not wait that long.
    @TaskLocal static var patience = 15.0

    /// Whatever is wrong with a file or its disk, nobody waits for it for good, and the screen never does.
    static func timed<Result: Sendable>(_ work: @escaping @Sendable (Attempt) async throws -> Result) async throws(SongProblem) -> Result {
        do {
            return try await Attempt.result(patience: patience, work)
        } catch {
            throw error as? SongProblem ?? (error as? ClipProblem).map { SongProblem($0) } ?? .unreadable
        }
    }
}

/// Why a song cannot be used. The app turns each case into an everyday sentence.
public enum SongProblem: Error, Equatable, Sendable {
    /// Bought or borrowed in a way that only lets one app play it.
    case protected
    /// Damaged, not a song at all, or of a kind macOS cannot play.
    case unreadable
    /// A sound of a few seconds, which would only be repeated over and over.
    case tooShort
    /// Moved, renamed or deleted since it was chosen.
    case missing
    /// The file is there, but macOS does not let the app open it.
    case noAccess
    /// Stored online only; its contents are not on this Mac.
    case notOnThisMac
    /// Another song has the name by now. It is not used unless the user chooses it.
    case anotherSong
    /// Not the song: one of the clips could not be listened to, so nobody knows how loud the music may be. Without music the
    /// clip may still be fine.
    case clipNotHeard
    /// It came from the internet, and its file is gone from this Mac.
    case notHereAnyMore
    /// This Mac has no connection to the internet.
    case offline
    /// Hardly anything arrives, or nothing at all.
    case tooSlow
    /// There is a connection, but the songs cannot be had.
    case notReachable
    /// What arrived is not the song it should be.
    case damagedOnTheWay
    /// The song arrived, but there is no room for it, or its folder cannot be used.
    case notKept

    init(_ problem: ClipProblem) {
        self = switch problem {
        case .missing: .missing
        case .noAccess: .noAccess
        case .notOnThisMac: .notOnThisMac
        default: .unreadable
        }
    }
}

/// The songs that come with the app. `scripts/check-music.py` makes sure that each of them may be used, before it gets in.
public struct SongCatalog: Sendable {
    public struct Song: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        /// By language.
        private let title: [String: String]
        private let mood: [String: String]
        /// In LUFS, as `scripts/prepare-music.sh` has measured it.
        let loudness: Double
        /// Its highest sample, measured together with that.
        let peak: Double

        public func title(in language: String) -> String { title[language] ?? title["en"] ?? id }
        public func mood(in language: String) -> String { mood[language] ?? mood["en"] ?? "" }
    }
    private struct Contents: Codable { let songs: [Song] }

    public let songs: [Song]
    private let folder: URL?

    init(folder: URL?) {
        self.folder = folder
        let data = folder.flatMap { try? Data(contentsOf: $0.appending(path: "catalog.json")) }
        songs = data.flatMap { try? JSONDecoder().decode(Contents.self, from: $0).songs } ?? []
    }

    func file(of id: Song.ID) -> URL? {
        guard songs.contains(where: { $0.id == id }), let url = folder?.appending(path: "\(id).m4a") else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The one inside the app. The tests put their own in its place.
    @TaskLocal public static var current = SongCatalog(folder: Bundle.main.resourceURL?.appending(path: "Music"))
}
