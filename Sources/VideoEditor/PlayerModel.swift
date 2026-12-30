import AVFoundation
import Combine
import EditorCore
import Observation
import SwiftUI

/// Plays assembled clips and always knows where it is, in clip time.
@MainActor @Observable
final class PlayerModel {
    enum State: Equatable {
        case loading, ready, failed(ClipProblem)
        /// Everything else is fine, so this is put right on the same screen.
        case needsSong(SongProblem)
    }

    private(set) var state = State.loading
    var hasFailed: Bool {
        switch state {
        case .failed, .needsSong: true
        case .loading, .ready: false
        }
    }
    private(set) var isPlaying = false
    private(set) var time = CMTime.zero
    private(set) var duration = CMTime.zero
    private(set) var pieces: [Assembly.Piece] = []
    /// What is playing, if it is a whole video.
    private(set) var plan: EditPlan?
    /// Of the whole video.
    private(set) var pictureSize = CGSize(width: 1920, height: 1080)
    var isMuted: Bool { get { player.isMuted } set { player.isMuted = newValue } }

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var itemWatchers: Set<AnyCancellable> = []
    @ObservationIgnored private var playingWatcher: AnyCancellable?
    @ObservationIgnored private var pendingSeek: CMTime?
    @ObservationIgnored private var lastJump = CMTime.zero

    init() {
        player.actionAtItemEnd = .pause
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.state == .ready, self.pendingSeek == nil else { return }
                self.time = min(time, self.duration)
            }
        }
        playingWatcher = player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] status in
            MainActor.assumeIsolated { self?.isPlaying = status != .paused }
        }
    }

    /// What the clock says right now.
    private var exactTime: CMTime { pendingSeek ?? min(player.currentTime(), duration) }

    /// When the picture on screen, or the one a jump is about to show, came up. Marks go by this. The clock is usually
    /// already past it, and in a video with more than 30 pictures per second that can make it a different picture.
    var pictureTime: CMTime { pictureTime(at: exactTime) }

    /// The same, a moment behind while playing. Views that use this follow along.
    var recentPictureTime: CMTime { pictureTime(at: time) }

    private func pictureTime(at time: CMTime) -> CMTime {
        if time >= duration { return duration }
        // While playing, a new picture comes up every 1/30 s. A jump shows the picture of exactly that moment.
        let tick = CMTimeConvertScale(time, timescale: Assembly.frameDuration.timescale, method: .roundTowardNegativeInfinity)
        return max(tick, min(lastJump, time))
    }

    /// Clips by themselves, every picture where the clip has it.
    func load(_ clips: [Clip]) { load { try await Assembly(clips) } }

    /// The whole video as it will be saved. Begins at `start`, or where the video is over if that is earlier.
    func load(_ plan: EditPlan, at start: CMTime = .zero) {
        load(at: start) { try await Assembly(plan) }
        self.plan = plan
    }

    private func load(at start: CMTime = .zero, _ assemble: @escaping () async throws -> Assembly) {
        stop()
        state = .loading
        time = .zero
        pieces = []
        plan = nil
        isMuted = false
        pendingSeek = nil
        lastJump = .zero
        loading = Task {
            do {
                let assembly = try await assemble()
                try Task.checkCancellation()
                duration = assembly.composition.duration
                pieces = assembly.pieces
                pictureSize = assembly.pictureSize
                let item = AVPlayerItem(asset: assembly.composition)
                item.videoComposition = assembly.videoComposition
                item.audioMix = assembly.audioMix
                watch(item, from: min(start, duration - Assembly.frameDuration))
                player.replaceCurrentItem(with: item)
            } catch {
                // Whatever went wrong with a video the user has already left says nothing about this one.
                guard !Task.isCancelled else { return }
                state = if let problem = error as? SongProblem { .needsSong(problem) } else { .failed(error as? ClipProblem ?? .unreadable) }
            }
        }
    }

    func stop() {
        loading?.cancel()
        itemWatchers = []
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func watch(_ item: AVPlayerItem, from start: CMTime) {
        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self] status in
            MainActor.assumeIsolated {
                if status == .readyToPlay, self?.state != .ready {
                    self?.state = .ready
                    if start > .zero { self?.seek(to: start) }
                }
                if status == .failed { self?.state = .failed(.unreadable) }
            }
        }.store(in: &itemWatchers)
        NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.state = .failed(.unreadable) }
            }.store(in: &itemWatchers)
        item.tellAboutPhotos { [weak self, weak item] problem in
            Task { @MainActor in
                // Something else may be playing by now.
                guard let self, let item, self.player.currentItem === item else { return }
                self.stop()
                self.state = .failed(problem)
            }
        }
    }

    func togglePlaying() {
        guard state == .ready else { return }
        if isPlaying { return player.pause() }
        player.currentItem?.forwardPlaybackEndTime = .invalid
        if exactTime >= duration - Assembly.frameDuration { seek(to: .zero) }
        player.play()
    }

    /// Plays one kept part and stops where it ends.
    func play(_ range: CMTimeRange) {
        guard state == .ready else { return }
        seek(to: range.start)
        player.currentItem?.forwardPlaybackEndTime = range.end
        player.play()
    }

    func pause() { player.pause() }

    func startOver() {
        guard state == .ready else { return }
        seek(to: .zero)
        player.play()
    }

    /// Which of the pieces is on screen.
    var currentPiece: Int { max(0, (pieces.lastIndex { $0.start <= time } ?? 0)) }

    func showPiece(_ offset: Int) {
        guard pieces.indices.contains(currentPiece + offset) else { return }
        seek(to: pieces[currentPiece + offset].start)
    }

    func goBack(seconds: Double) {
        seek(to: exactTime - CMTime(seconds: seconds, preferredTimescale: 600))
    }

    /// Stands still at this picture.
    func look(at target: CMTime) {
        player.pause()
        seek(to: target)
    }

    func seek(to target: CMTime) {
        guard state == .ready else { return }
        let target = min(max(target, .zero), duration)
        player.currentItem?.forwardPlaybackEndTime = .invalid
        pendingSeek = target
        lastJump = target
        time = target
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                if self?.pendingSeek == target { self?.pendingSeek = nil }
            }
        }
    }
}

