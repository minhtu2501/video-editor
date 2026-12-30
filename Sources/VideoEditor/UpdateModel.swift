import AppKit
import EditorCore
import Observation
import SwiftUI

/// Looks for a newer version at every start and installs it when the user says so.
@MainActor @Observable
final class UpdateModel {
    private enum State { case nothing, offered(AppRelease), working, failed(AppRelease, UpdateProblem), installed }

    private var state = State.nothing
    private let updater: AppUpdater?
    private let relaunch: @MainActor (URL) async throws -> AppUpdater.Stop
    private let quit: @MainActor () -> Void
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var hasAsked = false
    /// The new version is open, so there is no way back any more.
    private var isNewVersionOpen = false
    var canStop: Bool { isWorking && !isNewVersionOpen }
    /// Comes just before the new version is opened, which then finds everything as this one left it.
    @ObservationIgnored var handOver: @MainActor () -> Void = {}
    /// Whether something is still under way that would reach into what the new version takes over. Until that is done there is no update.
    @ObservationIgnored var isHeldUp: @MainActor () -> Bool = { false }

    var isOffering: Bool { if case .offered = state { true } else { false } }
    var isWorking: Bool { if case .working = state { true } else { false } }
    var problem: UpdateProblem? { if case .failed(_, let problem) = state { problem } else { nil } }
    /// Nothing new can be started, because this version is about to go away.
    var isBusy: Bool { if case .installed = state { true } else { isWorking } }

    init(updater: AppUpdater? = AppUpdater(),
         relaunch: @escaping @MainActor (URL) async throws -> AppUpdater.Stop = UpdateModel.open, quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        self.updater = updater
        self.relaunch = relaunch
        self.quit = quit
    }

    /// Once at every start, without remembering an earlier answer: a release may come out an hour after it. But only once,
    /// so that "Later" holds until the next start. Never complains: without a network, or when something is wrong at GitHub,
    /// there is just nothing new.
    func check() async {
        guard !hasAsked else { return }
        hasAsked = true
        guard let release = try? await updater?.newerRelease() else { return }
        state = .offered(release)
        announce(String(localized: "There is a new version of the app"))
    }

    func later() { state = .nothing }

    func update() async {
        let release: AppRelease
        switch state {
        case .offered(let offered), .failed(let offered, _): release = offered
        default: return
        }
        guard let updater, !isHeldUp() else { return }
        state = .working
        announce(String(localized: "Updating the app…"))
        let task = Task {
            do {
                try await updater.install(release) { app in
                    guard !isHeldUp() else { throw UpdateProblem.launch } // nothing begins during an update, but this must never go wrong
                    handOver()
                    let stop = try await relaunch(app)
                    isNewVersionOpen = true
                    return stop
                }
                state = .installed
                quit()
            } catch {
                let problem = error as? UpdateProblem ?? .exchange
                isNewVersionOpen = false
                // Stopped by the user, who can still change their mind. Anything else that went wrong needs to be told.
                if Task.isCancelled, error is CancellationError || problem == .launch { return state = .offered(release) }
                state = .failed(release, problem)
                announce(String(localized: "The app could not be updated"))
            }
        }
        work = task
        await task.value
    }

    /// For stopping an update, or quitting in the middle of it: leaves nothing half done. Once the new version is open, this
    /// only waits for the end.
    func stop() async {
        if !isNewVersionOpen { work?.cancel() }
        await work?.value
    }

    /// Returns once the app is open, and has stayed open for a moment. Leaves nothing running otherwise.
    private static func open(_ app: URL) async throws -> AppUpdater.Stop {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let opened = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        do {
            let limit = ContinuousClock.now + .seconds(60)
            while !opened.isFinishedLaunching, !opened.isTerminated, .now < limit { try await Task.sleep(for: .milliseconds(100)) }
            if opened.isFinishedLaunching { try await Task.sleep(for: .seconds(2)) }
            guard opened.isFinishedLaunching, !opened.isTerminated else { throw UpdateProblem.launch }
            return { opened.forceTerminate() }
        } catch {
            opened.forceTerminate()
            throw error
        }
    }
}

/// Waits below the start screen until the user cares about it. Once work on a video has begun it is out of the way.
struct UpdateOffer: View {
    let updates: UpdateModel

    var body: some View {
        if !updates.isHeldUp(), updates.isOffering || updates.problem != nil {
            let isProblem = updates.problem != nil
            HStack(spacing: 20) {
                Image(systemName: isProblem ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                    .textStyle(.title)
                    .foregroundStyle((isProblem ? Palette.warningInk : Palette.quietInk).color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(isProblem ? "The app could not be updated" : "There is a new version of the app").textStyle(.heading).fixedSize(horizontal: false, vertical: true)
                    Text(explanation).textStyle(.body).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                VStack(spacing: 8) {
                    if case .notRestored(let place) = updates.problem {
                        Button("Show the Earlier Version in Finder") { NSWorkspace.shared.activateFileViewerSelecting([place]) }
                    } else if !isProblem || updates.problem == .download {
                        Button(isProblem ? "Try Again" : "Update") { Task { await updates.update() } }
                            .buttonStyle(.big(.primary, fillsWidth: true))
                    }
                    Button("Later") { updates.later() }
                }
                .buttonStyle(.big(fillsWidth: true))
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(20)
            .foregroundStyle((isProblem ? Palette.warningInk : Palette.ink).color)
            .background((isProblem ? Palette.warning : Palette.surface).color, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder((isProblem ? Palette.warningEdge : Palette.quietEdge).color))
            .frame(maxWidth: 1040)
        }
    }

    private var explanation: LocalizedStringKey {
        switch updates.problem {
        case nil: "Updating takes a moment, then the app opens again. Your photos and videos are not changed."
        case .download: "Nothing has changed, and you can keep using the app. Check the internet connection, then try again."
        case .wrongFile, .exchange, .launch: "Nothing has changed, and you can keep using the app. Please try again another day."
        case .notRestored: "The update did not finish. Please ask someone to install the app again. Your earlier version is not lost."
        }
    }
}

struct UpdateProgress: View {
    let updates: UpdateModel
    @State private var isStopping = false

    var body: some View {
        VStack(spacing: 20) {
            ProgressView().controlSize(.large)
            Text("Updating the app…").textStyle(.title)
            Text("Please leave this window open. The app opens again when it is done.").textStyle(.body)
            Button("Stop Updating") {
                isStopping = true
                Task { await updates.stop() }
            }
            .buttonStyle(.big())
            .disabled(isStopping || !updates.canStop)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(40)
    }
}
