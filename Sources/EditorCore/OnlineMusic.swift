import CryptoKit
import Foundation

/// A song that the app offers online. All of it comes from the list, or from the user's unfinished work, so nothing about it is
/// believed before it was looked at.
public struct OnlineSong: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    /// By language.
    private let title: [String: String]
    /// One of a few words that the app says in its own way. There may be more of them one day.
    public let mood: String
    /// Of the file, in bytes.
    let size: Int
    public let seconds: Double
    let sha256: String

    /// 15 MB are a quarter of an hour. `scripts/check-music.py` lets nothing larger or longer in.
    static let largest = 15_000_000

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode([String: String].self, forKey: .title)
        mood = try values.decode(String.self, forKey: .mood)
        size = try values.decode(Int.self, forKey: .size)
        seconds = try values.decode(Double.self, forKey: .seconds)
        sha256 = try values.decode(String.self, forKey: .sha256)
        // The first becomes part of an address, and the last the name of a file.
        guard id.count <= 100, id.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil, sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil,
              (1...Self.largest).contains(size), (5...900).contains(seconds), title["en"]?.isEmpty == false, title["vi"]?.isEmpty == false else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "This cannot be a song."))
        }
    }

    public func title(in language: String) -> String { title[language] ?? title["en"] ?? id }
}

/// The songs of this project on GitHub, and those of them that are on this Mac already.
///
/// Nothing here asks the network unless `songs()` or `get()` is called, and the app only does that when the user opens the list
/// or wants one of its songs.
public struct OnlineMusic: Sendable {
    /// A release that is only for music. Its songs never change: another recording gets another id.
    private static let release = "https://github.com/minhtu2501/video-editor/releases/download/music-v1/"
    static let listName = "music-catalog.json"

    private let server: ReleaseServer
    /// Each song is in a file that is named after its checksum.
    private let folder: URL
    /// How much room all of them may take, in bytes.
    private let room: Int
    /// How long nothing, or next to nothing, may arrive, in seconds.
    private let patience: Double
    /// How long a whole download may take, in seconds.
    private let longest: Double

    init(server: ReleaseServer = .github, folder: URL, room: Int = 150_000_000, patience: Double = 20, longest: Double = 600) {
        self.server = server
        self.folder = folder
        self.room = room
        self.patience = patience
        self.longest = longest
    }

    /// The one of this app. The tests put their own in its place.
    @TaskLocal public static var current = OnlineMusic(folder: .applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "com.minhtu2501.video-editor").appending(path: "Online Music"))

    // MARK: Asking the network

    /// What there is at the moment. Empty as long as nothing has been put online.
    public func songs() async throws(SongProblem) -> [OnlineSong] {
        let list: Data
        do {
            list = try await download(Self.listName, limit: 500_000) { _ in }
        } catch {
            if error is ReleaseServer.NotThere { return [] }
            throw Self.problem(error)
        }
        do { return try Self.songs(in: list) } catch { throw .notReachable }
    }

    static func songs(in list: Data) throws -> [OnlineSong] {
        struct Contents: Decodable { let songs: [OnlineSong] }
        let songs = try JSONDecoder().decode(Contents.self, from: list).songs
        guard Set(songs.map(\.id)).count == songs.count else { throw SongProblem.notReachable }
        return songs
    }

    /// The song, ready for a video. Only asks the network if it is not on this Mac yet. To make room for it, others may go that
    /// were not used for the longest time, but none that are `needed` at that moment. `tell` hears how much of it has arrived,
    /// from 0 to 1.
    public func get(_ song: OnlineSong, needed: @escaping @Sendable () async -> [Music?], tell: @escaping @Sendable (Double) -> Void = { _ in }) async throws(SongProblem) -> Music {
        if let file = try await Music.timed({ _ in try file(of: song) }) { return try await opened(file, as: song) }
        let data: Data
        do {
            data = try await download("\(song.id).m4a", limit: song.size) { tell(Double($0) / Double(song.size)) }
        } catch {
            throw Self.problem(error)
        }
        guard data.count == song.size, Self.sum(of: data) == song.sha256 else { throw .damagedOnTheWay }
        // Nobody sees it under its name before it was listened to. Named like a song, because macOS goes by that.
        let new = folder.appending(path: ".\(UUID()).m4a")
        defer { DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: new) } }
        try await Music.timed { _ in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: new, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: new.path)
            } catch { throw SongProblem.notKept }
        }
        let music = try await opened(new, as: song)
        try await Music.timed { attempt in
            makeRoom(for: song.size, needed: Set(await needed().compactMap { $0?.online?.sha256 }))
            try attempt.checkIsWanted()
            guard rename(new.path, place(of: song).path) == 0 else { throw SongProblem.notKept }
        }
        return music
    }

    /// Listens to all of it, the same way as to a song of the user's own.
    private func opened(_ file: URL, as song: OnlineSong) async throws(SongProblem) -> Music {
        let own = try await Music(at: file)
        return Music(song: .online(song), gain: own.gain, height: own.height)
    }

    /// Stops as soon as the task is cancelled, if nothing arrives any more, and if it takes far too long.
    private func download(_ name: String, limit: Int, tell: @escaping @Sendable (Int) -> Void) async throws -> Data {
        let end = ContinuousClock.now + .seconds(longest)
        return try await Attempt.result(patience: patience) { attempt in
            try await server.file(URL(string: Self.release + name)!, limit: limit) { count in
                guard .now < end else { throw URLError(.timedOut) }
                attempt.isAlive()
                attempt.tell { tell(count) }
            }
        }
    }

    private static func problem(_ error: any Error) -> SongProblem {
        if error is Attempt.Stuck { return .tooSlow }
        return switch (error as? URLError)?.code {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: .offline
        case .timedOut: .tooSlow
        default: .notReachable
        }
    }

    // MARK: What is on this Mac

    private func place(of song: OnlineSong) -> URL { folder.appending(path: "\(song.sha256).m4a") }

    private static func sum(of data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Nil if it is not here, or no longer what it was. The disk may not answer, so this is only for work that is timed.
    func file(of song: OnlineSong) throws -> URL? {
        let file = place(of: song)
        guard let data = try? Data(contentsOf: file), Self.sum(of: data) == song.sha256 else { return nil }
        // Remembers that it was used.
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path)
        return file
    }

    /// Deletes what was not used for the longest time, until there is room for this many bytes more.
    private func makeRoom(for size: Int, needed: Set<String>) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).compactMap { file in
            (try? file.resourceValues(forKeys: keys)).map { (file: file, size: $0.fileSize ?? 0, used: $0.contentModificationDate ?? .distantPast) }
        }
        // The app may have been closed in the middle of a download.
        for left in files where left.file.lastPathComponent.hasPrefix(".") && left.used < .now - 3600 { try? FileManager.default.removeItem(at: left.file) }
        let songs = files.filter { $0.file.lastPathComponent.wholeMatch(of: /[0-9a-f]{64}\.m4a/) != nil }.sorted { $0.used < $1.used }
        var total = songs.reduce(size) { $0 + $1.size }
        for song in songs where total > room && !needed.contains(song.file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: song.file)
            total -= song.size
        }
    }
}
