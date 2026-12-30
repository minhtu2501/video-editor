import CoreMedia
import EditorCore
import SwiftUI

struct PickView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompact) private var isCompact
    @Environment(\.textScale) private var scale

    var body: some View {
        if let clip = model.currentClip, let index = model.currentIndex {
            let gap: CGFloat = isCompact ? 8 : 14, ring: CGFloat = 7 // room for the line around the button with the focus
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(spacing: 0) {
                        Fitting {
                            VStack(spacing: gap) {
                                heading(for: clip, index: index)
                                PlayerScreen(loadingMessage: "Opening your video…")
                                    .overlay(alignment: .topLeading) { keepingNow(clip) }
                                if !model.player.hasFailed { // then they would do nothing, and what went wrong needs the room
                                    SeekBar(duration: clip.duration) { width in
                                        // The kept parts, in green.
                                        ZStack(alignment: .leading) {
                                            ForEach(Array(clip.keptRanges.enumerated()), id: \.offset) { _, range in
                                                Rectangle().fill(Palette.kept.color)
                                                    .frame(width: max(4, width * range.duration.seconds / clip.duration.seconds))
                                                    .offset(x: width * range.start.seconds / clip.duration.seconds)
                                            }
                                        }
                                    }
                                    playingButtons
                                }
                            }
                            .padding(.top, gap).padding(.bottom, ring)
                        }
                        // What this screen is for stays in sight, however little room there is.
                        keepingButtons.padding(.top, max(6, gap - ring)).padding(.bottom, gap)
                    }
                    KeptParts(clip: clip).frame(width: (isCompact ? 290 : 320) * min(scale, 1.2)).padding(.vertical, gap)
                }
                .padding(.horizontal, 28)
                Divider()
                navigation(index: index)
            }
        }
    }

    private func heading(for clip: Clip, index: Int) -> some View {
        // With photos in between, the number in the list does not tell how many videos are left.
        let videos = Text("Video \(index + 1) of \(model.videos.count)").textStyle(.body).foregroundStyle(Palette.quietInk.color).fixedSize()
        func line(_ title: Text, _ hasVideos: Bool) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                title.textStyle(.heading).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if hasVideos { videos }
            }
        }
        // The name is what tells one video from another, so it goes before the numbers when there is little room.
        return ViewThatFits(in: .horizontal) {
            line(Text("Number \(model.number(of: clip.id)) of \(model.clips.count) in your list: \(clip.url.friendlyName)"),
                 model.videos.count < model.clips.count)
            line(Text(verbatim: clip.url.friendlyName), true)
        }
    }

    /// While a part has no end yet. Lies on the picture, so that nothing moves when it comes and goes.
    @ViewBuilder private func keepingNow(_ clip: Clip) -> some View {
        if let moment = clip.unfinishedMoment, model.player.state == .ready {
            Label("Keeping from \(moment.start.onTheClock)", systemImage: "record.circle")
                .textStyle(.label)
                .foregroundStyle(Palette.onFill.color)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Palette.keep.color, in: .capsule)
                .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
                .padding(10)
                .allowsHitTesting(false)
                .accessibilityHidden(true) // the part itself says it
        }
    }

    private var playingButtons: some View {
        // In a low window a second line would push something out of sight, so there the names get shorter first.
        // The pictures on the buttons say "5" as well.
        Group {
            if isCompact {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { playingButtons(isShort: false) }
                    HStack(spacing: 12) { playingButtons(isShort: true) }
                    HStack(spacing: 6) { playingButtons(isShort: true) }
                }
            } else {
                Flow { playingButtons(isShort: false) }
            }
        }
        .buttonStyle(.big())
        .disabled(model.player.state != .ready)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func playingButtons(isShort: Bool) -> some View {
        let player = model.player
        PlayPauseButton()
        Button { player.goBack(seconds: 5) } label: { Label(isShort ? "Back (short)" : "Back 5 Seconds", systemImage: "gobackward.5") }
            .accessibilityLabel("Back 5 Seconds")
        Button { player.goBack(seconds: -5) } label: { Label(isShort ? "Ahead (short)" : "Ahead 5 Seconds", systemImage: "goforward.5") }
            .accessibilityLabel("Ahead 5 Seconds")
        FromStartButton()
    }

    private var keepingButtons: some View {
        Flow {
            Button { model.keepFromHere() } label: { Label("Keep From Here", systemImage: "flag.fill") }
                .buttonStyle(.big(.keep))
                .disabled(!model.canKeepFromHere)
            Button { model.stopKeepingHere() } label: { Label("Stop Keeping Here", systemImage: "stop.fill") }
                .buttonStyle(.big(.stop))
                .disabled(!model.canStopKeepingHere)
        }
        .frame(maxWidth: .infinity)
    }

    private func navigation(index: Int) -> some View {
        BottomBar {
            Button { model.show(.choose) } label: { Label("Back to the List", systemImage: "square.grid.2x2") }
                .buttonStyle(.big())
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
    }
}

