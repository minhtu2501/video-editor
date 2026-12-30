import CryptoKit
import Foundation
import Testing
@testable import EditorCore
@testable import VideoEditor

/// Plays GitHub inside the test, so that the real addresses and rules are used without any network.
final class StandInGitHub: URLProtocol, @unchecked Sendable {
    indirect enum Answer: Sendable { case data(Data, promising: Int? = nil), redirect(String), status(Int), offline, never, after(@Sendable () -> Void, Answer) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: Answer] = [:]
    nonisolated(unsafe) private static var asked: [String] = []

    static func play(_ answers: [String: Answer]) { lock.withLock { self.answers = answers; asked = [] } }
    static var requests: [String] { lock.withLock { asked } }

    static let server = ReleaseServer(protocols: [StandInGitHub.self])
    static let latest = "https://api.github.com/repos/minhtu2501/video-editor/releases/latest"
    static let zip = "https://github.com/minhtu2501/video-editor/releases/download/v2.0/My-Video.zip"
    static let storage = "https://release-assets.githubusercontent.com/"

    /// A complete release: the description, and both files behind the redirects GitHub uses.
    static func release(_ zipped: Data, version: String = "2.0", checksum: String? = nil) -> [String: Answer] {
        let sum = checksum ?? SHA256.hash(data: zipped).map { String(format: "%02x", $0) }.joined()
        return [latest: .data(description(version)), zip: .redirect(storage + "zip?key=1"), storage + "zip?key=1": .data(zipped),
                zip + ".sha256": .redirect(storage + "sum"), storage + "sum": .data(Data("\(sum)  My-Video.zip\n".utf8))]
    }

