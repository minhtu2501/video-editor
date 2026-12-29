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
        _ = KeyboardFriendlyApplication.shared // becomes the one shared application
        VideoEditorApp.main()
    }
}

/// Lets Tab reach every button without the user having to find a setting for it.
final class KeyboardFriendlyApplication: NSApplication {
    override var isFullKeyboardAccessEnabled: Bool { true }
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
                .onAppear {
                    delegate.model = model
                    DispatchQueue.main.async { delegate.windowAppeared() }
                }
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
        guard let model, model.hasUnsavedWork, !model.mayClose else { return .terminateNow }
        model.isAskingToClose = true
        window?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }
}

extension Locale {
    /// The language the app speaks, which can differ from the Mac's.
    static let app = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "vi")
}