/// Moves to any moment: by mouse, with the arrow keys, and with VoiceOver. Says in plain time where the user is.
struct SeekBar<Track: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    @FocusState private var isFocused: Bool
    @State private var wasReady = false
    let duration: CMTime
    /// What is playing, if VoiceOver should say that as well.
    var part: Text?
    /// Drawn on the bar, as wide as the way its knob can go.
    @ViewBuilder let track: (_ width: CGFloat) -> Track

    /// Easy to hit and to hold on to, also with an unsteady hand.
    private let knob: CGFloat = 28

    var body: some View {
        let player = model.player, isReady = player.state == .ready
        let total = max(duration.seconds, 0.001)
        let place = Binding { min(player.time.seconds, total) } set: {
            player.seek(to: CMTime(seconds: $0, preferredTimescale: 600))
        }
        HStack(spacing: 14) {
            Text(verbatim: "\(min(player.time, duration).onTheClock) / \(duration.onTheClock)")
                .textStyle(.heading).monospacedDigit()
                .fixedSize()
            GeometryReader { geometry in
                let width = max(geometry.size.width - knob, 1)
                ZStack(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Palette.track.color)
                        track(width).padding(.leading, knob / 2)
                    }
                    .frame(height: 20)
                    .clipShape(.capsule)
                    .overlay(Capsule().strokeBorder(Palette.edge.color))
                    Circle().fill(isReady ? .white : Palette.disabledFill.color)
                        .overlay(Circle().strokeBorder(isReady ? Color.black : Palette.edge.color, lineWidth: 4))
                        .frame(width: knob, height: knob)
                        .offset(x: width * place.wrappedValue / total)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    isFocused = true
                    place.wrappedValue = total * min(max((drag.location.x - knob / 2) / width, 0), 1)
                }, isEnabled: isReady)
            }
            .frame(height: knob)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay { if isFocused { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.ink.color, lineWidth: 3) } }
        // One thing to the keyboard and to VoiceOver, so that both have it at the same time.
        .accessibilityRepresentation {
            Slider(value: place, in: 0...total) { Text("Place in the video") }
                .accessibilityValue(value)
                .accessibilityHint("Press Space to play or pause")
                .accessibilityAdjustableAction { player.goBack(seconds: $0 == .increment ? -5 : 5) }
                .disabled(!isReady)
        }
        .focusable(isReady)
        .focused($isFocused)
        .focusEffectDisabled()
        .onChange(of: isReady, initial: true) {
            // Only at first. Later the user may be somewhere else.
            if isReady, !wasReady { wasReady = true; isFocused = true }
        }
        .onKeyPress(.leftArrow) { player.goBack(seconds: 1); return .handled }
        .onKeyPress(.rightArrow) { player.goBack(seconds: -1); return .handled }
        .onKeyPress(.space) { player.togglePlaying(); return .handled }
    }

    private var value: Text {
        let place = Text("\(min(model.player.time, duration).words(atLeast: 0)) of \(duration.inWords)")
        return if let part { place + Text(verbatim: ". ") + part } else { place }
    }
}

