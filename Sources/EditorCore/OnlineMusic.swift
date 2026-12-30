import CoreMedia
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
    /// Of a title. More than a row can show, and still something that can be read aloud.
    static let mostLetters = 100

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
              (1...Self.largest).contains(size), (5...900).contains(seconds), Self.isTitle(title["en"]), Self.isTitle(title["vi"]) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "This cannot be a song."))
        }
    }

    private static func isTitle(_ text: String?) -> Bool {
        guard let text else { return false }
        return (1...mostLetters).contains(text.count) && text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.union(.newlines).contains($0) }
    }

    /// Whether a file is as long as the list says, which is given to a tenth of a second. `scripts/pack-online-music.sh` asks the same.
    func lasts(_ time: CMTime) -> Bool { abs(time.seconds - seconds) < 0.2 }

    /// Whatever the list calls it by now.
    public func isSameRecording(as other: OnlineSong?) -> Bool { sha256 == other?.sha256 }

    public func title(in language: String) -> String { title[language] ?? title["en"] ?? id }
}

/// The songs of this project on GitHub, and those of them that are on this Mac already.
///
/// All open copies of the app share one folder of songs, and any of them may delete from it to make room. So each uses copies of
/// its own, see `SongCopies`.
///
/// Nothing here asks the network unless `songs()` or `get()` is called, and the app only does that when the user opens the list
/// or wants one of its songs.
public struct OnlineMusic: Sendable {
    /// In a repository that is only for music. There is no way in which a release there could be taken for one of the app. Its
    /// songs never change: another recording gets another id.
    private static let release = "https://github.com/minhtu2501/video-editor-music/releases/download/music-v1/"
    static let listName = "music-catalog.json"
    /// For the list, in bytes and in songs.
    static let longestList = 500_000, mostSongs = 200

