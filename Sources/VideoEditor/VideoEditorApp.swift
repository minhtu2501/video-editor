import EditorCore
import SwiftUI

@main
enum Main {
    static func main() {
        // The app always speaks Vietnamese, whatever language the Mac uses. For testing in English,
        // launch it with `-AppleLanguages "(en)"`.
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if arguments["AppleLanguages"] == nil { arguments["AppleLanguages"] = ["vi"] }
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        VideoEditorApp.main()
    }
}

struct VideoEditorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel(unfinished: .standard, copies: .standard)
    @State private var textScale = TextScale.current

    var body: some Scene {
        Window("My Video", id: "main") {
            ContentView()
                .environment(model)
                .environment(\.locale, .app)
                .environment(\.textScale, textScale)
                // Fits a 13-inch Mac set to its largest text, which leaves about 1024 x 600.
                .frame(minWidth: 1000, minHeight: 540)
                .onAppear {
                    delegate.model = model
                    DispatchQueue.main.async { delegate.windowAppeared() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    textScale = TextScale.current // may have been changed meanwhile
                    Task {
                        await model.lookForFiles()
                        await model.lookForSong()
                    }
                }
                .task { await model.updates.check() }
        }
        .defaultSize(width: 1200, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Photos and Videos…") { model.chooseFiles() }
                    .keyboardShortcut("o")
                    .disabled(!model.canEdit)
                Button("Choose from the Photos App…") { model.photosRequest = .more }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(!model.canEdit)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Finished Video") { model.save() }
                    .keyboardShortcut("s")
                    .disabled(model.step != .preview || model.player.state != .ready || model.isFinishing)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }
                    .keyboardShortcut("z")
                    .disabled(!model.canUndo)
            }
            // The same as the buttons, wherever the keyboard is at the moment.
            CommandMenu("Video") {
                Button("Play or Pause") { model.player.togglePlaying() }
                    .keyboardShortcut("p")
                    .disabled(![.pick, .preview].contains(model.step) || model.player.state != .ready || model.isFinishing)
                Button("Keep From Here") { model.keepFromHere() }
                    .keyboardShortcut("k")
                    .disabled(model.step != .pick || !model.canKeepFromHere)
                Button("Stop Keeping Here") { model.stopKeepingHere() }
                    .keyboardShortcut("l")
                    .disabled(model.step != .pick || !model.canStopKeepingHere)
            }
            CommandGroup(replacing: .help) {}
        }
    }
}

/// Closing the window or quitting asks first when it would lose something.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    private var window: NSWindow? {
        NSApp.windows.first { !($0 is NSPanel) && $0.styleMask.contains(.closable) }
    }

    /// The red button asks the same question as Quit, before the window disappears.
    func windowAppeared() {
        let button = window?.standardWindowButton(.closeButton)
        button?.target = NSApp
        button?.action = #selector(NSApplication.terminate(_:))
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let updates = model?.updates, updates.isWorking {
            Task {
                await updates.stop()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        guard let model, model.wouldLoseWork, !model.mayClose else { return .terminateNow }
        model.isAskingToClose = true
        window?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { model?.close() }
}

extension Locale {
    /// The language the app speaks, which can differ from the Mac's.
    static let app = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "vi")
}
