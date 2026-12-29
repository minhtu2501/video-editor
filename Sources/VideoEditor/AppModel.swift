import AppKit
import CoreMedia
import EditorCore
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class AppModel {
    enum Step: Int, CaseIterable { case choose, pick, preview, save }
    enum Saving { case working(Double), done(URL), failed(any Error) }
    struct Rejection: Identifiable {
        let id = UUID()
        let name: String
        let problem: ClipProblem
    }

    private(set) var step = Step.choose
    private(set) var session = EditSession()
    private(set) var currentClipID: Clip.ID?
    private(set) var isOpeningVideos = false
    private(set) var saving: Saving?
    var rejections: [Rejection] = []
    var isAskingToClose = false
    private(set) var mayClose = false
    let player = PlayerModel()

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var lastDestination: MovieSaver.Destination?
    private var savedPlan: EditPlan?

    var clips: [Clip] { session.plan.clips }
    var currentClip: Clip? { currentClipID.flatMap { session.plan[$0] } }
    var currentIndex: Int? { clips.firstIndex { $0.id == currentClipID } }
    var canEdit: Bool { (step == .choose || step == .pick) && !isOpeningVideos }
    var canUndo: Bool { canEdit && session.canUndo }
    var isSaving: Bool { if case .working = saving { true } else { false } }
    var hasUnsavedWork: Bool { isSaving || (!clips.isEmpty && savedPlan != session.plan) }

    // MARK: Choosing and arranging

    func chooseVideos() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie]
        panel.message = String(localized: "Choose a video. You can add more afterwards.")
        panel.prompt = String(localized: "Choose")
        // Not `runModal()`: that would freeze the button for VoiceOver until the panel closes.
        panel.begin { response in
            guard response == .OK else { return }
            Task { await self.open(panel.urls) }
        }
    }

    func open(_ urls: [URL]) async {
        isOpeningVideos = true
        defer { isOpeningVideos = false }
        var added: [Clip] = []
        var turnedDown: [Rejection] = []
        for url in urls {
            do {
                added.append(try await Clip(videoAt: url))
            } catch {
                turnedDown.append(Rejection(name: url.friendlyName, problem: error))
            }
        }
        session.change { $0.clips += added }
        rejections = turnedDown
        if !added.isEmpty { show(.choose) }
    }

    func move(_ clip: Clip, by offset: Int) { session.change { $0.move(clip.id, by: offset) } }
    func remove(_ clip: Clip) { session.change { $0.clips.removeAll { $0.id == clip.id } } }

    func undo() {
        guard canUndo else { return }
        if let changed = session.undo() {
            // Go to the clip that changed, so the user sees what was undone.
            if step == .pick, changed != currentClipID { showClip(changed) }
        } else if step == .pick {
            show(.choose)
        }
    }

    // MARK: Picking parts

    func keepFromHere() { changeCurrentClip { $0.keepFromHere(at: self.player.exactTime) } }
    func stopKeepingHere() { changeCurrentClip { $0.stopKeepingHere(at: self.player.exactTime) } }
    func remove(_ moment: Moment) {
        changeCurrentClip { $0.moments.removeAll { $0.id == moment.id } }
        if currentClip?.isKeptInFull == true { announce(String(localized: "Whole video kept")) }
    }

    private func changeCurrentClip(_ body: (inout Clip) -> Void) {
        guard let currentClipID else { return }
        session.change { plan in
            guard var clip = plan[currentClipID] else { return }
            body(&clip)
            plan[currentClipID] = clip
        }
    }

    // MARK: Moving between screens

    func show(_ next: Step) {
        player.stop()
        guard !clips.isEmpty || next == .choose else { return }
        step = next
        switch next {
        case .choose, .save: break
        case .pick: showClip(currentClip?.id ?? clips[0].id)
        case .preview: player.load(clips)
        }
    }

    func showClip(_ id: Clip.ID) {
        guard var whole = session.plan[id] else { return }
        currentClipID = id
        whole.moments = []
        player.load([whole])
    }

    func showNeighbor(_ offset: Int) {
        guard let currentIndex, clips.indices.contains(currentIndex + offset) else { return }
        showClip(clips[currentIndex + offset].id)
    }

    func startNewVideo() {
        session = EditSession()
        currentClipID = nil
        saving = nil
        show(.choose)
    }

    // MARK: Saving

    func save() { save(in: .moviesDirectory) }

    /// Asks for a folder only. A save window with a name field would offer to replace files.
    func saveSomewhereElse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choose the folder to save your video in.")
        panel.prompt = String(localized: "Save Here")
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            self.save(in: folder)
        }
    }

    private func save(in folder: URL) {
        save(to: .init(folder: folder, name: Self.videoName(on: .now, in: .current)))
    }

    /// The day as the user's own clock shows it.
    static func videoName(on date: Date, in zone: TimeZone) -> String {
        String(localized: "My Video") + " " + date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
    }

    func trySavingAgain() {
        if let lastDestination { save(to: lastDestination) } else { save() }
    }

    func save(to destination: MovieSaver.Destination) {
        guard !isSaving else { return }
        lastDestination = destination
        saving = .working(0)
        show(.save)
        let plan = session.plan
        saveTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                 reason: "Saving a video")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                let url = try await MovieSaver.save(plan.clips, to: destination) { fraction in
                    Task { @MainActor in if self.isSaving { self.saving = .working(fraction) } }
                }
                savedPlan = plan
                saving = .done(url)
                announce(String(localized: "Your video is ready!"))
            } catch is CancellationError {
                saving = nil
                show(.preview)
            } catch {
                saving = .failed(error)
                announce(String(localized: "Your video could not be saved."))
            }
        }
    }

    func stopSaving() async {
        saveTask?.cancel()
        await saveTask?.value
    }

    func closeAnyway() async {
        await stopSaving()
        mayClose = true
        isAskingToClose = false
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

extension URL {
    /// The file's name as a person would say it.
    var friendlyName: String { deletingPathExtension().lastPathComponent }
}