    private let server: ReleaseServer
    /// Shared by all copies of the app. Each song is in a file that is named after its checksum.
    private let folder: URL
    let copies = SongCopies()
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
            list = try await download(Self.listName, limit: Self.longestList) { _ in }
        } catch {
            if error is ReleaseServer.NotThere { return [] }
            throw Self.problem(error)
        }
        do { return try Self.songs(in: list) } catch { throw .notReachable }
    }

    static func songs(in list: Data) throws -> [OnlineSong] {
        struct Contents: Decodable { let songs: [OnlineSong] }
        guard list.count <= longestList else { throw SongProblem.notReachable }
        let songs = try JSONDecoder().decode(Contents.self, from: list).songs
        guard songs.count <= mostSongs, Set(songs.map(\.id)).count == songs.count else { throw SongProblem.notReachable }
        return songs
    }

    /// The song, ready for a video. Only asks the network if it is not on this Mac yet. To make room for it, others may go that
    /// were not used for the longest time, but none that are `needed` at that moment. If that cannot be found out, none go. `tell`
    /// hears how much of it has arrived, from 0 to 1.
    ///
    /// The song is safe from other open copies of the app from here until the plan that it gets into is written, see `settle`.
    public func get(_ song: OnlineSong, needed: @escaping @Sendable () async throws -> [Music?], tell: @escaping @Sendable (Double) -> Void = { _ in }) async throws(SongProblem) -> Music {
        if let file = try await Music.timed({ _ in try file(of: song) }) {
            let music = try await Music(at: file, as: song)
            try await Music.timed { try await settle(song, needed: needed, attempt: $0) }
            return music
        }
        let data: Data
        do {
            data = try await download("\(song.id).m4a", limit: song.size) { tell(Double($0) / Double(song.size)) }
        } catch {
            throw Self.problem(error)
        }
        guard data.count == song.size, Self.sum(of: data) == song.sha256 else { throw .damagedOnTheWay }
        // Under a name of its own until it was listened to. Late work of an earlier try cannot touch it either.
        let new = try await Music.timed { attempt in
            let new = try copies.newFile()
            do {
                try Self.write(data, to: new)
                try attempt.checkIsWanted()
            } catch {
                try? FileManager.default.removeItem(at: new)
                throw error is CancellationError ? error : SongProblem.notKept
            }
            return new
        }
        defer { DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: new) } }
        let music = try await Music(at: new, as: song)
        try await Music.timed { attempt in
            try await settle(song, data, from: new, needed: needed, attempt: attempt)
        }
        return music
    }

    /// Puts the song into the shared folder if it is not there, and `new` in the place where this app uses it. All of that happens
    /// while no other copy of the app makes room, and so does finding out what must stay: first what the others that are open have
    /// in use, and only then what the plan that is kept says. Whoever closes in between has written its plan before. So a song
    /// that was just chosen stays, whether its plan has been written yet or not.
    private func settle(_ song: OnlineSong, _ data: Data? = nil, from new: URL? = nil, needed: @Sendable () async throws -> [Music?], attempt: Attempt) async throws {
        let lock = try hold(isWanted: attempt.checkIsWanted)
        defer { Self.release(lock) }
        let others = copies.ofOthers(), own = (try? await needed()).map { Self.sums($0).union([song.sha256]) }
        try attempt.checkIsWanted()
        if new != nil || Self.contents(of: place(of: song), if: song) == nil {
            guard let data = try data ?? copies.contents(of: song) else { throw SongProblem.notKept }
            var needed: Set<String>?
            if let others, let own { needed = own.union(others) }
            try put(data, of: song, needed: needed, isWanted: attempt.checkIsWanted)
        }
        if let new { guard rename(new.path, try copies.place(of: song.sha256).path) == 0 else { throw SongProblem.notKept } }
        if let own { copies.tidy(keeping: own) }
    }

    private static func sums(_ songs: [Music?]) -> Set<String> { Set(songs.compactMap { $0?.online?.sha256 }) }

    /// Stops as soon as the task is cancelled, if nothing arrives any more, and if it takes far too long.
    private func download(_ name: String, limit: Int, tell: @escaping @Sendable (Int) -> Void) async throws -> Data {
        return try await Attempt.result(patience: patience) { attempt in
            try await server.file(URL(string: Self.release + name)!, limit: limit, longest: longest) { count in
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

    /// All of a song, or nil if the file is anything else. Whatever is there, no more than the size of the song is read.
    fileprivate static func contents(of file: URL, if song: OnlineSong) -> Data? {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == song.size,
              let data = try? handle.read(upToCount: song.size + 1), data.count == song.size, sum(of: data) == song.sha256 else { return nil }
        return data
    }

    private static func write(_ data: Data, to new: URL) throws {
        try data.write(to: new, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: new.path)
    }

    /// The copy that this app uses, and nobody else touches. Nil if the song is not here, or no longer what it was. The disk may
    /// not answer, so this is only for work that is timed.
    func file(of song: OnlineSong) throws -> URL? {
        let shared = place(of: song), own = try copies.place(of: song.sha256)
        if let data = Self.contents(of: own, if: song) {
            // Another copy of the app may have made room, or somebody has tidied up. The work may still need it the next time.
            if (try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: shared.path)) == nil {
                if let lock = try? hold() {
                    defer { Self.release(lock) }
                    try? put(data, of: song, needed: nil)
                }
            }
            return own
        }
        guard let data = Self.contents(of: shared, if: song) else { return nil }
        let new = try copies.newFile()
        defer { try? FileManager.default.removeItem(at: new) }
        guard (try? Self.write(data, to: new)) != nil, rename(new.path, own.path) == 0 else { throw SongProblem.notKept }
        // Remembers that it was used.
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: shared.path)
        return own
    }

    /// One copy of the app at a time changes the shared folder. The others wait for a few seconds.
    private func hold(isWanted: () throws -> Void = {}) throws -> Int32 {
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { throw SongProblem.notKept }
        for _ in 0..<250 {
            try isWanted()
            let lock = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
            if lock >= 0 { return lock }
            guard errno == EWOULDBLOCK else { throw SongProblem.notKept }
            usleep(20_000)
        }
        throw SongProblem.notKept
    }

    private static func release(_ lock: Int32) {
        flock(lock, LOCK_UN)
        close(lock)
    }

    /// Puts it into the shared folder. For that, those go that were not used for the longest time, but only as many as it takes, and
    /// none if it would not fit even so, or if it is not known which of them are `needed`. Only for whoever has the lock.
    private func put(_ data: Data, of song: OnlineSong, needed: Set<String>?, isWanted: () throws -> Void = {}) throws {
        let files = FileManager.default, keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        do {
            var others: [(file: URL, sum: String, size: Int, used: Date)] = []
            for file in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
                let name = file.lastPathComponent
                // Only whoever has the lock writes these, so the app was closed in the middle of it.
                if name.wholeMatch(of: /\.[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}\.m4a/) != nil { try? files.removeItem(at: file) }
                guard name.wholeMatch(of: /[0-9a-f]{64}\.m4a/) != nil, name != place(of: song).lastPathComponent else { continue }
                let values = try file.resourceValues(forKeys: keys)
                guard values.isRegularFile == true else { continue }
                others.append((file, file.deletingPathExtension().lastPathComponent, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast))
            }
            func isNeeded(_ sum: String) -> Bool { needed?.contains(sum) ?? true }
            guard others.filter({ isNeeded($0.sum) }).reduce(song.size, { $0 + $1.size }) <= room else { throw SongProblem.notKept }
            try isWanted() // the disk may have taken long
            var total = others.reduce(song.size) { $0 + $1.size }
            for other in others.sorted(by: { $0.used < $1.used }) where total > room && !isNeeded(other.sum) {
                if (try? files.removeItem(at: other.file)) != nil { total -= other.size }
            }
            guard total <= room else { throw SongProblem.notKept }
            let new = folder.appending(path: ".\(UUID()).m4a")
            defer { try? files.removeItem(at: new) }
            try Self.write(data, to: new)
            try isWanted()
            guard rename(new.path, place(of: song).path) == 0 else { throw SongProblem.notKept }
        } catch { throw SongProblem.notKept }
    }
}

