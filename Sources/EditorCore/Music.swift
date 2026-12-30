import CoreMedia
import Foundation

/// The song under the whole video: one that came with the app, or one of the user's own.
public struct Music: Codable, Equatable, Sendable {
    public enum Song: Codable, Equatable, Sendable {
        case builtIn(SongCatalog.Song.ID)
        /// With what the file was like when it was chosen.
        case own(URL, FileStamp)
    }

    public internal(set) var song: Song
    /// Songs are recorded at very different levels. This brings all of them to the same one.
    public internal(set) var gain: Double

    /// How far a song is made louder or quieter at most. A recording that is almost silent would otherwise turn into hiss.
    static let gains = 0.15...2.0

    /// For a song that is this loud, in LUFS.
    static func gain(for loudness: Double) -> Double {
        min(max(pow(10, (Loudness.wanted - loudness) / 20), gains.lowerBound), gains.upperBound)
    }

    public init(_ song: SongCatalog.Song) { self.init(song: .builtIn(song.id), gain: Self.gain(for: song.loudness)) }

    init(song: Song, gain: Double) {
        self.song = song
        self.gain = gain
    }

    public var isOwn: Bool { if case .own = song { true } else { false } }

    /// Whether this is the same recording, wherever its file is by now.
    public func isSame(as other: Music) -> Bool {
        switch (song, other.song) {
        case (.own(_, let one), .own(_, let another)): one == another
        default: song == other.song
        }
    }

    /// Where the song is, once it is certain that it is still the chosen one. Comes before anything is read.
    public func file() throws(SongProblem) -> URL {
        switch song {
        case .builtIn(let id):
            guard let url = SongCatalog.current.file(of: id) else { throw .missing }
            return url
        case .own(let url, let stamp):
            guard !url.isOnlyOnline else { throw .notOnThisMac }
            let isSame: Bool
            do { isSame = try stamp.isStillTrue(of: url) } catch { throw SongProblem(error) }
            guard isSame else { throw .anotherSong }
            return url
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
