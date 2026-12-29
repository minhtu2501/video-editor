import AppKit
import EditorCore
import Observation

/// Looks for a newer version once a day and installs it when the user says so.
@MainActor @Observable
final class UpdateModel {
    private enum State { case nothing, offered(AppRelease), working, failed(AppRelease), installed }

    private var state = State.nothing
    private let updater: AppUpdater?
    private let defaults: UserDefaults
    private let relaunch: @MainActor (URL) -> Void
    @ObservationIgnored private var work: Task<Void, Never>?

    var isOffering: Bool { if case .offered = state { true } else { false } }
    var isWorking: Bool { if case .working = state { true } else { false } }
    var hasFailed: Bool { if case .failed = state { true } else { false } }
    var isInstalled: Bool { if case .installed = state { true } else { false } }
    /// Nothing new can be started, because this version is about to go away.
    var isBusy: Bool { isWorking || isInstalled }

    init(updater: AppUpdater? = AppUpdater(), defaults: UserDefaults = .standard, relaunch: @escaping @MainActor (URL) -> Void = UpdateModel.open) {
        self.updater = updater
        self.defaults = defaults
        self.relaunch = relaunch
    }

    /// Never complains: without a network, or when something is wrong at GitHub, there is just nothing new.
    func check(at now: Date) async {
        guard let updater else { return }
        let key = "lastUpdateCheck"
        if let last = defaults.object(forKey: key) as? Date, (0..<24 * 3600).contains(now.timeIntervalSince(last)) { return }
        do {
            if let release = try await updater.newerRelease() { state = .offered(release) }
        } catch is URLError {
            return // GitHub was not reached, so the next start may try again
        } catch {}
        defaults.set(now, forKey: key)
    }

    func later() { state = .nothing }

    func update() async {
        let release: AppRelease
        switch state {
        case .offered(let offered), .failed(let offered): release = offered
        default: return
        }
        guard let updater else { return }
        state = .working
        let task = Task {
            do {
                try await updater.install(release)
                state = .installed
                relaunch(updater.app)
            } catch {
                state = .failed(release)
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

    private static func open(_ app: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            // If it does not open, the message on screen says what to do.
            if error == nil { Task { @MainActor in NSApp.terminate(nil) } }
        }
    }
}
