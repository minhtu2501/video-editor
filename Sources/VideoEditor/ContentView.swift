import EditorCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var wanted
    @State private var size = CGSize.zero

    var body: some View {
        @Bindable var model = model
        let scale = TextScale.fitting(wanted, in: size)
        VStack(spacing: 0) {
            StepBar()
            Divider()
            Group {
                switch model.step {
                case .choose: ChooseView()
                case .pick: PickView()
                case .preview: PreviewView()
                case .save: SaveView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Palette.ink.color)
        .background(Palette.canvas.color)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .sheet(isPresented: Binding { !model.rejections.isEmpty } set: { if !$0 { model.rejections = [] } }) {
            RejectionSheet(room: size.height)
        }
        .sheet(item: $model.photosRequest) { PhotosSheet(request: $0, room: size) }
        .sheet(isPresented: $model.isAskingToClose) {
            // macOS refuses to quit while the sheet is still up.
            if model.mayClose { NSApp.terminate(nil) }
        } content: {
            ClosingSheet()
        }
        .environment(\.isCompact, size.height < 700 * scale)
        .environment(\.textScale, scale)
    }
}

/// Says where the user is in the four steps and leads back to those that are done, with Undo always in the same place.
private struct StepBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompact) private var isCompact
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: 16) {
            Flow(ends: .leading, spacing: 6) {
                ForEach(AppModel.Step.allCases, id: \.self) { StepLabel(step: $0) }
            }
            .environment(\.textScale, isCompact ? min(scale, 1.1) : scale) // stays in one line
            .accessibilityElement(children: .contain)
            Spacer(minLength: 0)
            // Only where there is something it could undo.
            if model.step <= .preview, !model.clips.isEmpty, !model.isAskingAboutLastTime {
                Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.big())
                    .disabled(!model.canUndo)
                    .fixedSize()
            }
        }
        .frame(minHeight: 46)
        .padding(.horizontal, 28).padding(.vertical, isCompact ? 4 : 14)
    }
}

private struct StepLabel: View {
    @Environment(AppModel.self) private var model
    let step: AppModel.Step

    var body: some View {
        let title = Text("\(step.rawValue + 1). \(Text(step.title))"), shape = RoundedRectangle(cornerRadius: 10)
        if model.canGoBack(to: step) {
            Button { model.goBack(to: step) } label: { Label { title } icon: { Image(systemName: "checkmark") } }
                .buttonStyle(.big(.step))
                .accessibilityLabel("\(title), done. Go back to it")
        } else {
            let isCurrent = step == model.step
            HStack(spacing: 6) {
                if model.isDone(step) { Image(systemName: "checkmark") }
                title
            }
            .textStyle(.small)
            .fontWeight(isCurrent ? .bold : .regular)
            .foregroundStyle((isCurrent ? Palette.ink : Palette.quietInk).color)
            .padding(.horizontal, isCurrent ? 12 : 8)
            .frame(minHeight: 40)
            .background(isCurrent ? Palette.surface.color : .clear, in: shape)
            .overlay { if isCurrent { shape.strokeBorder(Palette.ink.color, lineWidth: 2) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.isDone(step) ? Text("\(title), done") : title)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }
    }
}

private extension AppModel.Step {
    var title: LocalizedStringKey {
        switch self {
        case .choose: "Choose photos and videos"
        case .pick: "Pick the parts to keep"
        case .preview: "Watch it"
        case .save: "Save"
        }
    }
}

/// The buttons that lead on, at the bottom of each screen.
struct BottomBar<Content: View>: View {
    @Environment(\.isCompact) private var isCompact
    @ViewBuilder let content: Content

    var body: some View {
        Flow(ends: .apart) { content }
            .padding(.horizontal, 28).padding(.vertical, isCompact ? 8 : 16)
    }
}

/// A question that has to be answered before anything else.
struct Question<Buttons: View>: View {
    @Environment(\.textScale) private var scale
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).textStyle(.title)
            Text(text).textStyle(.body)
            // Far enough apart that nobody hits the wrong one.
            Flow(ends: .apart, spacing: 24) { buttons }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(32)
        .frame(width: 720 * min(scale, 1.25))
        .foregroundStyle(Palette.ink.color)
        .background(Palette.canvas.color)
    }
}

/// Shown when closing would lose something: a save under way, or choices that could not be kept.
private struct ClosingSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Question(title: model.isSaving ? "Your video is still being saved." : "Your video is not saved yet.",
                 text: model.isEverythingChosenKept
                 ? "If you close now, there will be no finished video yet. What you chose is kept for next time."
                 : "If you close now, everything you chose will be lost. Your original photos and videos stay safe.") {
            Button("Keep Working") { model.isAskingToClose = false }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            Button("Close Anyway") { Task { await model.closeAnyway() } }
                .buttonStyle(.big())
        }
    }
}

