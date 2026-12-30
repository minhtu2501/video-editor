import AppKit
import CoreMedia
import EditorCore
import Observation
import os
import UniformTypeIdentifiers

@MainActor @Observable
final class AppModel {
    enum Step: Int, CaseIterable, Comparable {
        case choose, pick, preview, save
        static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
    }
    enum Saving {
        case working(MovieSaver.Progress), done(URL), failed(any Error)
        /// It was saved here, but this file is no longer there, or it is another one.
        case gone(URL)
    }
    struct Rejection: Identifiable {
        let id = UUID()
        let name: String
        /// Nil if there is no file that the user could look at.
        let url: URL?
        fileprivate(set) var problem: ClipProblem
        let isFromPhotos: Bool

        init(url: URL, problem: ClipProblem, isFromPhotos: Bool = false) {
            (name, self.url, self.problem, self.isFromPhotos) = (url.friendlyName, isFromPhotos ? nil : url, problem, isFromPhotos)
        }
        /// One that never arrived.
        init(name: String?, problem: ClipProblem) {
            (self.name, url, self.problem, isFromPhotos) = (name ?? String(localized: "Photo or video"), nil, problem, true)
        }
    }

    private(set) var step = Step.choose
    private(set) var session = EditSession() { didSet { keepWork() } }
    private(set) var currentClipID: Clip.ID?
    private(set) var isOpeningFiles = false
    private(set) var saving: Saving?
    var rejections: [Rejection] = [] { didSet { (offer, throwingAway) = (nil, nil) } }
    /// Whether the rejections are about work of last time, or about files that were just chosen.
    private(set) var isAboutLastTime = false
    /// Clips whose files cannot be used right now. They stay in the list, because a file may come back.
    private(set) var troubles: [Clip.ID: ClipProblem] = [:]
    /// Work of last time, until the user has said whether to carry on with it.
    private(set) var workOfLastTime: EditPlan?
    /// Another copy of the app still has its photos and videos, so it cannot go on here yet.
    private(set) var isLastWorkElsewhere = false
    /// There is some, but it cannot be opened. It stays where it is.
    private(set) var isLastWorkUnreadable = false
    /// Where the next video goes.
    private(set) var folder = URL.moviesDirectory
    /// What the user typed as its name. Nil as long as the suggested one is fine.
    private(set) var typedName: String?
    var isAskingToClose = false
    private(set) var mayClose = false
    let player = PlayerModel()
    let updates: UpdateModel

    /// The tests put one in its place that gets stuck.
    @ObservationIgnored var clipOpener: @Sendable (URL) async throws -> Clip = { try await Clip.open($0) }
    /// How long another copy of the app may take to close before the user hears of it.
    @ObservationIgnored var patienceWithOthers = Duration.seconds(10)
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The tests put one in its place that gets stuck.
    @ObservationIgnored var saver: @Sendable (EditPlan, MovieSaver.Destination, @escaping @Sendable (MovieSaver.Progress) -> Void) async throws -> SavedVideo =
        { try await MovieSaver.save($0, to: $1, progress: $2) }
    /// What the user had decided when the last video was saved, its name included.
    private var saved: (plan: EditPlan, name: String?)?
    /// That video, to tell it from anything else that gets its name later.
    private(set) var savedVideo: SavedVideo?
    @ObservationIgnored private let unfinished: UnfinishedWork?
    @ObservationIgnored private let copies: PhotosCopies?
    /// Whether everything the user has decided would survive closing the app.
    private var isWorkKept = false
    @ObservationIgnored private(set) var isLookingForFiles = false
    @ObservationIgnored private var shouldLookAgain = false

    /// Whether the user has asked the Mac for less motion.
    @ObservationIgnored let reducesMotion: @MainActor () -> Bool
    /// Photos only move by themselves for those who have not. It is decided when a video is begun and can be seen and changed
    /// from then on, so that nothing is ever saved differently from how it was watched.
    private var newLook: Look { Look(hasPhotoMotion: !reducesMotion()) }

    init(updates: UpdateModel = UpdateModel(), unfinished: UnfinishedWork? = nil, copies: PhotosCopies? = nil,
         reducesMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.updates = updates
        self.unfinished = unfinished
        self.copies = copies
        self.reducesMotion = reducesMotion
        switch unfinished?.find(newLook: newLook) {
        case .plan(let plan): workOfLastTime = plan
        case .unreadable: isLastWorkUnreadable = true
        case .nothing, nil: break
        }
        if let unfinished { updates.handOver = unfinished.handOver }
        // Deleting goes by the name of the file, and by then the new version may have written one of its own there.
        updates.isHeldUp = { [weak self] in self?.isMakingRoom == true || self?.isOpeningFiles == true }
        listening.hasFailed = { [weak self] in self?.tellAboutListening(.unreadable) }
        copies?.tidy(whatIsNeeded)
    }

