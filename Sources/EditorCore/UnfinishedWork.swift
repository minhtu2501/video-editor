import CoreMedia
import Foundation

/// A small file with everything the user has decided, so that closing the app loses nothing. It only says where the photos
/// and videos are, and never holds any of them.
///
/// Only one copy of the app at a time uses it, the first that is opened. It holds a lock on the folder until it closes.
/// Any other one is told that its work cannot be kept, and changes nothing here.
@MainActor
public final class UnfinishedWork {
    public enum Found: Equatable { case nothing, plan(EditPlan), unreadable }
    enum Problem: Error { case inUse }
    private struct Contents: Codable {
        var version = 1
        let plan: EditPlan
        /// Not there before version 1.2.
        var name: String?
    }

    /// What the user wants to call the video, if they said so. Found and kept together with the rest.
    public var name: String?

    private nonisolated let file: URL
    private nonisolated var folder: URL { file.deletingLastPathComponent() }
    private var lock: Int32 = -1
    /// What was last read or written here. If there is anything else, it is not this one's to replace.
    private var known: Data?
    private var isUnreadable = false

    public init(file: URL) { self.file = file }

    deinit { Self.release(lock) }

    /// The one of this app.
    public static let standard = UnfinishedWork(file: .applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "com.minhtu2501.video-editor").appending(path: "unfinished.json"))

    /// Before use, the file of each clip has to be opened again. Work from before version 1.3 gets the look of a new video.
    public func find(newLook: Look = Look()) -> Found {
        do { try claim() } catch { return .nothing }
        do {
            known = try read()
        } catch {
            isUnreadable = true
            return .unreadable
        }
        guard let known else { return .nothing }
        let decoder = JSONDecoder()
        decoder.userInfo[.newLook] = newLook
        guard let contents = try? decoder.decode(Contents.self, from: known), contents.version == Contents(plan: EditPlan()).version,
              contents.plan.isSound else {
            isUnreadable = true
            return .unreadable
        }
        name = contents.name
        return .plan(contents.plan)
    }

    /// The music of the work that is kept here, whoever has kept it. Nil if there is no work, or none with music, and an error if
    /// that cannot be found out. Changes nothing, and needs no lock. The disk may not answer.
    public nonisolated func music() throws -> Music? {
        struct Contents: Decodable { struct Plan: Decodable { let music: Music? }; let plan: Plan }
        return try read().map { try JSONDecoder().decode(Contents.self, from: $0) }?.plan.music
    }

    /// All of it as it is, to look for names in it even if nobody can make sense of the rest, and with it all that was set aside.
    /// Like `music` in everything else.
    public nonisolated func text() throws -> String {
        // In this order, because what is set aside in between is found the second time.
        let now = try read().map { String(decoding: $0, as: UTF8.self) } ?? ""
        return try ([now] + setAsideFiles().map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }).joined(separator: "\n")
    }

    /// What nobody works on any more and only waits for somebody who can do something with it: work that was set aside, and with
    /// `isOver` also that of last time. As far as `isMeant` says so about what it contains, which is nil if it cannot be read.
    public func leftBehind(isOver: Bool, isMeant: (String?) -> Bool) -> [URL] {
        guard (try? claim()) != nil else { return [] } // another copy of the app looks after it
        let all = ((try? setAsideFiles()) ?? []) + (isOver && FileManager.default.fileExists(atPath: file.path) ? [file] : [])
        return all.filter { isMeant((try? Data(contentsOf: $0)).map { String(decoding: $0, as: UTF8.self) }) }
    }

    /// Only for what `leftBehind` has found, and only if the user has said so. It is gone for good.
    public func throwAway(_ those: [URL]) throws {
        try claim()
        for each in those {
            if each == file {
                guard try isUnreadable || isOurs() else { throw Problem.inUse }
                (known, isUnreadable) = (nil, false)
            }
            do { try FileManager.default.removeItem(at: each) } catch CocoaError.fileNoSuchFile {}
        }
    }

    public func keep(_ plan: EditPlan) throws {
        try claim()
        if isUnreadable { try setAside() }
        guard try isOurs() else { throw Problem.inUse }
        var plan = plan
        // Long, and found out again when the files are opened.
        for index in plan.clips.indices { plan.clips[index].pictureStarts = [] }
        let data = try JSONEncoder().encode(Contents(plan: plan, name: name))
        try data.write(to: file, options: .atomic)
        known = data
    }

    public func forget() throws {
        try claim()
        guard !isUnreadable, try isOurs() else { return }
        do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
        known = nil
    }

    /// Lets the next copy of the app have it, before an update opens that one.
    public func handOver() {
        Self.release(lock)
        lock = -1
    }

    /// Closing alone is not enough: a process that is being started at this moment has its own copy of everything that is
    /// open here, and the lock would stay until that copy is closed too.
    private nonisolated static func release(_ lock: Int32) {
        guard lock >= 0 else { return }
        flock(lock, LOCK_UN)
        close(lock)
    }

    private func claim() throws {
        guard lock < 0 else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lock = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
        guard lock >= 0 else { throw Problem.inUse }
    }

    private nonisolated func read() throws -> Data? {
        do { return try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Another copy of the app may have had it in the meantime, and may have left something.
    private func isOurs() throws -> Bool {
        guard let there = try read() else { return true }
        return there == known
    }

    private nonisolated static let setAsideName = "unfinished-unreadable-"
    private nonisolated func setAsideFiles() throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(Self.setAsideName) }.map { folder.appending(path: $0.lastPathComponent) }
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    /// Damaged, or from a later version of the app. Somebody may still be able to do something with it.
    private func setAside() throws {
        let name = Self.setAsideName + "\(UUID()).json"
        guard renamex_np(file.path, folder.appending(path: name).path, UInt32(RENAME_EXCL)) == 0 || errno == ENOENT
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        isUnreadable = false
        known = nil
    }
}

extension EditPlan {
    /// Whether all of it makes sense. A damaged file could say anything.
    fileprivate var isSound: Bool {
        if case .own(let url, _) = music?.song, !url.isFileURL { return false }
        if let music, !(0...Music.gains.upperBound).contains(music.gain) || music.gain == 0 || !(0...1.001).contains(music.height) { return false }
        return !clips.isEmpty && Set(clips.map(\.id)).count == clips.count && clips.allSatisfy { clip in
            func isTime(_ time: CMTime) -> Bool { time.isNumeric && time >= .zero && time <= clip.duration }
            guard clip.url.isFileURL, isTime(clip.duration), clip.duration > .zero else { return false }
            if clip.isPhoto { return clip.moments.isEmpty && clip.canShowLonger(by: 0) }
            return clip.moments.count { $0.end == nil } <= 1 && Set(clip.moments.map(\.id)).count == clip.moments.count
                && clip.moments.allSatisfy { isTime($0.start) && isTime($0.end ?? clip.duration) && $0.start < $0.end ?? clip.duration }
        }
    }
}