/// Lists the files that could not be used and offers another try. The edit so far is untouched.
private struct RejectionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    @State private var height: CGFloat = 0
    /// Return presses the button that has the focus. To begin with that is the one that leads on, not the first in the list.
    @FocusState private var leadsOn: Bool
    /// How high the window behind it is.
    let room: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(model.isAboutLastTime ? "Some of your photos or videos need a look" : "Some photos or videos could not be added").textStyle(.title)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(model.rejections) { rejection in
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rejection.name).textStyle(.heading)
                                Text(rejection.problem.message).textStyle(.body)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                            if let url = rejection.url, rejection.problem != .missing {
                                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                                    Label("Show It in Finder", systemImage: "folder")
                                }
                                .buttonStyle(.big())
                                .accessibilityLabel("Show “\(rejection.name)” in Finder")
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(Palette.warningInk.color)
                        .background(Palette.warning.color, in: .rect(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.warningEdge.color))
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            // The buttons below stay on the screen, also on a small one.
            .frame(height: min(height, max(120, room - 64 - (model.isAboutLastTime ? 205 : model.offer == nil ? 245 : 390) * scale)))
            if model.isAboutLastTime {
                // Next to each other, which leaves more room for the list.
                HStack(spacing: 24) {
                    Text("Everything else is as you left it. If a photo or video is marked in your list, choose it again, or remove it.")
                        .textStyle(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Go to the List") { model.rejections = [] }
                        .buttonStyle(.big(.primary))
                        .fixedSize()
                        .keyboardShortcut(.defaultAction)
                        .focused($leadsOn)
                }
            } else if let offer = model.offer {
                Text(offer.words).textStyle(.body).fixedSize(horizontal: false, vertical: true)
                Flow(ends: .apart, spacing: 24) {
                    Button("Leave Everything as It Is") { model.rejections = [] }
                        .buttonStyle(.big(.primary))
                        .keyboardShortcut(.cancelAction)
                        .focused($leadsOn)
                    Button("Throw It Away and Choose Again") { Task { await model.makeRoom() } }.buttonStyle(.big())
                }
                .disabled(model.isMakingRoom)
            } else {
                Text(model.throwingAway?.words ?? (model.clips.isEmpty && model.rejections.contains { $0.problem == .roomTaken }
                     ? "If the app is open a second time, finish the video there and close it. Then there is more room here."
                     : "What you already added is still here."))
                    .textStyle(.body).fixedSize(horizontal: false, vertical: true)
                if model.throwingAway == .open {
                    // Before that is over, there is nothing else to offer.
                    Button("Close") { model.rejections = [] }
                        .buttonStyle(.big(.primary))
                        .keyboardShortcut(.cancelAction)
                        .focused($leadsOn)
                } else {
                    Flow(ends: .apart) {
                        Button("Choose Another Photo or Video") {
                            let isFromPhotos = model.rejections.contains { $0.isFromPhotos }
                            model.rejections = []
                            // Let the sheet go away before the file window appears.
                            Task { if isFromPhotos { model.chooseFromPhotosAgain() } else { model.chooseFiles() } }
                        }
                        .buttonStyle(.big(.primary))
                        .focused($leadsOn)
                        Button("Close") { model.rejections = [] }
                            .buttonStyle(.big())
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(32)
        .frame(width: 720 * min(scale, 1.25))
        .foregroundStyle(Palette.ink.color)
        .background(Palette.canvas.color)
        .task { leadsOn = true }
        .onChange(of: model.throwingAway) { Task { leadsOn = true } } // with other buttons
    }
}

extension AppModel.ThrowingAway {
    var words: LocalizedStringResource {
        switch self {
        case .failed: "The other video could not be thrown away just now. Please try again later."
        case .open: "Your Mac has not finished throwing the other video away. It may still go later, or it may stay. You can close this message and keep working."
        case .done: "The other video has been thrown away. You can choose again now."
        }
    }
}

extension AppModel.Offer {
    /// Which video it is, and all that would go with it.
    var words: LocalizedStringKey {
        let day = work.changed.map { $0.formatted(.dateTime.day().month(.wide).year().locale(.app)) } ?? "–"
        return work.isSetAside
            ? "The app still keeps an earlier video that it could not open. Last changed: \(day). Photos and videos kept for it: \(count). If you do not need that one any more, you can throw it away to make room. Your originals are not touched."
            : "The app still keeps your last video, which is not finished. Last changed: \(day). Photos and videos kept for it: \(count). If you do not need that one any more, you can throw it away to make room. Your originals are not touched."
    }
}
