import AppKit
import EditorCore
import Observation
import SwiftUI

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
        case .offered(let offered), .failed(let offered): release = offered
        default: return
        }
        guard let updater else { return }
        state = .working
        announce(String(localized: "Updating the app…"))
        let task = Task {
            do {
                try await updater.install(release)
                state = .installed
                relaunch(updater.app)
            } catch {
                state = .failed(release)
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

    private static func open(_ app: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            // If it does not open, the message on screen says what to do.
            if error == nil { Task { @MainActor in NSApp.terminate(nil) } }
        }
    }
}

/// Waits below the start screen until the user cares about it. Once work on a video has begun it is out of the way.
struct UpdateOffer: View {
    let updates: UpdateModel

    var body: some View {
        if updates.isOffering || updates.hasFailed {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(updates.hasFailed ? "The app could not be updated" : "There is a new version of the app").font(.bigHeading)
                    Text(updates.hasFailed ? "Nothing has changed, and you can keep using the app. Check the internet connection, then try again."
                         : "Updating takes a moment, then the app opens again. Your photos and videos are not changed.")
                        .font(.bigBody)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button(updates.hasFailed ? "Try Again" : "Update") { Task { await updates.update() } }
                Button("Later") { updates.later() }
            }
            .buttonStyle(.big())
            .padding(20)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.25)))
            .padding(.horizontal, 28).padding(.bottom, 20)
        }
    }
}

struct UpdateProgress: View {
    let updates: UpdateModel

    var body: some View {
        VStack(spacing: 20) {
            if updates.isWorking { ProgressView().controlSize(.large) }
            Text(updates.isWorking ? "Updating the app…" : "The app is updated").font(.bigTitle)
            Text(updates.isWorking ? "Please leave this window open. The app opens again when it is done."
                 : "If it does not open again by itself, close it and open it once more.").font(.bigBody)
        }
        .multilineTextAlignment(.center)
        .padding(40)
    }
}