    static func description(_ version: String, assets: [String]? = nil) -> Data {
        let own = zip.replacing("v2.0", with: "v\(version)")
        let list = (assets ?? [own, own + ".sha256"]).map { #"{"name": "\#($0.split(separator: "/").last!)", "size": 5, "browser_download_url": "\#($0)"}"# }
        return Data(#"{"tag_name": "v\#(version)", "name": "x", "draft": false, "body": null, "assets": [\#(list.joined(separator: ","))]}"#.utf8)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { NSObject.cancelPreviousPerformRequests(withTarget: self) }
    @objc private func stay(_ redirect: URLResponse) {
        client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func startLoading() {
        let url = request.url!
        var answer = Self.lock.withLock { Self.asked.append(url.absoluteString); return Self.answers[url.absoluteString] ?? .status(404) }
        if case .after(let action, let rest) = answer { action(); answer = rest }
        func respond(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        switch answer {
        case .never: return
        case .data(let data, let promised):
            client?.urlProtocol(self, didReceive: respond(200, ["Content-Length": "\(promised ?? data.count)"]), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
        case .redirect(let place):
            let response = respond(302, ["Location": place])
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: place)!), redirectResponse: response)
            // Only if nobody goes there. Said at once, it could overtake the answer from the new place.
            perform(#selector(stay), with: response, afterDelay: 0.2)
            return
        case .status(let status):
            client?.urlProtocol(self, didReceive: respond(status), cacheStoragePolicy: .notAllowed)
        case .offline, .after:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized, .timeLimit(.minutes(5))) struct AppUpdateTests {
    let folder = try! TemporaryFolder()
    var applications: URL { folder.url.appending(path: "Applications") }
    var app: URL { applications.appending(path: "My Video.app") }

    static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardError = nil
        try process.run()
        process.waitUntilOver()
        try #require(process.terminationStatus == 0)
    }

    /// A tiny app that is signed like the real one.
    private func makeApp(at url: URL, version: String, id: String = "com.minhtu2501.video-editor", system: String? = "14.0", isForIntel: Bool = false) throws {
        let contents = url.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try Self.run("/usr/bin/lipo", "/usr/bin/true", "-thin", isForIntel ? "x86_64" : "arm64e", "-output", contents.appending(path: "MacOS/VideoEditor").path)
        var info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "VideoEditor",
                    "CFBundlePackageType": "APPL"]
        info["LSMinimumSystemVersion"] = system
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        try Self.run("/usr/bin/codesign", "--force", "--sign", "-", url.path)
    }

    private func zipped(version: String = "2.0", id: String = "com.minhtu2501.video-editor", system: String? = "14.0",
                        isForIntel: Bool = false, damaging: Bool = false) throws -> Data {
        let place = folder.url.appending(path: UUID().uuidString), new = place.appending(path: "My Video.app")
        try makeApp(at: new, version: version, id: id, system: system, isForIntel: isForIntel)
        if damaging { try Data("x".utf8).write(to: new.appending(path: "Contents/extra")) }
        try Self.run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", new.path, place.path + ".zip")
        return try Data(contentsOf: URL(filePath: place.path + ".zip"))
    }

    private func installed(version: String = "1.0") throws -> AppUpdater {
        try makeApp(at: app, version: version)
        return try #require(AppUpdater(app: app, server: StandInGitHub.server))
    }

    private func version(of app: URL) -> String? {
        let info = try? PropertyListSerialization.propertyList(from: Data(contentsOf: app.appending(path: "Contents/Info.plist")), format: nil)
        return (info as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: applications.path) }

    // MARK: Is there a newer version?

    @Test func versionsCompareLikeNumbers() throws {
        func version(_ text: String) throws -> AppVersion { try #require(AppVersion(text)) }
        for (older, newer) in [("1.0", "1.1"), ("1.9", "1.10"), ("1.9.9", "2"), ("0.1", "1.0"), ("v1.0", "1.0.1")] {
            #expect(try version(older) < version(newer))
            #expect(try !(version(newer) < version(older)))
        }
        #expect(try version("1.0") == version("v1"))
        #expect(try version("1.0") == version("1.0.0"))
        for text in ["", "v", "1.", ".1", "1..2", "1.0-beta", "one", "-1", "1.٣", "99999999999999999999"] { #expect(AppVersion(text) == nil, "\(text)") }
    }

    @Test(arguments: [("0.9", false), ("1.0", false), ("1.0.0", false), ("1.0.1", true), ("2.0", true)])
    func onlyANewerReleaseIsOffered(latest: String, isNewer: Bool) async throws {
        StandInGitHub.play([StandInGitHub.latest: .data(StandInGitHub.description(latest))])
        let found = try await installed().newerRelease()
        #expect(found?.version == (isNewer ? AppVersion(latest) : nil))
        #expect(StandInGitHub.requests == [StandInGitHub.latest])
    }

    @Test func unusableAnswersAreNotReleases() async throws {
        let updater = try installed()
        let zip = StandInGitHub.zip
        let bad: [StandInGitHub.Answer] = [.status(404), .status(500), .data(Data("<html>".utf8)), .data(Data("{}".utf8)),
                                           .data(StandInGitHub.description("next")), .data(StandInGitHub.description("2.0", assets: [zip])),
                                           .data(Data(count: 3_000_000)), .redirect("https://example.com/"), .offline,
                                           // Everything has to be of this project, and of the version the release says it is.
                                           .redirect("https://github.com/minhtu2501/video-editor/releases/download/v2.0/latest"),
                                           .data(StandInGitHub.description("3.0", assets: [zip, zip + ".sha256"])),
                                           .data(StandInGitHub.description("2.0", assets: [zip, zip.replacing("v2.0", with: "v1.9") + ".sha256"])),
                                           .data(StandInGitHub.description("2.0", assets: [zip.replacing("minhtu2501", with: "other"), zip + ".sha256"])),
                                           .data(StandInGitHub.description("2.0", assets: [zip, zip.replacing("https", with: "http") + ".sha256"])),
                                           .data(StandInGitHub.description("2.0", assets: ["https://example.com/My-Video.zip", zip + ".sha256"]))]
        for answer in bad {
            StandInGitHub.play([StandInGitHub.latest: answer])
            await #expect(throws: (any Error).self, "\(answer)") { try await updater.newerRelease() }
            #expect(StandInGitHub.requests == [StandInGitHub.latest])
        }
    }

    // MARK: Installing it

    @Test func theNewVersionTakesThePlaceOfTheOldOne() async throws {
        let updater = try installed()
        try Data("mine".utf8).write(to: applications.appending(path: "Other.txt"))
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        try await updater.install(try #require(try await updater.newerRelease())) { opened in
            // Until the new version is open, the earlier one is still there.
            #expect(opened == app && version(of: app) == "2.0")
            let work = try #require(try names().first { $0.hasPrefix(".my-video.") })
            #expect(version(of: applications.appending(path: "\(work)/new/My Video.app")) == "1.0")
            return {}
        }
        #expect(version(of: app) == "2.0")
        #expect(try names().sorted() == ["My Video.app", "Other.txt"])
        try Self.run("/usr/bin/codesign", "--verify", "--strict", app.path)
    }

    static let failures: [(String, UpdateProblem)] = [
        ("wrong checksum", .wrongFile), ("empty checksum", .wrongFile), ("cut off", .download), ("cut off unnoticed", .wrongFile),
        ("redirect to another project", .download), ("redirect to another port", .download), ("redirect with a login", .download), ("foreign redirect", .download), ("unencrypted redirect", .download), ("too large", .download),
        ("offline", .download), ("not a zip", .wrongFile), ("other app", .wrongFile), ("same version", .wrongFile),
        ("other version", .wrongFile), ("needs newer macOS", .wrongFile), ("needs an unknown macOS", .wrongFile), ("needs an odd macOS", .wrongFile), ("only for Intel", .wrongFile), ("damaged signature", .wrongFile), ("exchange fails", .exchange),
    ]

    @Test(arguments: failures.indices)
    func anyFailureLeavesTheOldVersionInPlace(index: Int) async throws {
        let (name, expected) = Self.failures[index]
        var updater = try installed()
        let good = try zipped(), storage = StandInGitHub.storage
        var answers = StandInGitHub.release(good)
        switch name {
        case "wrong checksum": answers = StandInGitHub.release(good, checksum: String(repeating: "0", count: 64))
        case "empty checksum": answers[storage + "sum"] = .data(Data())
        case "cut off": answers[storage + "zip?key=1"] = .data(good.prefix(good.count / 2), promising: good.count)
        case "cut off unnoticed": answers[storage + "zip?key=1"] = .data(good.prefix(good.count / 2))
        case "redirect to another project":
            let other = StandInGitHub.zip.replacing("minhtu2501", with: "other")
            answers[StandInGitHub.zip] = .redirect(other)
            answers[other] = .data(good)
        case "redirect to another port", "redirect with a login":
            let place = storage.replacing(".com", with: ".com:8443"), login = storage.replacing("https://", with: "https://me:secret@")
            answers[StandInGitHub.zip] = .redirect(name.contains("port") ? place : login)
            answers[place] = .data(good)
            answers[login] = .data(good)
        case "foreign redirect": answers[StandInGitHub.zip] = .redirect("https://example.com/My-Video.zip")
        case "unencrypted redirect": answers[StandInGitHub.zip] = .redirect("http://release-assets.githubusercontent.com/zip?key=1")
        case "too large": answers[storage + "zip?key=1"] = .data(good, promising: 2_000_000_000)
        case "offline": answers[StandInGitHub.zip] = .offline
        case "not a zip": answers = StandInGitHub.release(Data("hello".utf8))
        case "other app": answers = StandInGitHub.release(try zipped(id: "com.example.other"))
        case "same version": answers = StandInGitHub.release(try zipped(version: "1.0"))
        case "other version": answers = StandInGitHub.release(try zipped(version: "3.0"))
        case "needs newer macOS": answers = StandInGitHub.release(try zipped(system: "99.0"))
        case "needs an unknown macOS": answers = StandInGitHub.release(try zipped(system: nil))
        case "needs an odd macOS": answers = StandInGitHub.release(try zipped(system: "any"))
        case "only for Intel": answers = StandInGitHub.release(try zipped(isForIntel: true))
        case "damaged signature": answers = StandInGitHub.release(try zipped(damaging: true))
        default: updater.swap = { _, _ in false }
        }
        StandInGitHub.play(answers)
        let release = try #require(try await updater.newerRelease())
        await #expect(throws: expected, "\(name)") { try await updater.install(release, opening: { _ in {} }) }
        #expect(version(of: app) == "1.0")
        #expect(try names() == ["My Video.app"])
        #expect(!StandInGitHub.requests.contains { $0.contains("example.com") || $0.hasPrefix("http:") || $0.contains("/other/") || $0.contains("8443") || $0.contains("secret") })
    }

    /// The same zips as in the checks of the installer.
    @Test func aZipThatHoldsAnythingElseIsNeverUnpacked() async throws {
        let updater = try installed(), good = folder.url.appending(path: "good.zip"), bad = folder.url.appending(path: "bad")
        try zipped().write(to: good)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/bad-zips.py").standardizedFileURL
        try Self.run("/usr/bin/env", "python3", script.path, good.path, bad.path)
        #expect(try await AppUpdater.isBounded(good, listingIn: folder.url.appending(path: "list")))
        let before = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).sorted()
        let zips = try FileManager.default.contentsOfDirectory(at: bad, includingPropertiesForKeys: nil)
        #expect(zips.count == 11)
        for zip in zips {
            // Only unpacking shows that a file is larger than the list says.
            let isListedWell = zip.lastPathComponent == "larger than it says.zip"
            #expect(try await AppUpdater.isBounded(zip, listingIn: folder.url.appending(path: "list")) == isListedWell, "\(zip.lastPathComponent)")
            StandInGitHub.play(StandInGitHub.release(try Data(contentsOf: zip)))
            let release = try #require(try await updater.newerRelease())
            await #expect(throws: UpdateProblem.wrongFile, "\(zip.lastPathComponent)") { try await updater.install(release, opening: { _ in {} }) }
            #expect(version(of: app) == "1.0")
            #expect(try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).sorted() == before, "\(zip.lastPathComponent)")
            #expect(!FileManager.default.fileExists(atPath: "/tmp/my-video-escaped"))
        }
    }

    /// Somebody may run the installer while the update is still being downloaded, or put a copy there by hand.
    @Test(arguments: [true, false]) func aNewerCopyThatArrivesMeanwhileStays(isDuringDownload: Bool) async throws {
        var updater = try installed()
        let app = app, moved = folder.url.appending(path: "moved.app"), newer = folder.url.appending(path: "newer.app")
        try makeApp(at: newer, version: "3.0")
        let arrive: @Sendable () -> Void = {
            guard !FileManager.default.fileExists(atPath: moved.path) else { return }
            try? FileManager.default.moveItem(at: app, to: moved)
            try? FileManager.default.moveItem(at: newer, to: app)
        }
        var answers = StandInGitHub.release(try zipped())
        if isDuringDownload {
            answers[StandInGitHub.zip] = .after(arrive, answers[StandInGitHub.zip]!)
        } else {
            updater.swap = { arrive(); return AppUpdater.swap($0, $1) }
        }
        StandInGitHub.play(answers)
        let release = try #require(try await updater.newerRelease())
        await #expect(throws: UpdateProblem.exchange) { try await updater.install(release, opening: { _ in {} }) }
        #expect(version(of: app) == "3.0")
        #expect(version(of: moved) == "1.0")
        #expect(try names() == ["My Video.app"])
    }

    @Test func anotherAppThatTakesTheNameAtTheLastMomentIsPutBack() async throws {
        var updater = try installed()
        let app = app, moved = folder.url.appending(path: "moved.app"), other = folder.url.appending(path: "other.app")
        try makeApp(at: other, version: "7.0", id: "com.example.other")
        updater.swap = { one, two in
            if !FileManager.default.fileExists(atPath: moved.path) {
                try? FileManager.default.moveItem(at: app, to: moved)
                try? FileManager.default.moveItem(at: other, to: app)
            }
            return AppUpdater.swap(one, two)
        }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())
        await #expect(throws: UpdateProblem.exchange) { try await updater.install(release, opening: { _ in {} }) }
        #expect(version(of: app) == "7.0")
        #expect(version(of: moved) == "1.0")
        #expect(try names() == ["My Video.app"])
    }

    @Test func theOldVersionIsKeptWhenTheNewOneIsReplacedAtTheLastMoment() async throws {
        var updater = try installed()
        let moved = folder.url.appending(path: "moved.app"), other = folder.url.appending(path: "other.app")
        try makeApp(at: other, version: "2.0")
        updater.swap = { one, two in
            try? FileManager.default.moveItem(at: one, to: moved)
            try? FileManager.default.moveItem(at: other, to: one)
            return AppUpdater.swap(one, two)
        }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())
        var kept: URL?
        do {
            try await updater.install(release) { _ in Issue.record("opened something that was not checked"); return {} }
        } catch UpdateProblem.notRestored(let place) { kept = place }
        #expect(version(of: try #require(kept)) == "1.0")
    }

    @Test func anotherAppIsKeptWhenItCannotBePutBack() async throws {
        var updater = try installed()
        let app = app, moved = folder.url.appending(path: "moved.app"), other = folder.url.appending(path: "other.app")
        try makeApp(at: other, version: "7.0", id: "com.example.other")
        updater.swap = { one, two in
            guard !FileManager.default.fileExists(atPath: moved.path) else { return false }
            try? FileManager.default.moveItem(at: app, to: moved)
            try? FileManager.default.moveItem(at: other, to: app)
            return AppUpdater.swap(one, two)
        }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())
        await #expect(throws: UpdateProblem.exchange) { try await updater.install(release, opening: { _ in {} }) }
        let work = try #require(try names().first { $0.hasPrefix(".my-video.") })
        #expect(version(of: applications.appending(path: "\(work)/new/My Video.app")) == "7.0")
    }

    /// The installer locks the folder too, so that neither gets in between the steps of the other.
    @Test func onlyOneInstallationHappensAtATime() async throws {
        var updater = try installed()
        let folder = applications
        let isFree: @Sendable () -> Bool = {
            let file = Darwin.open(folder.path, O_RDONLY | O_EXLOCK | O_NONBLOCK)
            defer { close(file) }
            return file >= 0
        }
        updater.swap = { one, two in
            #expect(!isFree())
            return AppUpdater.swap(one, two)
        }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())

        let other = Darwin.open(folder.path, O_RDONLY | O_EXLOCK | O_NONBLOCK)
        await #expect(throws: UpdateProblem.exchange) { try await updater.install(release) { _ in Issue.record("opened"); return {} } }
        #expect(try version(of: app) == "1.0" && names() == ["My Video.app"])
        close(other)

        // Held until the new version is open, or the earlier one is back.
        await #expect(throws: UpdateProblem.launch) { try await updater.install(release) { _ in #expect(!isFree()); throw CocoaError(.fileNoSuchFile) } }
        #expect(isFree())
        try await updater.install(release) { _ in #expect(!isFree()); return {} }
        #expect(isFree())
        #expect(version(of: app) == "2.0")
    }

    @Test func aVersionReplacedWhileItOpensIsNotASuccess() async throws {
        let updater = try installed(), app = app
        let moved = folder.url.appending(path: "moved.app"), other = folder.url.appending(path: "other.app")
        try makeApp(at: other, version: "3.0")
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())
        let stopped = folder.url.appending(path: "stopped")
        var kept: URL?
        do {
            try await updater.install(release) { _ in
                try FileManager.default.moveItem(at: app, to: moved)
                try FileManager.default.moveItem(at: other, to: app)
                return { try? Data().write(to: stopped) }
            }
        } catch UpdateProblem.notRestored(let place) { kept = place }
        #expect(FileManager.default.fileExists(atPath: stopped.path))
        #expect(version(of: app) == "3.0")
        #expect(version(of: try #require(kept)) == "1.0")
    }

    /// Opening happens on the main thread, which may be busy for a moment after the exchange.
    @MainActor @Test func nothingElseIsOpenedInPlaceOfTheNewVersion() async throws {
        let updater = try installed(), app = app
        let moved = folder.url.appending(path: "moved.app"), other = folder.url.appending(path: "other.app")
        try makeApp(at: other, version: "3.0")
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())
        let update = Task.detached { try await updater.install(release) { _ in Issue.record("opened something else"); return {} } }
        let limit = Date.now + 20
        while version(of: app) != "2.0", .now < limit { usleep(1000) }
        usleep(200_000)
        try FileManager.default.moveItem(at: app, to: moved)
        try FileManager.default.moveItem(at: other, to: app)
        var kept: URL?
        do { try await update.value } catch UpdateProblem.notRestored(let place) { kept = place }
        #expect(version(of: app) == "3.0")
        #expect(version(of: try #require(kept)) == "1.0")
    }

