import EditorCore
import SwiftUI

struct ChooseView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.updates.isBusy {
            UpdateProgress(updates: model.updates)
        } else if model.isOpeningFiles {
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text("Opening your photos and videos…").font(.bigBody)
            }
        } else if model.clips.isEmpty {
            VStack(spacing: 24) {
                Text("Make one video from your best moments").font(.bigTitle)
                Text("Start by choosing the photos and videos you want to use. The originals will not be changed.")
                    .font(.bigBody)
                    .multilineTextAlignment(.center)
                Button { model.chooseFiles() } label: {
                    Label("Choose Photos and Videos", systemImage: "folder").font(.system(size: 28, weight: .bold)).padding(20)
                }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) { UpdateOffer(updates: model.updates) }
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(model.clips) { clip in
                            ClipCard(clip: clip, number: model.number(of: clip),
                                     isFirst: clip.id == model.clips.first?.id, isLast: clip.id == model.clips.last?.id)
                        }
                    }
                    .padding(28)
                }
                Divider()
                HStack {
                    Button { model.chooseFiles() } label: { Label("Add More Photos and Videos", systemImage: "plus") }
                        .buttonStyle(.big())
                    Spacer()
                    Group {
                        if model.videos.isEmpty {
                            Button { model.show(.preview) } label: { Label("Watch Preview", systemImage: "play.rectangle") }
                        } else {
                            Button { model.show(.pick) } label: { Label("Pick the Parts to Keep", systemImage: "arrow.right") }
                        }
                    }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 28).padding(.vertical, 18)
            }
        }
    }
}

private struct ClipCard: View {
    @Environment(AppModel.self) private var model
    let clip: Clip
    let number: Int
    let isFirst: Bool
    let isLast: Bool

    var body: some View {
        HStack(spacing: 22) {
            Thumbnail(clip: clip, time: clip.keptRanges[0].start).frame(width: 240)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(clip.isPhoto ? "Photo \(number)" : "Video \(number)").font(.bigHeading)
                    Text(clip.url.friendlyName).font(.bigBody).lineLimit(1).truncationMode(.middle)
                    if clip.isPhoto {
                        Text("Shown for \(clip.duration.inWords)").font(.bigBody)
                    } else {
                        Text(clip.duration.inWords).font(.bigBody)
                        KeptSummary(clip: clip)
                    }
                }
                .accessibilityElement(children: .combine)
                if clip.isPhoto { timeButtons }
            }
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Button { model.move(clip, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
                    .disabled(isFirst)
                    .accessibilityLabel(clip.isPhoto ? "Move Up, photo \(number)" : "Move Up, video \(number)")
                Button { model.move(clip, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
                    .disabled(isLast)
                    .accessibilityLabel(clip.isPhoto ? "Move Down, photo \(number)" : "Move Down, video \(number)")
                Button { model.remove(clip) } label: { Label("Remove", systemImage: "xmark") }
                    .accessibilityLabel(clip.isPhoto ? "Remove, photo \(number)" : "Remove, video \(number)")
            }
            .buttonStyle(.big(fillsWidth: true))
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.25)))
    }

    private var timeButtons: some View {
        HStack(spacing: 8) {
            Button { model.showLonger(clip, by: -1) } label: { Label("Shorter", systemImage: "minus") }
                .disabled(!clip.canShowLonger(by: -1))
                .accessibilityLabel("Show for less time, photo \(number)")
            Button { model.showLonger(clip, by: 1) } label: { Label("Longer", systemImage: "plus") }
                .disabled(!clip.canShowLonger(by: 1))
                .accessibilityLabel("Show for more time, photo \(number)")
        }
        .buttonStyle(.big())
    }
}

/// "Whole clip kept" or how much of the clip is kept.
struct KeptSummary: View {
    let clip: Clip

    var body: some View {
        Group {
            if clip.isKeptInFull {
                Label("Whole video kept", systemImage: "checkmark")
            } else {
                Label("Keeping \(clip.keptDuration.inWords)", systemImage: "scissors")
            }
        }
        .font(.system(size: 20, weight: .semibold))
    }
}
