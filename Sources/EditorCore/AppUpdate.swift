import CryptoKit
import Foundation
import Security

/// A version number such as 1.2 or 1.10.3. Releases on GitHub write it with a "v" in front.
public struct AppVersion: Comparable, Sendable {
    private let parts: [Int]

    public init?(_ text: String) {
        let pieces = text.trimmingPrefix("v").split(separator: ".", omittingEmptySubsequences: false)
        var parts: [Int] = []
        for piece in pieces {
            guard piece.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(piece) else { return nil }
            parts.append(number)
        }
        while parts.count > 1, parts.last == 0 { parts.removeLast() } // 1.0 is 1
        self.parts = parts
    }

    public static func < (one: Self, other: Self) -> Bool { one.parts.lexicographicallyPrecedes(other.parts) }
}

/// A published version of this app.
public struct AppRelease: Equatable, Sendable {
    public let version: AppVersion
    let zip: URL
    let checksum: URL

    /// Reads GitHub's description of a release. The files have to be the ones of this project and this very version.
    init(description: Data) throws {
        struct Description: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: URL
            }
            let tag_name: String
            let assets: [Asset]
        }
        let release = try JSONDecoder().decode(Description.self, from: description)
        func address(of name: String) -> URL? {
            let expected = "https://github.com/minhtu2501/video-editor/releases/download/\(release.tag_name)/\(name)"
            return release.assets.first { $0.name == name && $0.browser_download_url.absoluteString == expected }?.browser_download_url
        }
        guard let version = AppVersion(release.tag_name), let zip = address(of: "My-Video.zip"),
              let checksum = address(of: "My-Video.zip.sha256") else { throw UpdateProblem.wrongFile }
        self.version = version
        self.zip = zip
        self.checksum = checksum
    }
}

public enum UpdateProblem: Error, Equatable, Sendable {
    /// Something could not be downloaded, or not from the only places allowed.
    case download
    /// What was downloaded is not the version of this app it should be.
    case wrongFile
    /// The new version could not take the place of the old one.
    case exchange
    /// The new version did not open, so the old one is back in its place.
    case launch
    /// The new version did not open or was tampered with, and the old one could not be put back. It is kept here.
    case notRestored(URL)
}

/// The releases of this one project on GitHub. Only encrypted connections, and only to the places named here.
public struct ReleaseServer: Sendable {
    public static let github = ReleaseServer()

    private static let latest = URL(string: "https://api.github.com/repos/minhtu2501/video-editor/releases/latest")!
    /// GitHub passes downloads on to one of these. Nothing else may be passed on.
    private static let storage: Set = ["release-assets.githubusercontent.com", "objects.githubusercontent.com"]

    /// Answers instead of the network in tests.
    private let protocols: [AnyClass]

    init(protocols: [AnyClass] = []) { self.protocols = protocols }

    func latestRelease() async throws -> AppRelease {
        try AppRelease(description: try await data(from: Self.latest, limit: 1_000_000, mayMoveTo: []))
    }

    /// There is no such file, or no such release.
    struct NotThere: Error {}

    /// A file of a release, within so many seconds. `tell` hears again and again how much has arrived.
    func file(_ url: URL, limit: Int, longest: Double = 900, tell: (Int) throws -> Void = { _ in }) async throws -> Data {
        try await data(from: url, limit: limit, mayMoveTo: Self.storage, longest: longest, tell: tell)
    }

    /// The only place in the app that uses the network.
    private func data(from url: URL, limit: Int, mayMoveTo hosts: Set<String>, longest: Double = 900, tell: (Int) throws -> Void = { _ in }) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        // Nothing is remembered from one request to the next, and nothing is said about the user.
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = longest
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url, delegate: RedirectGuard(hosts: hosts))
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 { throw NotThere() }
        guard status == 200, response.expectedContentLength <= Int64(limit)
        else { throw UpdateProblem.download }
        var data = Data()
        data.reserveCapacity(max(0, Int(response.expectedContentLength)))
        for try await byte in bytes {
            data.append(byte)
            if data.count % 4096 == 0 { try tell(data.count) }
            guard data.count <= limit else { throw UpdateProblem.download }
        }
        guard response.expectedContentLength < 0 || data.count == Int(response.expectedContentLength) else { throw UpdateProblem.download }
        return data
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        private let hosts: Set<String>

        init(hosts: Set<String>) { self.hosts = hosts }

        /// Without a new request the redirect itself becomes the answer, which is not a download.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, url.scheme == "https", hosts.contains(url.host() ?? ""),
                  url.port == nil, url.user() == nil, url.password() == nil else { return nil }
            return request
        }
    }
}

