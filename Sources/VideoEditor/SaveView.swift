import EditorCore
import SwiftUI

struct SaveView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 26) {
            switch model.saving {
            case .working(let fraction): working(fraction)
            case .done(let url): done(url)
            case .failed(let error): failed(error)
            case nil: EmptyView()
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 760)
        .padding(40)
    }

    @ViewBuilder private func working(_ fraction: Double) -> some View {
        Text("Saving your video…").font(.bigTitle)
        ProgressView(value: fraction)
            .controlSize(.large)
            .frame(width: 520)
            .accessibilityLabel("Saving your video…")
        Text("You can leave this window open and come back later.").font(.bigBody)
        Button("Stop Saving") { Task { await model.stopSaving() } }.buttonStyle(.big())
    }

    @ViewBuilder private func done(_ url: URL) -> some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 72))
            .foregroundStyle(Color(red: 0.08, green: 0.55, blue: 0.27))
            .accessibilityHidden(true)
        Text("Your video is ready!").font(.bigTitle)
        Text("It is saved in the folder “\(url.deletingLastPathComponent().folderName)” with the name “\(url.friendlyName)”.").font(.bigBody)
        HStack(spacing: 12) {
            Button { NSWorkspace.shared.open(url) } label: { Label("Watch Video", systemImage: "play.fill") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Label("Show in Finder", systemImage: "folder") }
                .buttonStyle(.big())
        }
        HStack(spacing: 12) {
            Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                .buttonStyle(.big())
            Button { model.startNewVideo() } label: { Label("Make Another Video", systemImage: "plus") }
                .buttonStyle(.big())
        }
    }

    @ViewBuilder private func failed(_ error: any Error) -> some View {
        Text("Your video could not be saved.").font(.bigTitle)
        Text(reason(for: error)).font(.bigBody)
        Text("Everything you chose is still here.").font(.bigBody)
        // Trying again is a new decision about where the video goes, so it looks the same as the first one.
        SavePlace()
        HStack(spacing: 12) {
            Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                .buttonStyle(.big())
            Button { model.save() } label: { Label("Save Finished Video", systemImage: "square.and.arrow.down") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
        }
    }

    private func reason(for error: any Error) -> LocalizedStringKey {
        switch error {
        case SaveProblem.unsafeFolder:
            "The video cannot be saved straight to this place, for example a USB stick. Save it in Movies first, then copy it over."
        case SaveProblem.noSpace:
            "There is not enough free space. Empty the Trash or choose another folder."
        case ClipProblem.missing:
            "One of your photos or videos is no longer where it was. Put it back, or go back and remove it."
        case ClipProblem.noAccess:
            "This Mac does not let the app open one of your photos or videos. Go back to the list to choose it again."
        case ClipProblem.anotherVideo, ClipProblem.anotherPhoto:
            "One of your photos or videos is not the same as before. Go back to the list to see which one."
        case ClipProblem.notOnThisMac:
            "One of your photos or videos is still stored online. Go back to the list to see which one, and how to get it onto this Mac."
        default:
            "Something went wrong while saving. Please try again."
        }
    }
}