/// Every kept part as something the user can see, watch again, adjust and remove.
private struct KeptParts: View {
    @Environment(AppModel.self) private var model
    /// The part whose edges are being adjusted. One at a time, so that the others stay in sight.
    @State private var adjusted: Moment.ID?
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Parts you are keeping").textStyle(.heading)
            if clip.isKeptInFull {
                KeptSummary(clip: clip)
                Text("To keep only the best parts, play the video and press “Keep From Here” when a good part starts.")
                    .textStyle(.body)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(Array(clip.moments.enumerated()), id: \.element.id) { index, moment in
                                card(for: moment, number: index + 1)
                            }
                        }
                    }
                    // Keep the part being marked or adjusted in view.
                    .onChange(of: clip.unfinishedMoment?.id) { _, id in
                        if let id { animated { scroller.scrollTo(id) } }
                    }
                    .onChange(of: adjusted) { _, id in
                        if let id { animated { scroller.scrollTo(id, anchor: .bottom) } }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom, spacing: 10) { sound }
    }

    /// For the whole video, whatever is kept of it. Not there if it never had any.
    @ViewBuilder private var sound: some View {
        if clip.hasSound == true {
            VStack(alignment: .leading, spacing: 8) {
                if clip.isMuted { SoundOff() }
                Button { model.setMuted(!clip.isMuted) } label: {
                    Label(clip.isMuted ? "Turn the Sound Back On" : "Turn Off the Sound", systemImage: clip.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                .buttonStyle(.big(fillsWidth: true))
            }
        }
    }

    private func card(for moment: Moment, number: Int) -> some View {
        let range = clip.range(of: moment)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Thumbnail(clip: clip, time: moment.start).frame(width: 112)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Part \(number)").textStyle(.label)
                    Text(verbatim: "\(range.start.onTheClock) – \(range.end.onTheClock)").textStyle(.body).monospacedDigit()
                }
                .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Part \(number): \(range.duration.inWords)")
            .accessibilityValue("From \(range.start.words(atLeast: 0)) to \(range.end.words(atLeast: 0))")
            if moment.end == nil {
                Text("Keeps going to the end of the video. Press “Stop Keeping Here” where the good part ends.")
                    .textStyle(.small)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Flow(ends: .leading, spacing: 8) {
                Button { model.player.play(range) } label: { Label("Watch", systemImage: "play.fill") }
                    .accessibilityLabel("Watch, part \(number)")
                    .disabled(model.player.state != .ready)
                if clip.moments.count > 1 {
                    Button { model.remove(moment) } label: { Label("Remove", systemImage: "xmark") }
                        .buttonStyle(.big(.remove))
                        .accessibilityLabel("Remove, part \(number)")
                }
                Button { adjusted = adjusted == moment.id ? nil : moment.id } label: {
                    Label("Adjust Start and End", systemImage: adjusted == moment.id ? "chevron.up" : "chevron.down")
                }
                .accessibilityLabel("Adjust start and end, part \(number)")
                .accessibilityValue(adjusted == moment.id ? Text("Open") : Text("Closed"))
                if adjusted == moment.id {
                    EdgeButtons(moment: moment, edge: .start)
                    EdgeButtons(moment: moment, edge: .end)
                }
                if clip.moments.count == 1 {
                    // Without its last part the clip is kept in full again, which "Remove" would not tell.
                    Button { model.remove(moment) } label: { Label("Keep the Whole Video", systemImage: "arrow.uturn.backward") }
                }
            }
        }
        .buttonStyle(.big())
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// One second at a time, for a button that was pressed a little late. The video shows the picture it leads to.
private struct EdgeButtons: View {
    @Environment(AppModel.self) private var model
    let moment: Moment
    let edge: Clip.Edge

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(edge == .start ? "Start of the part" : "End of the part").textStyle(.body)
                .accessibilityHidden(true)
            Flow(ends: .leading, spacing: 8) {
                Button("Earlier") { model.shift(edge, of: moment, by: -1) }
                    .disabled(!model.canShift(edge, of: moment, by: -1))
                    .accessibilityLabel(edge == .start ? "Start one second earlier" : "End one second earlier")
                Button("Later (time)") { model.shift(edge, of: moment, by: 1) }
                    .disabled(!model.canShift(edge, of: moment, by: 1))
                    .accessibilityLabel(edge == .start ? "Start one second later" : "End one second later")
            }
        }
    }
}
