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
    private(set) var isOpeningFiles = false
    private(set) var saving: Saving?
    var rejections: [Rejection] = []
    var isAskingToClose = false
    private(set) var mayClose = false
    let player = PlayerModel()
    let updates: UpdateModel

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var lastDestination: MovieSaver.Destination?
    private var savedPlan: EditPlan?

    init(updates: UpdateModel = UpdateModel()) { self.updates = updates }

    var clips: [Clip] { session.plan.clips }
    var currentClip: Clip? { currentClipID.flatMap { session.plan[$0] } }
    /// Photos have no parts to pick, so only these are shown one by one.
    var videos: [Clip] { clips.filter { !$0.isPhoto } }
    /// The place of the current clip among the videos.
    var currentIndex: Int? { videos.firstIndex { $0.id == currentClipID } }
    /// "Photo 2" is the second photo, however many videos come before it.
    func number(of clip: Clip) -> Int {
        clips.prefix { $0.id != clip.id }.count { $0.isPhoto == clip.isPhoto } + 1
    }
    var canEdit: Bool { (step == .choose || step == .pick) && !isOpeningFiles && !updates.isBusy }
    var canUndo: Bool { canEdit && session.canUndo }
    var isSaving: Bool { if case .working = saving { true } else { false } }
    var hasUnsavedWork: Bool { isSaving || (!clips.isEmpty && savedPlan != session.plan) }

    // MARK: Choosing and arranging

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .image]
        panel.message = String(localized: "Choose photos and videos. You can add more afterwards.")
        panel.prompt = String(localized: "Choose")
        // Not `runModal()`: that would freeze the button for VoiceOver until the panel closes.
        panel.begin { response in
            guard response == .OK else { return }
            Task { await self.open(panel.urls) }
        }
    }

    func open(_ urls: [URL]) async {
        // The window for choosing files may still have been open when the update began.
        guard !updates.isBusy else { return }
        isOpeningFiles = true
        defer { isOpeningFiles = false }
        var added: [Clip] = []
        var turnedDown: [Rejection] = []
        for url in urls {
            do {
                added.append(try await Clip(at: url))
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

    func showLonger(_ photo: Clip, by seconds: Int) {
        session.change { $0[photo.id]?.showLonger(by: seconds) }
        if let photo = session.plan[photo.id] { announce(String(localized: "Shown for \(photo.duration.inWords)")) }
    }

    func undo() {
        guard canUndo else { return }
        let changed = session.undo()
        guard step == .pick else { return }
        // Go to the clip that changed, so the user sees what was undone.
        if let changed, let video = videos.first(where: { $0.id == changed }) {
            if video.id != currentClipID { showClip(video.id) }
        } else {
            show(.choose)
        }
    }

    // MARK: Picking parts

    var canKeepFromHere: Bool { player.state == .ready && currentClip?.canKeep(from: player.recentPictureTime) == true }
    var canStopKeepingHere: Bool { player.state == .ready && currentClip?.canStopKeeping(at: player.recentPictureTime) == true }

    func keepFromHere() { changeCurrentClip { $0.keepFromHere(at: self.player.pictureTime) } }
    func stopKeepingHere() { changeCurrentClip { $0.stopKeepingHere(at: self.player.pictureTime) } }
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
        guard !clips.isEmpty || next == .choose, !videos.isEmpty || next != .pick else { return }
        step = next
        switch next {
        case .choose, .save: break
        case .pick: showClip(currentIndex.map { videos[$0].id } ?? videos[0].id)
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
        guard let currentIndex, videos.indices.contains(currentIndex + offset) else { return }
        showClip(videos[currentIndex + offset].id)
    }

    func goBackAndChange() { show(videos.isEmpty ? .choose : .pick) }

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
}

func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }

extension URL {
    /// The file's name as a person would say it.
    var friendlyName: String { deletingPathExtension().lastPathComponent }
}
