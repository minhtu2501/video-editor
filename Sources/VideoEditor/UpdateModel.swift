import AppKit
import EditorCore
import Observation
import SwiftUI

/// Looks for a newer version once a day and installs it when the user says so.
@MainActor @Observable
final class UpdateModel {
    private enum State { case nothing, offered(AppRelease), working, failed(AppRelease, UpdateProblem), installed }

    private var state = State.nothing
    private let updater: AppUpdater?
    private let defaults: UserDefaults
    private let relaunch: @MainActor (URL) async throws -> AppUpdater.Stop
    private let quit: @MainActor () -> Void
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Comes just before the new version is opened, which then finds everything as this one left it.
    @ObservationIgnored var handOver: @MainActor () -> Void = {}

    var isOffering: Bool { if case .offered = state { true } else { false } }
    var isWorking: Bool { if case .working = state { true } else { false } }
    var problem: UpdateProblem? { if case .failed(_, let problem) = state { problem } else { nil } }
    /// Nothing new can be started, because this version is about to go away.
    var isBusy: Bool { if case .installed = state { true } else { isWorking } }

    init(updater: AppUpdater? = AppUpdater(), defaults: UserDefaults = .standard,
         relaunch: @escaping @MainActor (URL) async throws -> AppUpdater.Stop = UpdateModel.open, quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        self.updater = updater
        self.defaults = defaults
        self.relaunch = relaunch
        self.quit = quit
    }

    /// Never complains: without a network, or when something is wrong at GitHub, there is just nothing new.
    func check(at now: Date) async {
        guard let updater else { return }
        let key = "lastUpdateCheck"
        if let last = defaults.object(forKey: key) as? Date, (0..<24 * 3600).contains(now.timeIntervalSince(last)) { return }
        do {
            if let release = try await updater.newerRelease() {
                state = .offered(release)
                announce(String(localized: "There is a new version of the app"))
            }
        } catch is URLError {
            return // GitHub was not reached, so the next start may try again
        } catch {}
        defaults.set(now, forKey: key)
    }

    func later() { state = .nothing }

    func update() async {
        let release: AppRelease
        switch state {
        case .offered(let offered), .failed(let offered, _): release = offered
        default: return
        }
        guard let updater else { return }
        state = .working
        announce(String(localized: "Updating the app…"))
        let task = Task {
            do {
                try await updater.install(release) { app in
                    handOver()
                    return try await relaunch(app)
                }
                state = .installed
                quit()
            } catch {
                state = .failed(release, error as? UpdateProblem ?? .exchange)
                announce(String(localized: "The app could not be updated"))
            }
        }
        work = task
        await task.value
    }

    /// For quitting in the middle of an update: leaves nothing half done.
    func stop() async {
        work?.cancel()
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
        if updates.isOffering || updates.problem != nil {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(updates.isOffering ? "There is a new version of the app" : "The app could not be updated").font(.bigHeading)
                    Text(explanation).font(.bigBody).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if updates.isOffering || updates.problem == .download {
                    Button(updates.isOffering ? "Update" : "Try Again") { Task { await updates.update() } }
                }
                Button("Later") { updates.later() }
            }
            .buttonStyle(.big())
            .padding(20)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.25)))
            .padding(.horizontal, 28).padding(.bottom, 20)
        }
    }

    private var explanation: LocalizedStringKey {
        switch updates.problem {
        case nil: "Updating takes a moment, then the app opens again. Your photos and videos are not changed."
        case .download: "Nothing has changed, and you can keep using the app. Check the internet connection, then try again."
        case .wrongFile, .exchange, .launch: "Nothing has changed, and you can keep using the app. Please try again another day."
        case .notRestored(let place): "The update did not finish. Please ask someone to install the app again. The earlier version is kept in “\(place.path)”."
        }
    }
}

struct UpdateProgress: View {
    var body: some View {
        VStack(spacing: 20) {
            ProgressView().controlSize(.large)
            Text("Updating the app…").font(.bigTitle)
            Text("Please leave this window open. The app opens again when it is done.").font(.bigBody)
        }
        .multilineTextAlignment(.center)
        .padding(40)
    }
}
