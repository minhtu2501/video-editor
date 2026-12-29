import Foundation

/// A small file with everything the user has decided, so that closing the app loses nothing. It only says where the photos
/// and videos are, and never holds any of them.
public struct UnfinishedWork: Sendable {
    private let file: URL

    public init(file: URL) { self.file = file }

    /// The one of this app.
    public static let standard = UnfinishedWork(file: .applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "com.minhtu2501.video-editor").appending(path: "unfinished.json"))

    public func keep(_ plan: EditPlan) throws {
        var plan = plan
        // Long, and found out again when the files are opened.
        for index in plan.clips.indices { plan.clips[index].pictureStarts = [] }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(plan).write(to: file, options: .atomic)
    }

    public func forget() throws {
        do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
    }

    /// Nil when there is nothing, or nothing this version understands. Before use, each clip has to be `reopened()`.
    public func find() -> EditPlan? {
        guard let data = try? Data(contentsOf: file), let plan = try? JSONDecoder().decode(EditPlan.self, from: data),
              !plan.clips.isEmpty else { return nil }
        return plan
    }
}