    var clips: [Clip] { session.plan.clips }
    var currentClip: Clip? { currentClipID.flatMap { session.plan[$0] } }
    /// Photos have no parts to pick, so only these are shown one by one.
    var videos: [Clip] { clips.filter { !$0.isPhoto } }
    /// The place of the current clip among the videos.
    var currentIndex: Int? { videos.firstIndex { $0.id == currentClipID } }
    /// The place in the list, counting photos and videos alike.
    func number(of id: Clip.ID) -> Int { (clips.firstIndex { $0.id == id } ?? 0) + 1 }
    var canEdit: Bool { (step == .choose || step == .pick) && !isBusy }
    private var isBusy: Bool { isOpeningFiles || updates.isBusy || isAskingAboutLastTime }
    var isAskingAboutLastTime: Bool { workOfLastTime != nil || isLastWorkUnreadable }
    var canUndo: Bool { step != .save && !isBusy && !isFinishing && session.canUndo }
    var isSaving: Bool { if case .working = saving { true } else { false } }
    private var isFinished: Bool { clips.isEmpty || saved.map { $0.plan == session.plan && $0.name == typedName } == true }
    /// Whether closing now would lose something.
    var wouldLoseWork: Bool { isSaving || (!isFinished && !isWorkKept) }
    var isEverythingChosenKept: Bool { isFinished || isWorkKept }
    /// Something should be kept and cannot be, for example because the app is open twice. Said before it matters.
    var isKeepingWorkImpossible: Bool { unfinished != nil && !isEverythingChosenKept }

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
        let task = Task { () -> (clips: [Clip], turnedDown: [Rejection]) in
            let row = Row()
            var added: [Clip] = [], turnedDown: [Rejection] = []
            // The window for choosing files returns them in whatever order it likes.
            for url in urls.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                do {
                    added.append(try await row.next { try await clipOpener(url) })
                } catch is CancellationError {
                    break
                } catch {
                    turnedDown.append(Rejection(url: url, problem: error as? ClipProblem ?? .unreadable))
                }
                if Task.isCancelled { break }
            }
            return (added, turnedDown)
        }
        openTask = task
        let (added, turnedDown) = await task.value
        openTask = nil
        add(added, turnedDown: turnedDown)
        isOpeningFiles = false
        await tidyCopies()
    }

    private var openTask: Task<(clips: [Clip], turnedDown: [Rejection]), Never>?
    var canStopOpening: Bool { openTask != nil }
    /// What is open already is used.
    func stopOpening() { openTask?.cancel() }

    /// Several, one after the other. If two of them in a row do not answer, the others are not going to either, and nobody waits
    /// for a hundred of them.
    @MainActor private final class Row {
        private var unanswered = 0

        func next<Result>(_ work: @MainActor () async throws -> Result) async throws -> Result {
            guard unanswered < 2 else { throw ClipProblem.notTried }
            do {
                let result = try await work()
                unanswered = 0
                return result
            } catch {
                unanswered = [.noAnswer, .stuck].contains(error as? ClipProblem) ? unanswered + 1 : 0
                throw error
            }
        }
    }

    private func add(_ added: [Clip], turnedDown: [Rejection]) {
        isAboutLastTime = false
        rejections = turnedDown
        guard !added.isEmpty else { return }
        var next = session
        if clips.isEmpty, !next.canUndo { next = EditSession(EditPlan(look: newLook)) }
        next.change { $0.clips += added }
        session = next
        show(.choose)
    }

    // MARK: From the Photos app

    enum PhotosRequest: Identifiable {
        case more, again(Clip)
        var id: UUID? { if case .again(let clip) = self { clip.id } else { nil } }
        var isForMore: Bool { id == nil }
    }
    /// Why the window of the Photos app is open.
    var photosRequest: PhotosRequest?
    /// Why it was open the last time, to do the same once more.
    private var lastRequest = PhotosRequest.more

    /// One other video that nobody goes on with, and that takes up some of the room that was missing just now.
    struct Offer: Sendable {
        let work: UnfinishedWork.Kept
        /// How many copies nothing else needs.
        let count: Int
    }
    /// What the user could throw away to make room. It belongs to the `rejections` that are shown, and goes with them.
    private(set) var offer: Offer?
    /// Until it is known what became of it, which may be long after the user was told that this is open.
    private(set) var isMakingRoom = false
    /// What the user has to know about it. Nil if there is nothing, or once the `rejections` are gone.
    enum ThrowingAway { case failed, open, done }
    private(set) var throwingAway: ThrowingAway? { didSet { if let throwingAway { announce(String(localized: throwingAway.words)) } } }
    /// The unfinished work may be deleted at any moment. What is written there now could go with it, so that waits.
    @ObservationIgnored private var isWorkGoing = false
    @ObservationIgnored private var isWorkWaiting = false

    struct Fetching {
        let count: Int
        var number = 1
        /// Of this one, from 0 to 1.
        var progress = 0.0
        var fraction: Double { (Double(number - 1) + progress) / Double(count) }
    }
    /// What was picked there and is on its way.
    private(set) var fetching: Fetching?
    @ObservationIgnored private var fetchTask: Task<Arrival, Never>?
    private struct Arrival {
        var clips: [Clip] = [], missing: [Rejection] = []
        var offer: Offer?
    }

    /// Nothing if the user has closed the window without picking any.
    func take(_ items: [PhotosItem], for request: PhotosRequest) async {
        guard !items.isEmpty, !updates.isBusy, !isOpeningFiles else { return }
        // There it can be seen how far it is, and stopped.
        if step != .choose { show(.choose) }
        isOpeningFiles = true
        lastRequest = request
        let arrival = await fetch(items)
        switch request {
        case .more: add(arrival.clips, turnedDown: arrival.missing)
        case .again(let clip):
            isAboutLastTime = false
            rejections = arrival.missing
            if let found = arrival.clips.first, let clip = session.plan[clip.id] { tellAbout(exchange(clip, with: found, isChosen: true), at: found.url) }
        }
        if !rejections.isEmpty { offer = arrival.offer }
        // Only now, because until the plan has them nothing else protects those that have arrived.
        (fetchTask, fetching, isOpeningFiles) = (nil, nil, false)
        await tidyCopies()
    }

    /// Finds out why there was no room, as far as it is not this video that takes it. Can be stopped like the rest.
    private func explainRoom(_ arrival: inout Arrival) async {
        func isAboutRoom(_ rejection: Rejection) -> Bool { [.tooMuch, .noRoom].contains(rejection.problem) }
        guard arrival.missing.contains(where: isAboutRoom) else { return }
        // As long as nothing new was chosen, the work that is kept is still that of last time.
        let isNew = clips.isEmpty, offers = Task.isCancelled ? [] : await findOffers(), last = isNew ? offers.first { !$0.work.isSetAside } : nil
        if last != nil, !arrival.clips.isEmpty {
            // That goes now, because something new takes its place.
            for index in arrival.missing.indices where isAboutRoom(arrival.missing[index]) { arrival.missing[index].problem = .roomAgain }
            return
        }
        arrival.offer = last ?? offers.first { $0.work.isSetAside }
        guard isNew, arrival.clips.isEmpty else { return }
        for index in arrival.missing.indices where arrival.missing[index].problem == .tooMuch { arrival.missing[index].problem = .roomTaken }
    }

    /// Everything that is kept and has copies which nothing else needs. If any of it cannot be read, nobody knows whose they are, and
    /// nothing is offered. The same goes if another copy of the app looks after it.
    private func findOffers() async -> [Offer] {
        guard let copies, let unfinished, unfinished.isMine, !isMakingRoom else { return [] }
        let here = session.files
        return await copies.elsewhere {
            guard let all = try? unfinished.all() else { return [] }
            let names = copies.all()
            return all.compactMap { work in
                let others = PhotosCopies.Needed(here: here, work: all.filter { $0.file != work.file }.map(\.text).joined(separator: "\n"))
                let count = names.count { work.text.contains($0) && !others.contains($0) }
                return count > 0 ? Offer(work: work, count: count) : nil
            }
        } ?? []
    }

    /// Throws away what is offered, for good, and nothing else, and lets the user choose once more. If the disk does not answer in
    /// time, it does not happen at all. If it had begun by then, nobody can say, and the user hears what became of it later.
    func makeRoom() async {
        guard let offer, let copies, let unfinished, unfinished.isMine, !isMakingRoom, !updates.isBusy else { return }
        isMakingRoom = true
        defer { isMakingRoom = false }
        isWorkGoing = !offer.work.isSetAside
        let lastWord = UnfinishedWork.LastWord(), isGone = OSAllocatedUnfairLock(initialState: false)
        let isAnswered = await copies.elsewhere { () -> Void in
            let hasWorked = (try? unfinished.throwAway(offer.work, unless: lastWord)) != nil
            isGone.withLock { $0 = hasWorked }
        } != nil
        let isLate = !isAnswered && !lastWord.take()
        if isLate {
            (self.offer, throwingAway) = (nil, .open)
            // One after the other, so this is only done after that.
            await copies.elsewhere(patience: .infinity) {}
        }
        isWorkGoing = false
        if isWorkWaiting {
            isWorkWaiting = false
            keepWork()
        }
        let isDone = isGone.withLock { $0 }
        if isLate {
            // The user may have closed the message, and that one said that either may happen.
            if throwingAway == .open { throwingAway = isDone ? .done : .failed }
        } else if !isDone {
            (self.offer, throwingAway) = (nil, .failed)
        }
        guard isDone else { return }
        await tidyCopies()
        if !isLate { chooseFromPhotosAgain() }
    }

    /// For the same reason as before, unless the clip that it was about is gone.
    func chooseFromPhotosAgain() {
        rejections = []
        if let id = lastRequest.id, session.plan[id] == nil { lastRequest = .more }
        photosRequest = lastRequest
    }

    /// One after the other, so that only one at a time needs room of its own. Each is opened right away, so that this can be stopped
    /// as well.
    private func fetch(_ items: [PhotosItem]) async -> Arrival {
        guard let copies else { return Arrival(missing: items.map { Rejection(name: $0.name, problem: .notHandedOver) }) }
        fetching = Fetching(count: items.count)
        announce(String(localized: "Getting your photos and videos…"))
        let task = Task { () -> Arrival in
            let row = Row()
            var arrival = Arrival()
            for (index, item) in items.enumerated() where !Task.isCancelled {
                fetching?.number = index + 1
                fetching?.progress = 0
                var file: URL?
                do {
                    arrival.clips.append(try await row.next {
                        let copy = try await copies.fetch(item) { progress in
                            Task { @MainActor in
                                guard let fetching = self.fetching, fetching.number == index + 1, progress > fetching.progress else { return }
                                self.fetching?.progress = progress
                            }
                        }
                        file = copy
                        return try await clipOpener(copy)
                    })
                } catch {
                    if let file { await copies.elsewhere { copies.delete(file) } } // of no use, and in the way of the next one
                    if error is CancellationError { break }
                    let problem = error as? ClipProblem ?? .notHandedOver
                    arrival.missing.append(file.map { Rejection(url: $0, problem: problem, isFromPhotos: true) } ?? Rejection(name: item.name, problem: problem))
                }
            }
            await explainRoom(&arrival)
            return arrival
        }
        fetchTask = task
        return await task.value
    }

    /// What has arrived already is used.
    func stopFetching() { fetchTask?.cancel() }

    private func isCopy(_ url: URL) -> Bool { copies?.holds(url) == true }
    func isCopy(_ clip: Clip) -> Bool { isCopy(clip.url) }

    /// Only copies that nobody will need any more. Those of a clip that was removed are still there for Undo. That ends with the
    /// video, or with the app.
    private func tidyCopies() async {
        guard let copies, fetching == nil else { return }
        let made = copies.made, needed = whatIsNeeded
        await copies.elsewhere { copies.tidy(made: made, needed) }
    }

    /// To be asked wherever the disk may take its time.
    private var whatIsNeeded: @Sendable () -> PhotosCopies.Needed? { whatIsNeeded(by: session.files.union(workOfLastTime?.clips.map(\.url) ?? [])) }
    private func whatIsNeeded(by used: Set<URL>) -> @Sendable () -> PhotosCopies.Needed? {
        { [unfinished] in (try? unfinished?.all() ?? []).map { .init(here: used, work: $0.map(\.text).joined(separator: "\n")) } }
    }

    /// Nothing can be undone after this.
    func close() {
        stopFetching()
        guard let copies else { return }
        let needed = whatIsNeeded(by: Set(workOfLastTime?.clips.map(\.url) ?? []))
        copies.atLast { copies.tidy(needed) }
    }

    // MARK: Arranging

    func move(_ clip: Clip, by offset: Int) {
        session.change { $0.move(clip.id, by: offset) }
        sayPlace(of: clip.id)
    }
    func move(_ id: Clip.ID, toPlaceOf other: Clip.ID) {
        guard id != other, session.plan[id] != nil else { return }
        session.change { $0.move(id, toPlaceOf: other) }
        sayPlace(of: id)
    }
    private func sayPlace(of id: Clip.ID) { announce(String(localized: "Now number \(number(of: id)) of \(clips.count)")) }
    func sort(by order: EditPlan.Order) { session.change { $0.sort(by: order) } }
    func isSorted(by order: EditPlan.Order) -> Bool {
        var sorted = session.plan
        sorted.sort(by: order)
        return sorted == session.plan
    }
    func remove(_ clip: Clip) { session.change { $0.clips.removeAll { $0.id == clip.id } } }

    func showLonger(_ photo: Clip, by seconds: Int) {
        session.change { $0[photo.id]?.showLonger(by: seconds) }
        if let photo = session.plan[photo.id] { announce(String(localized: "Shown for \(photo.duration.inWords)")) }
    }

    /// Goes to where the change was made, so the user sees what was undone.
    func undo() {
        guard canUndo else { return }
        let isAboutLook = session.undoesLook, changed = session.undo()
        if isAboutLook {
            if step == .preview { watchAgain() } else { show(.preview) }
            return announce(String(localized: "The change is undone."))
        }
        guard step != .choose else { return }
        if let changed, let video = videos.first(where: { $0.id == changed }) {
            if step == .preview {
                currentClipID = video.id
                show(.pick)
            } else if video.id != currentClipID {
                showClip(video.id)
            } else {
                player.isMuted = video.isMuted
            }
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

    /// Heard at once, or not any more.
    func setMuted(_ isMuted: Bool) {
        changeCurrentClip { $0.isMuted = isMuted }
        player.isMuted = isMuted
        announce(isMuted ? String(localized: "Sound off") : String(localized: "Sound on"))
    }

    func canShift(_ edge: Clip.Edge, of moment: Moment, by seconds: Int) -> Bool {
        player.state == .ready && currentClip?.canShift(edge, of: moment.id, by: seconds) == true
    }

    /// Moves the start or the end of a part, and shows its first or last picture right away.
    func shift(_ edge: Clip.Edge, of moment: Moment, by seconds: Int) {
        guard canShift(edge, of: moment, by: seconds) else { return }
        changeCurrentClip { $0.shift(edge, of: moment.id, by: seconds) }
        guard let clip = currentClip, let moment = clip.moments.first(where: { $0.id == moment.id }) else { return }
        player.look(at: clip.picture(at: edge, of: moment))
        let range = clip.range(of: moment)
        announce(edge == .start ? String(localized: "Starts at \(range.start.words(atLeast: 0))")
                                : String(localized: "Ends at \(range.end.words(atLeast: 0))"))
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
        stopOpeningSong()
        songProblem = nil
        player.stop()
        guard !clips.isEmpty || next == .choose, !videos.isEmpty || next != .pick else { return }
        step = next
        switch next {
        case .choose: Task { await lookForFiles() }
        case .save: break
        case .pick: showClip(currentIndex.map { videos[$0].id } ?? videos[0].id)
        case .preview: player.load(session.plan)
        }
    }

    // MARK: How the video looks

    var look: Look { session.plan.look }

    enum Finishing: Identifiable { case music, look, words; var id: Self { self } }
    /// Which of the sheets for it is open. The menus have to wait for that.
    var finishing: Finishing? { didSet { if finishing != .music { stopOpeningSong() } } }
    var isFinishing: Bool { finishing != nil }

    /// The preview shows it as soon as it is seen again, see `watchAgain`. The title and the background are the user's own
    /// from then on if they have changed, and in any case if they are `decided`.
    func changeLook(decided: Set<EditPlan.Piece> = [], _ body: (inout Look) -> Void) {
        session.change { plan in
            let before = plan.look
            body(&plan.look)
            if plan.look.title != before.title || decided.contains(.title) { plan.decide(.title) }
            if plan.look.backdrop != before.backdrop || decided.contains(.backdrop) { plan.decide(.backdrop) }
        }
    }

    /// Everything for one occasion, or nil to do without. All of it is one change, so a single Undo takes it back.
    func choose(_ template: Template?) {
        session.change { $0.use(template, hasPhotoMotion: !reducesMotion()) }
        announce(template.map { String(localized: "\(String(localized: $0.name)) is chosen.") } ?? String(localized: "No template is chosen."))
    }

    /// After something about the look has changed, or was looked at and left alone. Stays about where it was.
    func watchAgain() {
        guard step == .preview, player.plan != session.plan || player.hasFailed else { return }
        player.load(session.plan, at: player.time)
    }

    // MARK: Music

    /// The user has not chosen this song, and the next template would take it away again.
    var isSongFromTemplate: Bool { music != nil && session.plan.fromTemplate.contains(.music) }

    /// It stays from now on, whatever template comes next.
    func keepSong() {
        guard let music else { return }
        use(music)
        announce(String(localized: "“\(music.name)” stays the music of your video."))
    }

    var music: Music? { session.plan.music }
    /// The last song of the user's own, so that they can come back to it.
    private(set) var ownSong: Music?
    /// The song that is on its way: listened to by the app before it is used, or coming from the internet.
    struct Opening {
        fileprivate let task: Task<Result<Music, SongProblem>, Never>
        /// If it comes from the internet.
        let online: OnlineSong?
        /// Or only to be heard.
        let isForVideo: Bool
        /// How much of it has arrived, from 0 to 1.
        var progress = 0.0
    }
    /// As long as it is still wanted: until another decision about the music, the end of the sheet, or another video.
    private(set) var opening: Opening?
    var isOpeningSong: Bool { opening != nil }
    @ObservationIgnored private var songPanel: NSOpenPanel?
    /// The tests put one in its place that takes long.
    @ObservationIgnored var songOpener: @Sendable (URL) async throws(SongProblem) -> Music = { url throws(SongProblem) in try await Music(at: url) }
    /// Why the song that was chosen just now cannot be used.
    var songProblem: SongProblem? { didSet { missedSong = nil } }
    /// The song from the internet that this is about, and what for, to try again.
    private(set) var missedSong: (song: OnlineSong, isForVideo: Bool)?
    enum OnlineSongs { case unknown, looking, found([OnlineSong]), problem(SongProblem) }
    private(set) var onlineSongs = OnlineSongs.unknown
    let listening = ListeningModel()

    /// Nil for no music.
    func use(_ music: Music?) {
        stopOpeningSong()
        songProblem = nil
        session.change {
            $0.music = music
            $0.decide(.music)
        }
    }

    /// Whatever comes of it now, nobody hears of it.
    func stopOpeningSong() {
        opening?.task.cancel()
        opening = nil
        let panel = songPanel
        songPanel = nil
        panel?.cancel(nil)
    }

    func chooseSong() {
        stopOpeningSong()
        let panel = NSOpenPanel()
        songPanel = panel
        panel.allowedContentTypes = [.audio]
        panel.message = String(localized: "Choose a song.")
        panel.prompt = String(localized: "Choose")
        panel.begin { response in
            guard self.songPanel === panel else { return }
            guard response == .OK, let url = panel.url else { return self.songPanel = nil }
            Task {
                // Even in this moment the user may decide something else.
                guard self.songPanel === panel else { return }
                self.songPanel = nil
                await self.openSong(url)
            }
        }
    }

    /// Whoever has just picked out a song wants it, so it is used at once.
    func openSong(_ url: URL) async {
        guard !updates.isBusy, !clips.isEmpty else { return }
        guard let found = await open(work: { [songOpener] () throws(SongProblem) in try await songOpener(url) }) else { return }
        ownSong = found
        take(found)
    }

    private func take(_ found: Music) {
        if music?.isSame(as: found) == true { session.update(found) }
        use(found)
        announce(String(localized: "“\(found.name)” is the music of your video now."))
        if !isFinishing { watchAgain() }
    }

    /// Nil if nothing came of it, or if nobody wants it any more.
    private func open(_ online: OnlineSong? = nil, isForVideo: Bool = true, work: @escaping @Sendable () async throws(SongProblem) -> Music) async -> Music? {
        stopOpeningSong()
        listening.stop()
        songProblem = nil
        let task = Task { () -> Result<Music, SongProblem> in
            do throws(SongProblem) { return .success(try await work()) } catch { return .failure(error) }
        }
        opening = Opening(task: task, online: online, isForVideo: isForVideo)
        if online != nil { announce(String(localized: "Getting the song…")) }
        let result = await task.value
        // Meanwhile the user may have decided something else, or begun another video.
        guard opening?.task == task else { return nil }
        opening = nil
        do throws(SongProblem) { return try result.get() } catch {
            songProblem = error
            missedSong = online.map { ($0, isForVideo) }
            announce(String(localized: error.message))
            return nil
        }
    }

    // MARK: Songs from the internet

    /// Only for when the user opens the list. What was found once is good until the app is closed.
    func lookForOnlineSongs() async {
        if case .found(let songs) = onlineSongs, !songs.isEmpty { return }
        onlineSongs = .looking
        do throws(SongProblem) {
            let songs = try await OnlineMusic.current.songs()
            if !Task.isCancelled { onlineSongs = .found(songs) }
        } catch {
            guard !Task.isCancelled else { return } // left alone, and asked again next time
            onlineSongs = .problem(error)
            announce(String(localized: error.message))
        }
    }

    private func get(_ song: OnlineSong, isForVideo: Bool) async -> Music? {
        // Those that must stay on this Mac. The work that is kept may be of another copy of the app, or not opened again yet. It is
        // read elsewhere, because the disk may not answer.
        let needed = { @Sendable [weak self, unfinished] in (await self?.songsInUse ?? []) + [try unfinished?.music()] }
        return await open(song, isForVideo: isForVideo) { [weak self] () throws(SongProblem) in
            try await OnlineMusic.current.get(song, needed: needed) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, let opening = self.opening, opening.online == song, progress >= opening.progress + 0.01 else { return }
                    self.opening?.progress = progress
                }
            }
        }
    }

    private var songsInUse: [Music?] { [music, listening.song] }

    func use(_ song: OnlineSong) async {
        guard !updates.isBusy, !clips.isEmpty, let found = await get(song, isForVideo: true) else { return }
        take(found)
    }

    /// Stops it if it is playing already.
    func listen(to song: OnlineSong) async {
        if listening.song?.online == song { return listening.stop() }
        player.pause()
        if let found = await get(song, isForVideo: false) { await listen(to: found) }
    }

    func tryAgain() async {
        guard let missedSong else { return }
        if missedSong.isForVideo { await use(missedSong.song) } else { await listen(to: missedSong.song) }
    }

    /// Another song that is only on its way to be heard would begin later.
    func stopListening() {
        listening.stop()
        if opening?.isForVideo == false { stopOpeningSong() }
    }

    func listen(to song: Music) async {
        if opening?.isForVideo == false { stopOpeningSong() }
        player.pause()
        songProblem = nil
        do { try await listening.toggle(song) } catch { tellAboutListening(error) }
    }

    private func tellAboutListening(_ problem: SongProblem) {
        songProblem = problem
        announce(String(localized: problem.message))
    }

    /// The file may be back in its place, or gone from it. Better to hear of that now than when the video is saved.
    func lookForSong() async {
        func canLook() -> Bool { step == .preview && !isFinishing && !isOpeningSong }
        guard canLook(), let music else { return }
        if case .needsSong = player.state { return watchAgain() }
        do { _ = try await music.file() } catch {
            guard canLook(), self.music == music, player.state == .ready else { return }
            player.load(session.plan, at: player.time)
        }
    }

    /// Only back to what is done already. Going on is what the large button of each screen is for.
    func canGoBack(to earlier: Step) -> Bool {
        isDone(earlier) && !isSaving && !isOpeningFiles && !updates.isBusy && (!hasFileStoppedSaving || earlier == .choose)
    }

    /// Only the list can put that right.
    private var hasFileStoppedSaving: Bool {
        if step == .save, case .failed(let error) = saving { error is ClipProblem } else { false }
    }
    /// That is put right where the music is chosen.
    private var hasSongStoppedSaving: Bool {
        if step == .save, case .failed(let error) = saving { error is SongProblem } else { false }
    }

    func goBack(to earlier: Step) { if canGoBack(to: earlier) { show(earlier) } }

    /// Without any videos there are no parts to pick, so that step has not been done either.
    func isDone(_ other: Step) -> Bool { other < step && (other != .pick || !videos.isEmpty) }

    /// Straight to one video of the list.
    func pickParts(of clip: Clip) {
        guard canEdit, !clip.isPhoto else { return }
        currentClipID = clip.id
        show(.pick)
    }

    func showClip(_ id: Clip.ID) {
        guard var whole = session.plan[id] else { return }
        currentClipID = id
        whole.moments = []
        // The player leaves the sound away, so that it can come back at once.
        let isMuted = whole.isMuted
        whole.isMuted = false
        player.load([whole])
        player.isMuted = isMuted
    }

    func showNeighbor(_ offset: Int) {
        guard let currentIndex, videos.indices.contains(currentIndex + offset) else { return }
        showClip(videos[currentIndex + offset].id)
    }

    func goBackAndChange() {
        show(hasSongStoppedSaving ? .preview : videos.isEmpty || hasFileStoppedSaving ? .choose : .pick)
    }

    /// The last thing that `startNewVideo` has begun, for the tests.
    @ObservationIgnored private(set) var tidying: Task<Void, Never>?

    func startNewVideo() {
        session = EditSession()
        currentClipID = nil
        saving = nil
        folder = .moviesDirectory
        typedName = nil
        ownSong = nil
        tidying = Task { await tidyCopies() }
        show(.choose)
    }

    // MARK: Keeping unfinished work

    private func keepWork() {
        guard let unfinished else { return }
        guard !isWorkGoing else {
            (isWorkWaiting, isWorkKept) = (true, false)
            return
        }
        do {
            unfinished.name = typedName
            if isFinished { try unfinished.forget() } else { try unfinished.keep(session.plan) }
            isWorkKept = true
        } catch {
            isWorkKept = false // so closing asks first
        }
    }

    func carryOn() async {
        guard let plan = workOfLastTime else { return }
        isOpeningFiles = true
        defer { isOpeningFiles = false }
        // The one before an update may still be closing.
        let end = ContinuousClock.now + patienceWithOthers, files = Set(plan.clips.map(\.url))
        isLastWorkElsewhere = false
        while copies?.hold(files) == false {
            guard .now < end else { return isLastWorkElsewhere = true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        workOfLastTime = nil
        typedName = unfinished?.name
        session = EditSession(plan)
        if plan.music?.isOwn == true { ownSong = plan.music }
        isAboutLastTime = true
        rejections = await reopen(plan.clips)
    }

    /// Nothing is thrown away yet: until something new is chosen, the next start asks again.
    func startFresh() {
        workOfLastTime = nil
        isLastWorkElsewhere = false
        isLastWorkUnreadable = false
    }

    /// Files can go, come back, or be changed at any time, also while the app is looking at them. Then it looks once more.
    func lookForFiles() async {
        shouldLookAgain = true
        guard !isLookingForFiles else { return }
        isLookingForFiles = true
        defer { isLookingForFiles = false }
        while shouldLookAgain {
            shouldLookAgain = false
            await lookOnce()
        }
    }

    private func lookOnce() async {
        guard step == .choose, !isOpeningFiles else { return }
        let isSomethingWrong = hasFailed
        let news = await reopen(clips.filter { isSomethingWrong || troubles[$0.id] != nil || !$0.isFileUntouched })
        // Anything else is only marked in the list.
        let changed = news.filter { [.anotherVideo, .anotherPhoto].contains($0.problem) }
        guard !changed.isEmpty else { return }
        isAboutLastTime = true
        rejections += changed
    }

    /// Whether watching or saving went wrong because of a file. Then a quick look at the files is not enough.
    private var hasFailed: Bool {
        if case .failed = player.state { return true }
        if case .failed(let error) = saving { return error is ClipProblem }
        return false
    }

    /// For a file that was moved, or that macOS does not let the app open. Choosing it allows that, and nothing else about
    /// the clip changes.
    func chooseAgain(_ clip: Clip) {
        // It came from the Photos app, and nobody has ever seen its file.
        guard !isCopy(clip) else { return photosRequest = .again(clip) }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [clip.isPhoto ? .image : .movie]
        panel.message = String(localized: "Choose “\(clip.url.friendlyName)” again.")
        panel.prompt = String(localized: "Choose")
        panel.directoryURL = clip.url.deletingLastPathComponent()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await self.use(url, for: clip.id) }
        }
    }

    func use(_ url: URL, for id: Clip.ID) async {
        guard !updates.isBusy, session.plan[id] != nil else { return }
        isOpeningFiles = true
        await reopenChosen(url, for: id)
        isOpeningFiles = false
        await tidyCopies()
    }

    private func reopenChosen(_ url: URL, for id: Clip.ID) async {
        guard let clip = session.plan[id] else { return }
        tellAbout(await reopen(clip, at: url, isChosen: true), at: url)
    }

    private func tellAbout(_ problem: ClipProblem?, at url: URL) {
        isAboutLastTime = problem == .anotherVideo
        rejections = problem.map { [Rejection(url: url, problem: $0, isFromPhotos: isCopy(url))] } ?? []
    }

    /// Returns what the user should know about and has not been told yet.
    private func reopen(_ clips: [Clip]) async -> [Rejection] {
        let row = Row()
        var news: [Rejection] = []
        for clip in clips {
            guard let problem = await reopen(clip, at: clip.url, isChosen: false, in: row), troubles[clip.id] != problem else { continue }
            // Another video is already in use, as a whole.
            if problem != .anotherVideo { troubles[clip.id] = problem }
            news.append(Rejection(url: clip.url, problem: problem, isFromPhotos: isCopy(clip)))
        }
        return news
    }

    private func reopen(_ clip: Clip, at url: URL, isChosen: Bool, in row: Row = Row()) async -> ClipProblem? {
        do {
            return exchange(clip, with: try await row.next { try await clipOpener(url) }, isChosen: isChosen)
        } catch { return isChosen || isStillUsed(clip) ? error as? ClipProblem ?? .unreadable : nil }
    }

    private func exchange(_ clip: Clip, with found: Clip, isChosen: Bool) -> ClipProblem? {
        guard isChosen || isStillUsed(clip) else { return nil }
        guard found.isPhoto == clip.isPhoto else { return .unsupported }
        let isAnother = clip.isAnother(than: found)
        if isAnother, clip.isPhoto, !isChosen { return .anotherPhoto }
        troubles[clip.id] = nil
        session.update(clip.id, with: found)
        return isAnother && !clip.isPhoto ? .anotherVideo : nil
    }

    /// Opening a file takes a while, and the user may have chosen another one for the clip by then.
    private func isStillUsed(_ clip: Clip) -> Bool {
        session.plan[clip.id].map { $0.media == clip.media && $0.file == clip.file } == true
    }

    // MARK: Saving

    /// Where a video saved now would go, and under which name.
    var destination: MovieSaver.Destination {
        plannedDestination.firstFree
    }

    private var plannedDestination: MovieSaver.Destination {
        .init(folder: folder, name: typedName.flatMap(MovieSaver.Destination.cleanName) ?? suggestedName)
    }

    var suggestedName: String { Self.videoName(on: .now, in: .current) }

    /// The name as it is typed, which may be empty or hold something no file name can. `destination` shows what becomes of it.
    var name: String {
        get { typedName ?? suggestedName }
        set {
            typedName = newValue == suggestedName ? nil : newValue
            keepWork()
        }
    }

    /// Looks for a free name once more at the very end, in case the one shown is taken by then.
    func save() { save(to: plannedDestination) }

    /// Asks for a folder only. A save window with a name field would offer to replace files.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.message = String(localized: "Choose the folder for your video.")
        panel.prompt = String(localized: "Use This Folder")
        panel.begin { response in
            if response == .OK, let folder = panel.url { self.use(folder: folder) }
        }
    }

    /// Saves nothing yet. The user first sees where the video would go.
    func use(folder: URL) { self.folder = folder }

    /// The day as the user's own clock shows it.
    static func videoName(on date: Date, in zone: TimeZone) -> String {
        String(localized: "My Video") + " " + date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
    }

    func save(to destination: MovieSaver.Destination) {
        guard !isSaving else { return }
        saving = .working(MovieSaver.Progress())
        show(.save)
        let plan = session.plan, name = typedName
        saveTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                 reason: "Saving a video")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            // In the order it happened, and never into a later save. Only the newest counts.
            let (news, tell) = AsyncStream.makeStream(of: MovieSaver.Progress.self, bufferingPolicy: .bufferingNewest(1))
            let listening = Task { for await progress in news where !Task.isCancelled { show(progress) } }
            defer { listening.cancel() }
            do {
                let video = try await saver(plan, destination) { tell.yield($0) }
                savedVideo = video
                saved = (plan, name)
                keepWork()
                saving = .done(video.url)
                announce(String(localized: "Your video is ready!"))
            } catch is CancellationError {
                saving = nil
                show(.preview)
            } catch {
                if error as? SaveProblem == .unsafeFolder { folder = .moviesDirectory }
                saving = .failed(error)
                announce(String(localized: "Your video could not be saved."))
            }
        }
    }

    /// Before anything is done with the saved video: is it still the one that was saved? If not, what the user had decided
    /// is unfinished again, so that it can be saved once more.
    func isSavedVideoThere() -> Bool {
        guard case .done(let url) = saving else { return false }
        if savedVideo?.isThere == true { return true }
        saved = nil
        keepWork()
        saving = .gone(url)
        announce(String(localized: "The video is no longer where it was saved."))
        return false
    }

    private func show(_ progress: MovieSaver.Progress) {
        guard case .working(let before) = saving else { return }
        saving = .working(progress)
        if let news = Self.news(in: progress, after: before) { announce(String(localized: news)) }
    }

    /// What VoiceOver says when this follows that.
    static func news(in progress: MovieSaver.Progress, after before: MovieSaver.Progress) -> LocalizedStringResource? {
        // A second try can be over before anyone hears of it. Then only the end is news.
        if progress.hasStartedAgain, !before.hasStartedAgain, progress.fraction != nil { return startedAgain }
        guard let fraction = progress.fraction else { return before.fraction == nil ? nil : finishing }
        return Milestone(reached: fraction, after: before.fraction ?? 1)?.text
    }

    static let finishing: LocalizedStringResource = "Finishing your video…"

    static let startedAgain: LocalizedStringResource =
        "Saving had stopped moving, so it has started again from the beginning. You do not need to do anything."

    /// Said along the way, so that nobody has to guess whether anything is still happening.
    enum Milestone: Double, CaseIterable {
        case quarter = 0.25, half = 0.5, threeQuarters = 0.75, almostAll = 0.97

        /// The one that has just been passed.
        init?(reached fraction: Double, after before: Double) {
            guard let last = Self.allCases.last(where: { fraction >= $0.rawValue }), before < last.rawValue else { return nil }
            self = last
        }

        var text: LocalizedStringResource {
            switch self {
            case .quarter: "A quarter is done."
            case .half: "Half of it is done."
            case .threeQuarters: "Three quarters are done."
            case .almostAll: "Almost done…"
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
    /// A folder's name the way Finder shows it.
    var folderName: String { FileManager.default.displayName(atPath: path) }
}