/// The picture only; all controls are the app's own labeled buttons. (An `AVPlayerView` without controls would still be
/// a stop for the Tab key.)
struct PlayerPicture: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = AVPlayerLayer(player: player)
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// The video with a plain message while it is getting ready or if it cannot be played.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    let loadingMessage: LocalizedStringKey

    var body: some View {
        let player = model.player
        ZStack {
            PlayerPicture(player: player.player)
                .opacity(player.state == .ready ? 1 : 0)
                .contentShape(.rect)
                .onTapGesture { player.togglePlaying() }
            switch player.state {
            case .ready:
                EmptyView()
            case .loading:
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Text(loadingMessage).textStyle(.body)
                }
                .environment(\.colorScheme, .dark)
            case .failed(let problem):
                VStack(spacing: 16) {
                    Warning(text: Text(problem.message))
                    Text("Go back to the list to put it right. Your other choices are still here.")
                        .textStyle(.body).multilineTextAlignment(.center)
                    Button("Back to the List") { model.show(.choose) }.buttonStyle(.big(.primary))
                }
                .padding(32)
                .environment(\.colorScheme, .dark)
            case .needsSong where model.opening != nil:
                VStack(spacing: 16) {
                    ProgressView(value: model.opening?.progress).frame(maxWidth: 300)
                    Text("Getting the song…").textStyle(.body)
                    Button("Stop") { model.stopOpeningSong() }.buttonStyle(.big())
                }
                .padding(32)
                .environment(\.colorScheme, .dark)
            case .needsSong(let problem):
                VStack(spacing: 16) {
                    // What came of the last try says more.
                    Warning(text: Text((model.songProblem ?? problem).message))
                    // Another song would not help there.
                    let isClip = problem == .clipNotHeard
                    let online = problem == .notHereAnyMore ? model.music?.online : nil
                    Text(isClip ? "Try again, or go on without music. Everything else is as you left it."
                        : online != nil && model.songProblem == .offline ? "Download the song again when you are back online, choose another one, or go on without music. Everything else is as you left it."
                        : online != nil ? "Download the song again, choose another one, or go on without music. Everything else is as you left it."
                        : "Choose the song again, choose another one, or go on without music. Everything else is as you left it.")
                        .textStyle(.body).multilineTextAlignment(.center)
                    Flow {
                        if let online { Button("Download Again") { Task { await model.use(online) } }.buttonStyle(.big(.primary)) }
                        Button(isClip ? "Try Again" : "Choose Music") { if isClip { model.watchAgain() } else { model.finishing = .music } }
                            .buttonStyle(.big(online == nil ? .primary : .plain))
                        Button("No Music") {
                            model.use(nil)
                            model.watchAgain()
                        }
                        .buttonStyle(.big())
                    }
                }
                .padding(32)
                .environment(\.colorScheme, .dark)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
        .background(.black)
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: player.state == .ready ? .ignore : .contain)
        .accessibilityLabel("Video")
        .accessibilityAction { player.togglePlaying() }
    }
}

struct FromStartButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.player.startOver() } label: { Label("From Start", systemImage: "backward.end.fill") }
            .accessibilityLabel("Play From Start")
    }
}

struct PlayPauseButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.player.togglePlaying() } label: {
            // Both labels are laid out so the button keeps its size.
            ZStack {
                Label("Pause", systemImage: "pause.fill").opacity(model.player.isPlaying ? 1 : 0)
                Label("Play", systemImage: "play.fill").opacity(model.player.isPlaying ? 0 : 1)
            }
        }
        .buttonStyle(.big(.primary))
        .accessibilityLabel(model.player.isPlaying ? Text("Pause") : Text("Play"))
    }
}
