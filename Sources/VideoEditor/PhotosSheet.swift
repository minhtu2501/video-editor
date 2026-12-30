import EditorCore
import PhotosUI
import SwiftUI

/// The window of the Photos app for picking photos and videos. macOS runs it by itself, outside of this app, and only hands over
/// what the user has picked. So the app never sees anything else, and nobody is asked for permission.
struct PhotosSheet: View {
    @Environment(AppModel.self) private var model
    let request: AppModel.PhotosRequest
    /// How large the window behind it is.
    let room: CGSize

    var body: some View {
        VStack(spacing: 0) {
            Text(request.isForMore ? "Click each photo and video you want. When you have them all, press Add." : "Click the right one, then press Add.")
                .textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 12)
            Picker(request: request) { items in
                model.photosRequest = nil
                // Let the sheet go away first.
                Task { await model.take(items, for: request) }
            }
            Divider()
            // The other window has such a button of its own. But should it ever not come up, there must be a way out.
            BottomBar { Button("Close Without Choosing") { model.photosRequest = nil }.buttonStyle(.big()).keyboardShortcut(.cancelAction) }
        }
        .frame(width: max(860, min(room.width - 60, 1100)), height: max(480, min(room.height - 40, 760)))
        .foregroundStyle(Palette.ink.color)
        .background(Palette.canvas.color)
    }

    private struct Picker: NSViewControllerRepresentable {
        let request: AppModel.PhotosRequest
        let done: @MainActor ([PhotosItem]) -> Void

        func makeNSViewController(context: Context) -> PHPickerViewController {
            // Without a library, so that nobody can ask for more about what was picked.
            var wishes = PHPickerConfiguration()
            // As it was taken. The app itself turns every kind of picture into what the video needs, and only once.
            wishes.preferredAssetRepresentationMode = .current
            wishes.selection = .ordered
            switch request {
            case .more:
                wishes.filter = .any(of: [.images, .videos])
                wishes.selectionLimit = 0
            case .again(let clip):
                wishes.filter = clip.isPhoto ? .images : .videos
                wishes.selectionLimit = 1
            }
            let picker = PHPickerViewController(configuration: wishes)
            picker.delegate = context.coordinator
            return picker
        }

        func updateNSViewController(_ picker: PHPickerViewController, context: Context) {}
        func makeCoordinator() -> Listener { Listener(done: done) }

        @MainActor final class Listener: NSObject, PHPickerViewControllerDelegate {
            let done: @MainActor ([PhotosItem]) -> Void
            init(done: @escaping @MainActor ([PhotosItem]) -> Void) { self.done = done }
            func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) { done(results.map { PhotosItem($0.itemProvider) }) }
        }
    }
}

/// While they are on their way. What is only stored online takes as long as the internet needs for it.
struct FetchingView: View {
    @Environment(AppModel.self) private var model
    let fetching: AppModel.Fetching

    var body: some View {
        VStack(spacing: 18) {
            Text("Getting your photos and videos…").textStyle(.title)
            ProgressView(value: fetching.fraction).controlSize(.large).frame(maxWidth: 520)
                .accessibilityLabel("Getting your photos and videos…")
            Text("Number \(fetching.number) of \(fetching.count)").textStyle(.heading)
            Text("Some of them may only be stored in iCloud. Then they come from the internet first, which can take a while.").textStyle(.body)
            Button("Stop") { model.stopFetching() }.buttonStyle(.big())
            if fetching.number > 1 { Text("What is here already stays.").textStyle(.body) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 680)
        .padding(28)
    }
}