    @Test func anEarlierVersionReturnsWhenTheNewOneDoesNotOpen() async throws {
        let updater = try installed()
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())
        await #expect(throws: UpdateProblem.launch) { try await updater.install(release) { _ in throw CocoaError(.fileNoSuchFile) } }
        #expect(version(of: app) == "1.0")
        #expect(try names() == ["My Video.app"])
        try Self.run("/usr/bin/codesign", "--verify", "--strict", app.path)
    }

    /// Either the exchange fails, or something else has the name by then.
    @Test(arguments: [true, false]) func anEarlierVersionThatCannotReturnIsKept(isNameTaken: Bool) async throws {
        var updater = try installed()
        let app = app, moved = folder.url.appending(path: "moved.app"), other = folder.url.appending(path: "other.app")
        try makeApp(at: other, version: "7.0", id: "com.example.other")
        updater.swap = { one, two in
            if FileManager.default.fileExists(atPath: moved.path) { return false }
            return AppUpdater.swap(one, two)
        }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        let release = try #require(try await updater.newerRelease())
        var kept: URL?
        do {
            try await updater.install(release) { _ in
                try FileManager.default.moveItem(at: app, to: moved)
                try FileManager.default.moveItem(at: isNameTaken ? other : moved, to: app)
                if !isNameTaken { try FileManager.default.copyItem(at: app, to: moved) }
                throw CocoaError(.fileNoSuchFile)
            }
        } catch UpdateProblem.notRestored(let place) { kept = place }
        #expect(version(of: try #require(kept)) == "1.0")
        #expect(version(of: app) == (isNameTaken ? "7.0" : "2.0"))
    }

    @Test func copiesThatCannotReplaceThemselvesNeverAsk() throws {
        try makeApp(at: app, version: "1.0")
        #expect(AppUpdater(app: app, server: StandInGitHub.server) != nil)
        #expect(AppUpdater(app: folder.url, server: StandInGitHub.server) == nil) // run without being an app
        // macOS runs a copy from a random read-only place when a downloaded app was never moved.
        let translocated = folder.url.appending(path: "AppTranslocation/1/d/My Video.app")
        try makeApp(at: translocated, version: "1.0")
        #expect(AppUpdater(app: translocated, server: StandInGitHub.server) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: applications.path)
        #expect(AppUpdater(app: app, server: StandInGitHub.server) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: applications.path)
    }

    // MARK: What the user notices

    @MainActor private func model(_ updater: AppUpdater?, quit: @escaping @MainActor () -> Void = {},
                                  relaunch: @escaping @MainActor (URL) async throws -> AppUpdater.Stop = { _ in {} }) -> UpdateModel {
        UpdateModel(updater: updater, relaunch: relaunch, quit: quit)
    }

    /// As on the day of version 1.1: the app had been open in the afternoon, the release came in the evening, and whoever
    /// opened the app after that was told nothing until the next day.
    @MainActor @Test func aReleaseIsOfferedAtTheNextStartEvenOnTheSameDay() async throws {
        let updater = try installed()
        func start() async -> UpdateModel {
            let model = UpdateModel(updater: updater, relaunch: { _ in {} }, quit: {})
            await model.check()
            return model
        }
        StandInGitHub.play([StandInGitHub.latest: .data(StandInGitHub.description("1.0"))])
        #expect(await !start().isOffering)
        StandInGitHub.play([StandInGitHub.latest: .data(StandInGitHub.description("2.0"))]) // published
        #expect(await start().isOffering)
        // Whoever closes the app without an answer, or with "Later", finds the offer again as well.
        let model = await start()
        #expect(model.isOffering)
        model.later()
        #expect(!model.isOffering)
        #expect(await start().isOffering)
    }

    /// Even if the window comes back while the app is running, which starts everything that belongs to it once more.
    @MainActor @Test func laterMeansNotBeforeTheNextStart() async throws {
        let model = model(try installed())
        StandInGitHub.play([StandInGitHub.latest: .data(StandInGitHub.description("2.0"))])
        await model.check()
        #expect(model.isOffering)
        model.later()
        await model.check()
        #expect(!model.isOffering && model.problem == nil && StandInGitHub.requests.count == 1)
    }

    /// The start screen is there and can be used, however long GitHub takes.
    @MainActor @Test func nothingWaitsForTheAnswer() async throws {
        let updates = model(try installed())
        StandInGitHub.play([StandInGitHub.latest: .never])
        let app = AppModel(updates: updates)
        let asking = Task { await updates.check() }
        try await waitUntil { !StandInGitHub.requests.isEmpty }
        #expect(app.canEdit && !updates.isBusy && !updates.isOffering)
        await app.open([try Fixture().writePhoto(in: folder)])
        #expect(app.clips.count == 1 && StandInGitHub.requests.count == 1)
        asking.cancel()
        await asking.value
        #expect(!updates.isOffering && updates.problem == nil)
    }

    /// No network, too many questions from one place, a fault at GitHub, or something else in between.
    @MainActor @Test(arguments: [StandInGitHub.Answer.offline, .status(403), .status(429), .status(503), .data(Data("<html>".utf8))])
    func anAnswerThatIsOfNoUseMeansSilenceAndAnotherTryNextTime(answer: StandInGitHub.Answer) async throws {
        let updater = try installed()
        StandInGitHub.play([StandInGitHub.latest: answer])
        let first = UpdateModel(updater: updater, relaunch: { _ in {} }, quit: {})
        await first.check()
        #expect(!first.isOffering && first.problem == nil)
        StandInGitHub.play([StandInGitHub.latest: .data(StandInGitHub.description("2.0"))])
        let second = UpdateModel(updater: updater, relaunch: { _ in {} }, quit: {})
        await second.check()
        #expect(second.isOffering)
    }

    @MainActor @Test func updatingHappensOnlyWhenAskedAndThenOpensTheNewVersion() async throws {
        var opened: [URL] = [], quits = 0
        let model = model(try installed(), quit: { quits += 1 }) { opened.append($0); #expect(quits == 0); return {} }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check()
        #expect(version(of: app) == "1.0" && opened.isEmpty)
        #expect(StandInGitHub.requests == [StandInGitHub.latest])
        await model.update()
        #expect(version(of: app) == "2.0")
        #expect(opened == [app] && quits == 1 && !model.isWorking)
        // Nothing new can be started in the old version.
        let app = AppModel(updates: model)
        await app.open([try Fixture().writePhoto(in: folder)])
        #expect(!app.canEdit && app.clips.isEmpty)
    }

    /// Both versions are open for a moment. The new one already has to find the unfinished work, and if it does not open
    /// after all, the old one goes on with it.
    @MainActor @Test(arguments: [true, false]) func theNewVersionFindsTheUnfinishedWork(isOpening: Bool) async throws {
        let file = folder.url.appending(path: "support/unfinished.json"), photo = try Fixture().writePhoto(in: folder)
        try UnfinishedWork(file: file).keep(EditPlan(clips: [Clip(photo: photo)]))
        var found: Int?
        let model = model(try installed(), relaunch: { _ in
            let next = AppModel(unfinished: UnfinishedWork(file: file))
            found = next.workOfLastTime?.clips.count
            if !isOpening { throw UpdateProblem.launch }
            return {}
        })
        let app = AppModel(updates: model, unfinished: UnfinishedWork(file: file))
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check()
        await model.update()
        #expect(found == 1)
        guard !isOpening else { return }
        await app.carryOn()
        app.showLonger(app.clips[0], by: 1)
        #expect(!app.wouldLoseWork)
    }

    /// The last video is being thrown away, and the disk does not answer. If the new version had the work by then, its own would go.
    @MainActor @Test func nothingIsHandedOverWhileAVideoIsBeingThrownAway() async throws {
        let photos = PhotosCopiesTests(), gate = PhotosCopiesTests.Gate(), photo = try photos.photo(), file = photos.work
        let size = Int64(try Data(contentsOf: photo).count)
        var next: AppModel?
        let updates = model(try installed(), relaunch: { _ in
            next = AppModel(updates: UpdateModel(updater: nil), unfinished: UnfinishedWork(file: file))
            await next?.open([photo])
            return {}
        })
        let old = try await photos.offered(photos.copies(most: size * 2 + 10), updates: updates, beforeRemoving: gate.pass)
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await updates.check()
        let making = Task { await old.makeRoom() }
        try await waitUntil(within: .seconds(20)) { old.throwingAway == .open }
        old.rejections = []
        await updates.update()
        #expect(next == nil && updates.isOffering && !updates.isBusy && version(of: app) == "1.0")
        #expect(throws: (any Error).self) { try UnfinishedWork(file: file).keep(EditPlan(clips: [Clip(photo: photo)])) }
        // Quitting does not wait for good, but whoever is opened then does not get the work either.
        old.close()
        #expect(old.isMakingRoom)
        #expect(throws: (any Error).self) { try UnfinishedWork(file: file).keep(EditPlan(clips: [Clip(photo: photo)])) }
        gate.open()
        await making.value
        #expect(!FileManager.default.fileExists(atPath: file.path))
        // Now it can be updated, and what the new version keeps stays.
        await updates.update()
        #expect(version(of: app) == "2.0" && next?.isEverythingChosenKept == true)
        next?.updates.handOver()
        #expect(AppModel(updates: UpdateModel(updater: nil), unfinished: UnfinishedWork(file: file)).workOfLastTime?.clips.count == 1)
    }

    /// Should something begin during an update after all, the new version is not opened.
    @MainActor @Test func theLastMomentCountsAsWell() async throws {
        var opened = 0, isHandedOver = false, asked = 0
        let model = model(try installed(), relaunch: { _ in opened += 1; return {} })
        model.handOver = { isHandedOver = true }
        model.isHeldUp = { asked += 1; return asked > 1 }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check()
        await model.update()
        #expect(model.problem == .launch && opened == 0 && !isHandedOver && version(of: app) == "1.0")
    }

    @MainActor @Test func quittingInTheMiddleOfAnUpdateLeavesTheOldVersion() async throws {
        var opened: [URL] = []
        let model = model(try installed(), relaunch: { opened.append($0); return {} })
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check()
        async let updating: Void = model.update()
        try await waitUntil(pause: nil) { model.isWorking }
        await model.stop()
        await updating
        #expect(version(of: app) == "1.0" && opened.isEmpty)
        #expect(try names() == ["My Video.app"])
        // Someone who only wanted to wait can still say yes.
        #expect(model.isOffering && model.problem == nil)
        await model.update()
        #expect(version(of: app) == "2.0" && opened.count == 1)
    }

    /// Stopped at the very moment something else went wrong. That has to be said, and not look like a stop.
    @MainActor @Test func aStopDoesNotHideWhatWentWrong() async throws {
        var updater = try installed()
        updater.swap = { _, _ in
            withUnsafeCurrentTask { $0!.cancel() } // what "Stop Updating" does
            return false
        }
        let model = model(updater)
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check()
        await model.update()
        #expect(model.problem == .exchange && !model.isOffering)
        #expect(version(of: app) == "1.0")
    }

    @MainActor @Test func aFailedUpdateSaysSoAndCanBeTriedAgain() async throws {
        let model = model(try installed())
        var answers = StandInGitHub.release(try zipped())
        let good = answers[StandInGitHub.zip]
        answers[StandInGitHub.zip] = .offline
        StandInGitHub.play(answers)
        await model.check()
        await model.update()
        #expect(model.problem == .download && !model.isBusy)
        #expect(version(of: app) == "1.0")
        answers[StandInGitHub.zip] = good
        StandInGitHub.play(answers)
        await model.update()
        #expect(version(of: app) == "2.0")
    }

    @MainActor @Test func aNewVersionThatDoesNotOpenLeavesTheOldOneReadyForWork() async throws {
        var quits = 0
        let model = model(try installed(), quit: { quits += 1 }) { _ in throw UpdateProblem.launch }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check()
        await model.update()
        #expect(model.problem == .launch && quits == 0)
        #expect(version(of: app) == "1.0")
        let app = AppModel(updates: model)
        await app.open([try Fixture().writePhoto(in: folder)])
        #expect(app.clips.count == 1)
    }

    @MainActor @Test func quittingWhileTheNewVersionOpensLeavesTheOldVersion() async throws {
        var isOpening = false, quits = 0
        let model = model(try installed(), quit: { quits += 1 }) { _ in isOpening = true; try await Task.sleep(for: .seconds(60)); return {} }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check()
        async let updating: Void = model.update()
        try await waitUntil(pause: nil) { isOpening }
        await model.stop()
        await updating
        #expect(version(of: app) == "1.0" && quits == 0)
        #expect(try names() == ["My Video.app"])
    }
}
