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
                case .working(let progress): working(progress)
                case .done(let url): done(url)
                case .failed(let error): failed(error)
                case .gone(let url): gone(url)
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

    @ViewBuilder private func working(_ progress: MovieSaver.Progress) -> some View {
        Text("Saving your video…").textStyle(.title)
        if let fraction = progress.fraction {
            ProgressView(value: fraction)
                .controlSize(.large)
                .frame(maxWidth: 520)
                .accessibilityLabel("Saving your video…")
            Text(AppModel.Milestone(reached: fraction, after: 0)?.text ?? "It has just begun.").textStyle(.heading)
        } else {
            // Nobody knows how long the end takes, and a full bar would say that the video is ready.
            HStack(spacing: 12) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(AppModel.finishing).textStyle(.heading)
            }
        }
        if progress.hasStartedAgain { Text(AppModel.startedAgain).textStyle(.body) }
        Text("Please leave this window open until the video is ready.").textStyle(.body)
        Button("Stop Saving") { Task { await model.stopSaving() } }.buttonStyle(.big())
    }

    @ViewBuilder private func done(_ url: URL) -> some View {
        Group { if let video = model.savedVideo { Thumbnail(of: video) } }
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
            Button { if model.isSavedVideoThere() { NSWorkspace.shared.open(url) } } label: { Label("Watch Video", systemImage: "play.fill") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            SendButton(url: url)
            Button { if model.isSavedVideoThere() { NSWorkspace.shared.activateFileViewerSelecting([url]) } } label: { Label("Show in Finder", systemImage: "folder") }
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
        .sheet(isPresented: $isAskingToStartNew) {
            startNew("The video “\(url.friendlyName)” is saved and stays where it is. The list of photos and videos will be empty again, and you can no longer go back and change this video.")
        }
    }

    /// Someone may have moved the video on purpose, so this does not call it lost.
    @ViewBuilder private func gone(_ url: URL) -> some View {
        Text("The video is no longer where it was saved.").textStyle(.title)
        Warning(text: Text("It was in the folder “\(url.deletingLastPathComponent().folderName)” with the name “\(url.friendlyName)”. It may have been moved, renamed, changed or deleted."))
        Text("If you cannot find it, save it again. Everything you chose is still here.").textStyle(.body)
        saveAgain
        Button { isAskingToStartNew = true } label: { Label("Make Another Video", systemImage: "plus") }
            .buttonStyle(.big())
            .sheet(isPresented: $isAskingToStartNew) {
                startNew("The list of photos and videos will be empty again, and you can no longer go back and change this video.")
            }
    }

    private func startNew(_ text: LocalizedStringKey) -> some View {
        Question(title: "Do you want to make another video?", text: text) {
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
        // Trying again would only fail again.
        if error is ClipProblem {
            Button { model.goBackAndChange() } label: { Label("Back to the List", systemImage: "square.grid.2x2") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
        } else if let problem = error as? SongProblem, problem != .clipNotHeard {
            Button { model.goBackAndChange() } label: { Label("Go Back and Change the Music", systemImage: "music.note") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
        } else {
            saveAgain
        }
    }

    /// Trying again is a new decision about where the video goes, so it looks the same as the first one.
    @ViewBuilder private var saveAgain: some View {
        NameAndFolder()
        Flow {
            Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                .buttonStyle(.big())
            Button { model.save() } label: { Label("Save Finished Video", systemImage: "square.and.arrow.down") }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
        }
    }

    private func reason(for error: any Error) -> LocalizedStringResource {
        switch error {
        case let problem as SongProblem:
            problem.message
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
        case is ClipProblem:
            "One of your photos or videos cannot be used. Go back to the list to see which one."
        default:
            "Something went wrong while saving. Please try again."
        }
    }
}

/// Opens what macOS offers for sending a file: AirDrop, Mail, Messages and whatever else is set up.
private struct SendButton: View {
    @Environment(AppModel.self) private var model
    let url: URL
    @State private var place = NSView()

    var body: some View {
        Button {
            guard model.isSavedVideoThere() else { return }
            NSSharingServicePicker(items: [url]).show(relativeTo: place.bounds, of: place, preferredEdge: .minY)
        } label: {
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
