import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            StepBar().padding(.horizontal, 28).padding(.vertical, 16)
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
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: Binding { !model.rejections.isEmpty } set: { if !$0 { model.rejections = [] } }) {
            RejectionSheet()
        }
        .sheet(isPresented: $model.isAskingToClose) {
            // macOS refuses to quit while the sheet is still up.
            if model.mayClose { NSApp.terminate(nil) }
        } content: {
            ClosingSheet()
        }
    }
}

/// Says where the user is in the four steps, with Undo always in the same place.
private struct StepBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 22) {
            ForEach(AppModel.Step.allCases, id: \.self) { step in
                let isCurrent = step == model.step
                Text("\(step.rawValue + 1). \(Text(step.title))")
                    .font(.system(size: 18, weight: isCurrent ? .bold : .regular))
                    .underline(isCurrent)
                    .foregroundStyle(isCurrent ? .primary : .secondary)
                    .fixedSize()
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
            Spacer()
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .buttonStyle(.big())
                .disabled(!model.canUndo)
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

/// Shown when closing would lose something: a save under way, or choices that could not be kept.
private struct ClosingSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(model.isSaving ? "Your video is still being saved." : "Your video is not saved yet.").font(.bigTitle)
            Text(model.isEverythingChosenKept
                 ? "If you close now, there will be no finished video yet. What you chose is kept for next time."
                 : "If you close now, everything you chose will be lost. Your original photos and videos stay safe.")
                .font(.bigBody)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Keep Working") { model.isAskingToClose = false }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
                Button("Close Anyway") { Task { await model.closeAnyway() } }
                    .buttonStyle(.big())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(32)
        .frame(width: 680)
    }
}

/// Lists the files that could not be used and offers another try. The edit so far is untouched.
private struct RejectionSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(model.isAboutLastTime ? "Some of your photos or videos need a look" : "Some photos or videos could not be added").font(.bigTitle)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(model.rejections) { rejection in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rejection.name).font(.bigHeading)
                            Text(rejection.problem.message).font(.bigBody)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            if model.isAboutLastTime {
                Text("Everything else is as you left it. What cannot be found is marked in your list: put it back where it was, or remove it.")
                    .font(.bigBody)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Go to the List") { model.rejections = [] }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
            } else {
                Text("What you already added is still here.").font(.bigBody)
                HStack {
                    Button("Choose Another Photo or Video") {
                        model.rejections = []
                        // Let the sheet go away before the file window appears.
                        Task { model.chooseFiles() }
                    }
                    .buttonStyle(.big(.primary))
                    Button("Close") { model.rejections = [] }
                        .buttonStyle(.big())
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(32)
        .frame(width: 680)
    }
}
