import AppKit
import EditorCore
import SwiftUI

struct SaveView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompact) private var isCompact
    @State private var isAskingToStartNew = false

    var body: some View {
        Fitting {
            VStack(spacing: 22) {
                switch model.saving {
                case .working(let fraction): working(fraction)
                case .done(let url): done(url)
                case .failed(let error): failed(error)
                case nil: EmptyView()
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true) // the picture has a height of its own as well
            .frame(maxWidth: 820)
            .padding(.horizontal, 40).padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func working(_ fraction: Double) -> some View {
        Text("Saving your video…").textStyle(.title)
        ProgressView(value: fraction)
            .controlSize(.large)
            .frame(maxWidth: 520)
            .accessibilityLabel("Saving your video…")
        Text(AppModel.Milestone(reached: fraction, after: 0)?.text ?? "It has just begun.")
            .textStyle(.heading)
        Text("Please leave this window open until the video is ready.").textStyle(.body)
        Button("Stop Saving") { Task { await model.stopSaving() } }.buttonStyle(.big())
    }

    @ViewBuilder private func done(_ url: URL) -> some View {
        Thumbnail(clip: Clip(media: .video(url), duration: .zero, pictureStarts: []))
            .frame(width: isCompact ? 180 : 240)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Palette.keep.color)
                    .offset(x: 16, y: 16)
                    .accessibilityHidden(true)
            }
        Text("Your video is ready!").textStyle(.title)
        Text("It is saved in the folder “\(url.deletingLastPathComponent().folderName)” with the name “\(url.friendlyName)”.")
            .textStyle(.body).fixedSize(horizontal: false, vertical: true)
        Flow {
            Button { NSWorkspace.shared.open(url) } label: { Label("Watch Video", systemImage: "play.fill") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            SendButton(url: url)
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Label("Show in Finder", systemImage: "folder") }
                .buttonStyle(.big())
        }
        Text("To send it with Zalo or another chat app, press “Show in Finder” and drag the video into the chat.")
            .textStyle(.body).fixedSize(horizontal: false, vertical: true)
        Divider().frame(maxWidth: 520)
        Flow(spacing: 24) {
            Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                .buttonStyle(.big())
            Button { isAskingToStartNew = true } label: { Label("Make Another Video", systemImage: "plus") }
                .buttonStyle(.big())
        }
        .sheet(isPresented: $isAskingToStartNew) { startNew(url) }
    }

    private func startNew(_ url: URL) -> some View {
        Question(title: "Do you want to make another video?",
                 text: "The video “\(url.friendlyName)” is saved and stays where it is. The list of photos and videos will be empty again, and you can no longer go back and change this video.") {
            Button("Stay Here") { isAskingToStartNew = false }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            Button("Make Another Video") {
                isAskingToStartNew = false
                model.startNewVideo()
            }
            .buttonStyle(.big())
        }
    }

    @ViewBuilder private func failed(_ error: any Error) -> some View {
        Text("Your video could not be saved.").textStyle(.title)
        Warning(text: Text(reason(for: error)))
        Text("Everything you chose is still here.").textStyle(.body)
        if error is ClipProblem {
            // Trying again would only fail again.
            Button { model.goBackAndChange() } label: { Label("Back to the List", systemImage: "square.grid.2x2") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
        } else {
            // Trying again is a new decision about where the video goes, so it looks the same as the first one.
            NameAndFolder()
            Flow {
                Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                    .buttonStyle(.big())
                Button { model.save() } label: { Label("Save Finished Video", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
            }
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

/// Opens what macOS offers for sending a file: AirDrop, Mail, Messages and whatever else is set up.
private struct SendButton: View {
    let url: URL
    @State private var place = NSView()

    var body: some View {
        Button { NSSharingServicePicker(items: [url]).show(relativeTo: place.bounds, of: place, preferredEdge: .minY) } label: {
            Label("Send Video", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.big())
        .background(Place(view: place))
    }

    /// Where the choices appear.
    private struct Place: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
