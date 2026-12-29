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

    /// Reads GitHub's description of a release.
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
        func address(of name: String) -> URL? { release.assets.first { $0.name == name }?.browser_download_url }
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
}

/// The releases of this one project on GitHub. Only encrypted connections, and only to GitHub.
public struct ReleaseServer: Sendable {
    public static let github = ReleaseServer()

    private static let latest = URL(string: "https://api.github.com/repos/minhtu2501/video-editor/releases/latest")!
    /// GitHub passes downloads on to one of the last two.
    private static let hosts: Set = ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]

    /// Answers instead of the network in tests.
    private let protocols: [AnyClass]

    init(protocols: [AnyClass] = []) { self.protocols = protocols }

    func latestRelease() async throws -> AppRelease {
        try AppRelease(description: try await data(from: Self.latest, limit: 1_000_000))
    }

    func data(from url: URL, limit: Int) async throws -> Data {
        guard Self.allows(url) else { throw UpdateProblem.download }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 900
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url, delegate: RedirectGuard())
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= Int64(limit)
        else { throw UpdateProblem.download }
        var data = Data()
        data.reserveCapacity(max(0, Int(response.expectedContentLength)))
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= limit else { throw UpdateProblem.download }
        }
        guard response.expectedContentLength < 0 || data.count == Int(response.expectedContentLength) else { throw UpdateProblem.download }
        return data
    }

    private static func allows(_ url: URL) -> Bool { url.scheme == "https" && hosts.contains(url.host() ?? "") }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        /// Without a new request the redirect itself becomes the answer, which is not a download.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.map(allows) == true ? request : nil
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

    public func install(_ release: AppRelease) async throws {
        guard let installed = Info(app) else { throw UpdateProblem.exchange }
        // Next to the app, so that putting it in place is a single step.
        var template = Array(app.deletingLastPathComponent().appending(path: ".my-video.XXXXXX").path.utf8CString)
        guard mkdtemp(&template) != nil else { throw UpdateProblem.exchange }
        let work = URL(filePath: template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        // Unless it ends up holding something that belongs to someone else.
        var mayBeRemoved = true
        defer { if mayBeRemoved { try? FileManager.default.removeItem(at: work) } }

        let new = try await download(release, to: work)
        guard let info = Info(new), info.id == installed.id, info.version == release.version, info.version > installed.version,
              info.runsHere, Self.isSound(new) else { throw UpdateProblem.wrongFile }
        try Task.checkCancellation()
        try exchange(new, mayBeRemoved: &mayBeRemoved)
    }

    /// Returns the unpacked app.
    private func download(_ release: AppRelease, to work: URL) async throws -> URL {
        let checksum: Data, zip: Data
        do {
            checksum = try await server.data(from: release.checksum, limit: 1000)
            zip = try await server.data(from: release.zip, limit: 200_000_000)
        } catch {
            try Task.checkCancellation()
            throw UpdateProblem.download
        }
        let expected = String(decoding: checksum.prefix(64), as: UTF8.self)
        guard SHA256.hash(data: zip).map({ String(format: "%02x", $0) }).joined() == expected else { throw UpdateProblem.wrongFile }

        let file = work.appending(path: "My-Video.zip"), unpacked = work.appending(path: "new")
        try zip.write(to: file)
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", file.path, unpacked.path]
        ditto.standardError = nil
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            ditto.terminationHandler = { _ in continuation.resume() }
            do { try ditto.run() } catch { ditto.terminationHandler = nil; continuation.resume(throwing: error) }
        }
        guard ditto.terminationStatus == 0 else { throw UpdateProblem.wrongFile }
        return unpacked.appending(path: "My Video.app")
    }

    /// The same steps as in `install.sh`.
    private func exchange(_ new: URL, mayBeRemoved: inout Bool) throws {
        let newIdentity = Identity(new), oldIdentity = Identity(app), id = Info(new)?.id
        guard newIdentity != nil, oldIdentity != nil, Info(app)?.id == id, swap(new, app) else { throw UpdateProblem.exchange }
        if Identity(new) == oldIdentity, Info(new)?.id == id { return }
        // Something else took the name just before. Put it back, unless the name has changed hands yet again.
        mayBeRemoved = Identity(app) == newIdentity && swap(new, app) && Identity(new) == newIdentity
        throw UpdateProblem.exchange
    }

    static func swap(_ one: URL, _ other: URL) -> Bool { renamex_np(one.path, other.path, UInt32(RENAME_SWAP)) == 0 }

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
    private struct Info {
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
            runsHere = needed.flatMap { needed in here.map { needed <= $0 } } ?? true
        }
    }
}