/// Replaces the installed app with a newer release, or changes nothing at all.
public struct AppUpdater: Sendable {
    public let app: URL
    private let server: ReleaseServer
    /// Exchanges what two names stand for, in one step.
    var swap: @Sendable (URL, URL) -> Bool = AppUpdater.swap

    /// Nil when this copy cannot replace itself: it is not an app, or it is somewhere the user may not change.
    public init?(app: URL = Bundle.main.bundleURL, server: ReleaseServer = .github) {
        guard app.pathExtension == "app", !app.pathComponents.contains("AppTranslocation"), Info(app) != nil,
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else { return nil }
        self.app = app
        self.server = server
    }

    /// The latest release, if it is newer than the installed app.
    public func newerRelease() async throws -> AppRelease? {
        guard let installed = Info(app) else { return nil }
        let latest = try await server.latestRelease()
        return latest.version > installed.version ? latest : nil
    }

    /// Closes the app that was opened.
    public typealias Stop = @MainActor () -> Void

    /// `open` starts the installed app and returns once it is certain that it works. Until then the old version is kept,
    /// and it gets its place back when `open` fails.
    public func install(_ release: AppRelease, opening open: @MainActor (URL) async throws -> Stop) async throws {
        // This very copy is the one that may be replaced, whatever else gets its name in the meantime.
        guard let old = Identity(app), let installed = Info(app), release.version > installed.version else { throw UpdateProblem.exchange }
        // Next to the app, so that putting it in place is a single step.
        var template = Array(app.deletingLastPathComponent().appending(path: ".my-video.XXXXXX").path.utf8CString)
        guard mkdtemp(&template) != nil else { throw UpdateProblem.exchange }
        let work = URL(filePath: template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        let place = work.appending(path: "new/My Video.app")
        var unpacked: Identity?, isDone = false, lock: Int32 = -1
        defer {
            // Never deletes the old version too early, nor something that belongs to someone else.
            let left = Identity(place)
            if unpacked == nil || left == nil || left == unpacked || (isDone && left == old) { try? FileManager.default.removeItem(at: work) }
            if lock >= 0 { close(lock) }
        }

        try await download(release, to: work)
        unpacked = Identity(place)
        guard let new = unpacked, let info = Info(place), info.id == installed.id, info.version == release.version,
              info.runsHere, Self.isForThisProcessor(place), Self.isSound(place) else { throw UpdateProblem.wrongFile }
        try Task.checkCancellation()
        // Only one installation at a time from here until the new version is open or the old one is back. `install.sh` takes
        // the same lock on the folder. Programs that know nothing of it are the reason for comparing identities as well.
        lock = Darwin.open(app.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
        guard lock >= 0 else { throw UpdateProblem.exchange }
        guard Info(app) == installed, exchange(place, holding: new, for: old) else {
            throw Identity(place) == old ? UpdateProblem.notRestored(place) : .exchange
        }
        do { try await start(new, with: open) } catch {
            throw exchange(place, holding: old, for: new) ? UpdateProblem.launch : .notRestored(place)
        }
        isDone = true
    }

    /// macOS opens an app by its name only, so this cannot rule out that something else takes the name in that very moment.
    /// It notices it afterwards.
    @MainActor private func start(_ new: Identity, with open: @MainActor (URL) async throws -> Stop) async throws {
        guard Identity(app) == new else { throw UpdateProblem.launch }
        let stop = try await open(app)
        guard Identity(app) == new else {
            stop()
            throw UpdateProblem.launch
        }
    }

    /// Gives the app's name to what is in `place`, and the other way round, as long as both are what they should be.
    private func exchange(_ place: URL, holding next: Identity, for current: Identity) -> Bool {
        guard Identity(place) == next, Identity(app) == current, swap(place, app) else { return false }
        if Identity(app) == next, Identity(place) == current { return true }
        // Something else took the name just before. Put it back, unless the name has changed hands yet again.
        if Identity(app) == next { _ = swap(place, app) }
        return false
    }

    /// Downloads and unpacks the app into the folder `new`.
    /// Returns the unpacked app.
    private func download(_ release: AppRelease, to work: URL) async throws {
        let checksum: Data, zip: Data
        do {
            checksum = try await server.file(release.checksum, limit: 1000)
            zip = try await server.file(release.zip, limit: 200_000_000)
        } catch {
            try Task.checkCancellation()
            throw UpdateProblem.download
        }
        let expected = String(decoding: checksum.prefix(64), as: UTF8.self)
        guard SHA256.hash(data: zip).map({ String(format: "%02x", $0) }).joined() == expected else { throw UpdateProblem.wrongFile }

        let file = work.appending(path: "My-Video.zip"), list = work.appending(path: "list"), unpacked = work.appending(path: "new")
        try zip.write(to: file)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: false)
        guard try await Self.isBounded(file, listingIn: list),
              try await Self.run("/usr/bin/tar", "-xf", file.path, "-C", unpacked.path, "--no-same-owner", "--no-same-permissions",
                                 "--no-acls", "--no-xattrs", "--no-fflags", "--no-mac-metadata") else { throw UpdateProblem.wrongFile }
    }

    /// Whether a zip holds the app and nothing else: ordinary files and folders with plain names, each only once, and neither
    /// too many nor too large. `tar` unpacks what it lists here, never beyond the size it lists, and never through links.
    /// The same rules as in `install.sh`.
    static func isBounded(_ zip: URL, listingIn list: URL) async throws -> Bool {
        // `ulimit` keeps even the list from growing without end.
        guard try await run("/bin/sh", "-c", #"ulimit -f 2048; LC_ALL=C exec /usr/bin/tar -tvf "$0" > "$1""#, zip.path, list.path) else { return false }
        let lines = String(decoding: try Data(contentsOf: list), as: UTF8.self).split(separator: "\n")
        var seen: Set<String> = [], size = 0
        for line in lines {
            guard let entry = line.wholeMatch(of: /([d-])(?:[r-][w-][x-]){3} +\d+ +\S+ +\S+ +(\d+) +\S+ +\S+ +\S+ (.+)/), let bytes = Int(entry.2) else { return false }
            let isFolder = entry.1 == "d", parts = entry.3.split(separator: "/", omittingEmptySubsequences: false).dropLast(isFolder ? 1 : 0)
            size += min(bytes, 1_000_000_000)
            guard entry.3.hasSuffix("/") == isFolder, parts.first == "My Video.app", seen.insert(parts.joined(separator: "/").lowercased()).inserted,
                  parts.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9 _.+@~-]+/) != nil && $0 != "." && $0 != ".." && !$0.hasPrefix("._") })
            else { return false }
        }
        return (1...1000).contains(lines.count) && size <= 500_000_000
    }

    private static func run(_ tool: String, _ arguments: String...) async throws -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardError = nil
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do { try process.run() } catch { process.terminationHandler = nil; continuation.resume(throwing: error) }
        }
        return process.terminationReason == .exit && process.terminationStatus == 0
    }

    static func swap(_ one: URL, _ other: URL) -> Bool { renamex_np(one.path, other.path, UInt32(RENAME_SWAP)) == 0 }

    private static func isForThisProcessor(_ app: URL) -> Bool {
        Bundle(url: app)?.executableArchitectures?.contains { $0.intValue == NSBundleExecutableArchitectureARM64 } == true
    }

    /// The signature shows that the app is complete and unchanged since it was built, not who built it.
    private static func isSound(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), nil) == errSecSuccess
    }

    /// This very item, whatever its name.
    private struct Identity: Equatable {
        let device: dev_t, number: ino_t

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            number = info.st_ino
        }
    }

    /// What an app on disk says about itself. `Bundle` would remember the version that was there before.
    private struct Info: Equatable {
        let id: String
        let version: AppVersion
        let runsHere: Bool

        init?(_ app: URL) {
            var item = stat()
            guard lstat(app.path, &item) == 0, item.st_mode & S_IFMT == S_IFDIR, // not a link
                  let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = info["CFBundleIdentifier"] as? String,
                  let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) else { return nil }
            self.id = id
            self.version = version
            let system = ProcessInfo.processInfo.operatingSystemVersion
            let here = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")
            let needed = (info["LSMinimumSystemVersion"] as? String).flatMap(AppVersion.init)
            runsHere = needed.flatMap { needed in here.map { needed <= $0 } } ?? false
        }
    }
}