/// The songs that this open copy of the app uses, in a temporary folder of its own. What was checked is what is played and saved,
/// whatever happens to the shared folder meanwhile. What is in here also tells the others which songs they must leave in the shared
/// folder. Once the app is closed, the next one that uses such a song removes the folder.
final class SongCopies: @unchecked Sendable {
    private static let prefix = "com.minhtu2501.video-editor.songs-"
    private static var parent: URL { FileManager.default.temporaryDirectory }
    private let lock = NSLock()
    /// Held as long as the folder is in use, so that others can tell.
    private var mine: (folder: URL, hold: Int32)?

    deinit { if let mine { Self.remove(mine.folder, mine.hold) } }

    private static func remove(_ folder: URL, _ hold: Int32) {
        try? FileManager.default.removeItem(at: folder)
        flock(hold, LOCK_UN)
        close(hold)
    }

    private static func hold(_ folder: URL) -> Int32 { open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK) }

    /// Those of all open copies of the app, and what is left of closed ones. Nobody else gives a folder such a name.
    private static func folders() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.lastPathComponent.dropFirst(prefix.count).wholeMatch(of: /[A-Za-z0-9]{6}/) != nil }
    }

    private func folder() throws -> URL {
        try lock.withLock {
            // macOS deletes temporary files after some days.
            if let mine {
                if FileManager.default.fileExists(atPath: mine.folder.path) { return mine.folder }
                Self.remove(mine.folder, mine.hold)
                self.mine = nil
            }
            for left in (try? Self.folders()) ?? [] {
                let hold = Self.hold(left)
                if hold >= 0 { Self.remove(left, hold) }
            }
            // Another copy of the app may take it for one that was left, in the moment before it is held.
            for _ in 0..<5 {
                var template = Array(Self.parent.appending(path: Self.prefix + "XXXXXX").path.utf8CString)
                guard mkdtemp(&template) != nil else { break }
                let folder = URL(filePath: template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }), hold = Self.hold(folder)
                if hold >= 0 {
                    mine = (folder, hold)
                    return folder
                }
            }
            throw SongProblem.notKept
        }
    }

    func place(of sum: String) throws -> URL { try folder().appending(path: "\(sum).m4a") }

    /// Named like a song, because macOS goes by that.
    func newFile() throws -> URL { try folder().appending(path: "\(UUID()).m4a") }

    func contents(of song: OnlineSong) throws -> Data? { OnlineMusic.contents(of: try place(of: song.sha256), if: song) }

    /// The songs that other open copies of the app have in use at the moment, by their checksums. Nil if that cannot be found out.
    func ofOthers() -> Set<String>? {
        guard let folders = try? Self.folders() else { return nil }
        let mine = lock.withLock { self.mine?.folder.lastPathComponent }
        var result: Set<String> = []
        for folder in folders where folder.lastPathComponent != mine {
            let hold = Self.hold(folder)
            if hold >= 0 { // left by one that is closed
                flock(hold, LOCK_UN)
                close(hold)
                continue
            }
            if errno == ENOENT { continue }
            guard errno == EWOULDBLOCK else { return nil }
            do {
                result.formUnion(try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { $0.wholeMatch(of: /([0-9a-f]{64})\.m4a/).map { String($0.1) } })
            } catch CocoaError.fileReadNoSuchFile {} catch { return nil } // closed at this very moment
        }
        return result
    }

    /// Everything else can be copied again if it is wanted.
    func tidy(keeping sums: Set<String>) {
        guard let folder = lock.withLock({ mine?.folder }) else { return }
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.deletingPathExtension().lastPathComponent
            if name.wholeMatch(of: /[0-9a-f]{64}/) != nil, !sums.contains(name) { try? FileManager.default.removeItem(at: file) }
        }
    }
}
