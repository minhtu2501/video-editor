import EditorCore
import SwiftUI

struct ChooseView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isOpeningVideos {
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text("Opening your videos…").font(.bigBody)
            }
        } else if model.clips.isEmpty {
            VStack(spacing: 24) {
                Text("Make one video from your best moments").font(.bigTitle)
                Text("Start by choosing the videos you want to use. Your original videos will not be changed.")
                    .font(.bigBody)
                    .multilineTextAlignment(.center)
                Button { model.chooseVideos() } label: {
                    Label("Choose Videos", systemImage: "folder").font(.system(size: 28, weight: .bold)).padding(20)
                }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
            }
            .padding(40)
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(Array(model.clips.enumerated()), id: \.element.id) { index, clip in
                            ClipCard(clip: clip, number: index + 1, isFirst: index == 0, isLast: index == model.clips.count - 1)
                        }
                    }
                    .padding(28)
                }
                Divider()
                HStack {
                    Button { model.chooseVideos() } label: { Label("Add More Videos", systemImage: "plus") }
                        .buttonStyle(.big())
                    Spacer()
                    Button { model.show(.pick) } label: { Label("Pick the Parts to Keep", systemImage: "arrow.right") }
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
                Text("Video \(number)").font(.bigHeading)
                Text(clip.url.friendlyName).font(.bigBody).lineLimit(1).truncationMode(.middle)
                Text(clip.duration.inWords).font(.bigBody)
                KeptSummary(clip: clip)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Button { model.move(clip, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
                    .disabled(isFirst)
                    .accessibilityLabel("Move Up, video \(number)")
                Button { model.move(clip, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
                    .disabled(isLast)
                    .accessibilityLabel("Move Down, video \(number)")
                Button { model.remove(clip) } label: { Label("Remove", systemImage: "xmark") }
                    .accessibilityLabel("Remove, video \(number)")
            }
            .buttonStyle(.big(fillsWidth: true))
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.25)))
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
