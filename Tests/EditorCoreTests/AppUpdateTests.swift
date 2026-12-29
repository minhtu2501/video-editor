import CryptoKit
import Foundation
import Testing
@testable import EditorCore
@testable import VideoEditor

/// Plays GitHub inside the test, so that the real addresses and rules are used without any network.
final class StandInGitHub: URLProtocol, @unchecked Sendable {
    enum Answer { case data(Data, promising: Int? = nil), redirect(String), status(Int), offline }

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

    static func description(_ version: String, assets: [String] = [zip, zip + ".sha256"]) -> Data {
        let list = assets.map { #"{"name": "\#($0.split(separator: "/").last!)", "size": 5, "browser_download_url": "\#($0)"}"# }
        return Data(#"{"tag_name": "v\#(version)", "name": "x", "draft": false, "body": null, "assets": [\#(list.joined(separator: ","))]}"#.utf8)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let answer = Self.lock.withLock { Self.asked.append(url.absoluteString); return Self.answers[url.absoluteString] ?? .status(404) }
        func respond(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        switch answer {
        case .data(let data, let promised):
            client?.urlProtocol(self, didReceive: respond(200, ["Content-Length": "\(promised ?? data.count)"]), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
        case .redirect(let place):
            let response = respond(302, ["Location": place])
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: place)!), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        case .status(let status):
            client?.urlProtocol(self, didReceive: respond(status), cacheStoragePolicy: .notAllowed)
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Settings that are gone after the test.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey name: String) -> Any? { values[name] }
    override func set(_ value: Any?, forKey name: String) { values[name] = value }
}

@Suite(.serialized) struct AppUpdateTests {
    let folder = try! TemporaryFolder()
    var applications: URL { folder.url.appending(path: "Applications") }
    var app: URL { applications.appending(path: "My Video.app") }

    static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardError = nil
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    /// A tiny app that is signed like the real one.
    private func makeApp(at url: URL, version: String, id: String = "com.minhtu2501.video-editor", system: String = "14.0") throws {
        let contents = url.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: contents.appending(path: "MacOS/VideoEditor"))
        let info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "VideoEditor",
                    "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": system]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        try Self.run("/usr/bin/codesign", "--force", "--sign", "-", url.path)
    }

    private func zipped(version: String = "2.0", id: String = "com.minhtu2501.video-editor", system: String = "14.0",
                        damaging: Bool = false) throws -> Data {
        let place = folder.url.appending(path: UUID().uuidString), new = place.appending(path: "My Video.app")
        try makeApp(at: new, version: version, id: id, system: system)
        if damaging { try Data("x".utf8).write(to: new.appending(path: "Contents/extra")) }
        try Self.run("/usr/bin/ditto", "-c", "-k", "--keepParent", new.path, place.path + ".zip")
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
                                           .data(Data(count: 3_000_000)), .redirect("https://example.com/"), .offline]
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
        try await updater.install(try #require(try await updater.newerRelease()))
        #expect(version(of: app) == "2.0")
        #expect(try names().sorted() == ["My Video.app", "Other.txt"])
        try Self.run("/usr/bin/codesign", "--verify", "--strict", app.path)
    }

    static let failures: [(String, UpdateProblem)] = [
        ("wrong checksum", .wrongFile), ("empty checksum", .wrongFile), ("cut off", .download), ("cut off unnoticed", .wrongFile),
        ("foreign zip", .download), ("foreign redirect", .download), ("unencrypted redirect", .download), ("too large", .download),
        ("offline", .download), ("not a zip", .wrongFile), ("other app", .wrongFile), ("same version", .wrongFile),
        ("other version", .wrongFile), ("needs newer macOS", .wrongFile), ("damaged signature", .wrongFile), ("exchange fails", .exchange),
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
        case "foreign zip":
            answers[StandInGitHub.latest] = .data(StandInGitHub.description("2.0", assets: ["https://example.com/My-Video.zip", StandInGitHub.zip + ".sha256"]))
        case "foreign redirect": answers[StandInGitHub.zip] = .redirect("https://example.com/My-Video.zip")
        case "unencrypted redirect": answers[StandInGitHub.zip] = .redirect("http://release-assets.githubusercontent.com/zip?key=1")
        case "too large": answers[storage + "zip?key=1"] = .data(good, promising: 2_000_000_000)
        case "offline": answers[StandInGitHub.zip] = .offline
        case "not a zip": answers = StandInGitHub.release(Data("hello".utf8))
        case "other app": answers = StandInGitHub.release(try zipped(id: "com.example.other"))
        case "same version": answers = StandInGitHub.release(try zipped(version: "1.0"))
        case "other version": answers = StandInGitHub.release(try zipped(version: "3.0"))
        case "needs newer macOS": answers = StandInGitHub.release(try zipped(system: "99.0"))
        case "damaged signature": answers = StandInGitHub.release(try zipped(damaging: true))
        default: updater.swap = { _, _ in false }
        }
        StandInGitHub.play(answers)
        let release = try #require(try await updater.newerRelease())
        await #expect(throws: expected, "\(name)") { try await updater.install(release) }
        #expect(version(of: app) == "1.0")
        #expect(try names() == ["My Video.app"])
        #expect(!StandInGitHub.requests.contains { $0.contains("example.com") || $0.hasPrefix("http:") })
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
        await #expect(throws: UpdateProblem.exchange) { try await updater.install(release) }
        #expect(version(of: app) == "7.0")
        #expect(version(of: moved) == "1.0")
        #expect(try names() == ["My Video.app"])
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
        await #expect(throws: UpdateProblem.exchange) { try await updater.install(release) }
        let work = try #require(try names().first { $0.hasPrefix(".my-video.") })
        #expect(version(of: applications.appending(path: "\(work)/new/My Video.app")) == "7.0")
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

    @MainActor private func model(_ updater: AppUpdater?, relaunch: @escaping @MainActor (URL) -> Void = { _ in }) -> UpdateModel {
        UpdateModel(updater: updater, defaults: MemoryDefaults(), relaunch: relaunch)
    }

    @MainActor @Test func gitHubIsAskedAtMostOnceADay() async throws {
        let model = model(try installed()), start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        StandInGitHub.play([StandInGitHub.latest: .data(StandInGitHub.description("2.0"))])
        await model.check(at: start)
        #expect(model.isOffering)
        model.later()
        #expect(!model.isOffering)
        await model.check(at: start + 23 * 3600)
        #expect(!model.isOffering)
        #expect(StandInGitHub.requests.count == 1)
        await model.check(at: start + 25 * 3600)
        #expect(model.isOffering)
        #expect(StandInGitHub.requests.count == 2)
        // A clock that was set back must not switch updates off.
        model.later()
        await model.check(at: start - 1_000_000)
        #expect(model.isOffering)
    }

    @MainActor @Test func noNetworkMeansSilenceAndAnotherTryNextTime() async throws {
        let model = model(try installed()), now = Date.now
        StandInGitHub.play([StandInGitHub.latest: .offline])
        await model.check(at: now)
        #expect(!model.isOffering && !model.hasFailed)
        StandInGitHub.play([StandInGitHub.latest: .data(StandInGitHub.description("2.0"))])
        await model.check(at: now + 60)
        #expect(model.isOffering)
    }

    @MainActor @Test func updatingHappensOnlyWhenAskedAndThenOpensTheNewVersion() async throws {
        var opened: [URL] = []
        let model = model(try installed()) { opened.append($0) }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check(at: .now)
        #expect(version(of: app) == "1.0" && opened.isEmpty)
        #expect(StandInGitHub.requests == [StandInGitHub.latest])
        await model.update()
        #expect(version(of: app) == "2.0")
        #expect(opened == [app])
        // Nothing new can be started in the old version.
        let app = AppModel(updates: model)
        await app.open([try Fixture().writePhoto(in: folder)])
        #expect(!app.canEdit && app.clips.isEmpty)
    }

    @MainActor @Test func quittingInTheMiddleOfAnUpdateLeavesTheOldVersion() async throws {
        var opened: [URL] = []
        let model = model(try installed()) { opened.append($0) }
        StandInGitHub.play(StandInGitHub.release(try zipped()))
        await model.check(at: .now)
        async let updating: Void = model.update()
        while !model.isWorking { await Task.yield() }
        await model.stop()
        await updating
        #expect(version(of: app) == "1.0" && opened.isEmpty)
        #expect(try names() == ["My Video.app"])
    }

    @MainActor @Test func aFailedUpdateSaysSoAndCanBeTriedAgain() async throws {
        let model = model(try installed())
        var answers = StandInGitHub.release(try zipped())
        let good = answers[StandInGitHub.zip]
        answers[StandInGitHub.zip] = .offline
        StandInGitHub.play(answers)
        await model.check(at: .now)
        await model.update()
        #expect(model.hasFailed && !model.isBusy)
        #expect(version(of: app) == "1.0")
        answers[StandInGitHub.zip] = good
        StandInGitHub.play(answers)
        await model.update()
        #expect(version(of: app) == "2.0")
    }
}
