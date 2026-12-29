import CoreMedia
import EditorCore
import SwiftUI

struct PickView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let clip = model.currentClip, let index = model.currentIndex {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(spacing: 14) {
                        Text("Video \(index + 1) of \(model.videos.count)")
                            .font(.bigHeading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PlayerScreen(loadingMessage: "Opening your video…")
                        PositionBar(clip: clip)
                        controls(for: clip)
                    }
                    KeptParts(clip: clip).frame(width: 330)
                }
                .padding(.horizontal, 28).padding(.vertical, 18)
                Divider()
                navigation(index: index)
            }
        }
    }

    private func controls(for clip: Clip) -> some View {
        let player = model.player
        let isReady = player.state == .ready
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                PlayPauseButton()
                Button { player.goBack(seconds: 5) } label: { Label("Go Back 5 Seconds", systemImage: "gobackward.5") }
                    .buttonStyle(.big())
                Button { player.startOver() } label: { Label("Start Over", systemImage: "backward.end.fill") }
                    .buttonStyle(.big())
            }
            .disabled(!isReady)
            HStack(spacing: 12) {
                Button { model.keepFromHere() } label: { Label("Keep From Here", systemImage: "scissors") }
                    .buttonStyle(.big(.keep))
                    .keyboardShortcut("k")
                    .disabled(!isReady || !clip.canKeep(from: player.time))
                Button { model.stopKeepingHere() } label: { Label("Stop Keeping Here", systemImage: "stop.fill") }
                    .buttonStyle(.big(.stop))
                    .keyboardShortcut("l")
                    .disabled(!isReady || !clip.canStopKeeping(at: player.time))
            }
        }
    }

    private func navigation(index: Int) -> some View {
        HStack(spacing: 12) {
            Button { model.show(.choose) } label: { Label("Back to the List", systemImage: "square.grid.2x2") }
                .buttonStyle(.big())
            Spacer()
            if index > 0 {
                Button { model.showNeighbor(-1) } label: { Label("Previous Video", systemImage: "arrow.left") }
                    .buttonStyle(.big())
            }
            if index < model.videos.count - 1 {
                Button { model.showNeighbor(1) } label: { Label("Next Video", systemImage: "arrow.right") }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button { model.show(.preview) } label: { Label("Watch Preview", systemImage: "play.rectangle") }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 18)
    }
}

/// Where the user is in the clip, with the kept parts drawn in green above it.
private struct PositionBar: View {
    @Environment(AppModel.self) private var model
    let clip: Clip

    var body: some View {
        let player = model.player
        let total = max(clip.duration.seconds, 0.001)
        VStack(spacing: 4) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.18))
                    ForEach(Array(clip.keptRanges.enumerated()), id: \.offset) { _, range in
                        Rectangle().fill(Color(red: 0.08, green: 0.55, blue: 0.27))
                            .frame(width: max(4, geometry.size.width * range.duration.seconds / total))
                            .offset(x: geometry.size.width * range.start.seconds / total)
                    }
                }
                .clipShape(.capsule)
            }
            .frame(height: 12)
            .padding(.horizontal, 9) // lines up with the slider's knob
            .accessibilityHidden(true)
            Slider(value: Binding { min(player.time.seconds, total) } set: {
                player.seek(to: CMTime(seconds: $0, preferredTimescale: 600))
            }, in: 0...total)
            .controlSize(.large)
            .labelsHidden()
            .disabled(player.state != .ready)
            .accessibilityLabel("Place in the video")
            .accessibilityValue("\(player.time.inWords) of \(clip.duration.inWords)")
        }
    }
}

/// Every kept part as something the user can see, watch again and remove.
private struct KeptParts: View {
    @Environment(AppModel.self) private var model
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Parts you are keeping").font(.bigHeading)
            if clip.isKeptInFull {
                KeptSummary(clip: clip)
                Text("To keep only the best parts, play the video and press “Keep From Here” when a good part starts.")
                    .font(.bigBody)
                Spacer()
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(Array(clip.moments.enumerated()), id: \.element.id) { index, moment in
                                card(for: moment, number: index + 1)
                            }
                        }
                    }
                    // Keep the part being marked in view.
                    .onChange(of: clip.unfinishedMoment?.id) { _, id in
                        if let id { withAnimation { scroller.scrollTo(id) } }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func card(for moment: Moment, number: Int) -> some View {
        let range = clip.range(of: moment)
        return VStack(alignment: .leading, spacing: 10) {
            Thumbnail(clip: clip, time: moment.start).frame(width: 180)
            VStack(alignment: .leading, spacing: 4) {
                Text("Part \(number): \(range.duration.inWords)").font(.system(size: 20, weight: .semibold))
                if moment.end == nil {
                    Text("Keeps going to the end of the video. Press “Stop Keeping Here” where the good part ends.")
                        .font(.system(size: 18))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            let watch = Button { model.player.play(range) } label: { Label("Watch", systemImage: "play.fill") }
                .accessibilityLabel("Watch, part \(number)")
                .disabled(model.player.state != .ready)
            if clip.moments.count > 1 {
                HStack(spacing: 8) {
                    watch
                    Button { model.remove(moment) } label: { Label("Remove", systemImage: "xmark") }
                        .accessibilityLabel("Remove, part \(number)")
                }
            } else {
                // Without its last part the clip is kept in full again, which "Remove" would not tell.
                watch
                Button { model.remove(moment) } label: { Label("Keep the Whole Video", systemImage: "arrow.uturn.backward") }
            }
        }
        .buttonStyle(.big())
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.25)))
    }
}
