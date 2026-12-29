import SwiftUI

@main
enum Main {
    static func main() {
        // The app always speaks Vietnamese, whatever language the Mac uses. For testing in English,
        // launch it with `-AppleLanguages "(en)"`. Tab reaches every button without any system setting.
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if arguments["AppleLanguages"] == nil { arguments["AppleLanguages"] = ["vi"] }
        arguments["AppleKeyboardUIMode"] = 2
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        VideoEditorApp.main()
    }
}

struct VideoEditorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("My Video", id: "main") {
            ContentView()
                .environment(model)
                .environment(\.locale, .app)
                .frame(minWidth: 1000, minHeight: 700)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1200, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Videos…") { model.chooseVideos() }
                    .keyboardShortcut("o")
                    .disabled(!model.canEdit)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Finished Video") { model.save() }
                    .keyboardShortcut("s")
                    .disabled(model.step != .preview || model.player.state != .ready)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }
                    .keyboardShortcut("z")
                    .disabled(!model.canUndo)
            }
            CommandGroup(replacing: .help) {}
        }
    }
}

/// Closing the window or quitting would lose the user's choices, so it asks first.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidBecomeActive(_ notification: Notification) {
        // The red button asks the same question as Quit, before the window disappears.
        for window in NSApp.windows {
            guard let button = window.standardWindowButton(.closeButton), !(window is NSPanel) else { continue }
            button.target = NSApp
            button.action = #selector(NSApplication.terminate(_:))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.hasUnsavedWork else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = model.isSaving
            ? String(localized: "Your video is still being saved.")
            : String(localized: "Your video is not saved yet.")
        alert.informativeText = String(localized: "If you close now, the parts you chose will be lost. Your original videos stay safe.")
        alert.addButton(withTitle: String(localized: "Keep Working"))
        alert.addButton(withTitle: String(localized: "Close Anyway"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await model.stopSaving()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension Locale {
    /// The language the app speaks, which can differ from the Mac's.
    static let app = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "vi")
}
