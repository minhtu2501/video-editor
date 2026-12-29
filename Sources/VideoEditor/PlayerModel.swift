import AVKit
import Combine
import EditorCore
import Observation
import SwiftUI

/// Plays assembled clips and always knows where it is, in clip time.
@MainActor @Observable
final class PlayerModel {
    enum State: Equatable { case loading, ready, failed(ClipProblem) }

    private(set) var state = State.loading
    private(set) var isPlaying = false
    private(set) var time = CMTime.zero
    private(set) var duration = CMTime.zero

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

    func load(_ clips: [Clip]) {
        stop()
        state = .loading
        time = .zero
        pendingSeek = nil
        lastJump = .zero
        loading = Task {
            do {
                let assembly = try await Assembly(clips)
                try Task.checkCancellation()
                duration = assembly.composition.duration
                let item = AVPlayerItem(asset: assembly.composition)
                item.videoComposition = assembly.videoComposition
                watch(item)
                player.replaceCurrentItem(with: item)
            } catch {
                // Whatever went wrong with a video the user has already left says nothing about this one.
                guard !Task.isCancelled else { return }
                state = .failed(error as? ClipProblem ?? .unreadable)
            }
        }
    }

    func stop() {
        loading?.cancel()
        itemWatchers = []
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func watch(_ item: AVPlayerItem) {
        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self] status in
            MainActor.assumeIsolated {
                if status == .readyToPlay { self?.state = .ready }
                if status == .failed { self?.state = .failed(.unreadable) }
            }
        }.store(in: &itemWatchers)
        NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.state = .failed(.unreadable) }
            }.store(in: &itemWatchers)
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

    func startOver() {
        guard state == .ready else { return }
        seek(to: .zero)
        player.play()
    }

    func goBack(seconds: Double) {
        seek(to: exactTime - CMTime(seconds: seconds, preferredTimescale: 600))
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

/// The picture only; all controls are the app's own labeled buttons.
struct PlayerPicture: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.allowsVideoFrameAnalysis = false // would put an unlabeled "scan text" icon on the picture
        view.player = player
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

/// The video with a plain message while it is getting ready or if it cannot be played.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool
    let loadingMessage: LocalizedStringKey

    var body: some View {
        let player = model.player
        ZStack {
            PlayerPicture(player: player.player)
                .opacity(player.state == .ready ? 1 : 0)
            switch player.state {
            case .ready:
                EmptyView()
            case .loading:
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Text(loadingMessage).font(.bigBody)
                }
                .environment(\.colorScheme, .dark)
            case .failed(let problem):
                VStack(spacing: 16) {
                    Text(problem.message).font(.bigBody).multilineTextAlignment(.center)
                    Text("Go back to the list, remove it, and choose another one. Your other choices are still here.")
                        .font(.bigBody).multilineTextAlignment(.center)
                    Button("Back to the List") { model.show(.choose) }.buttonStyle(.big(.primary))
                }
                .padding(32)
                .environment(\.colorScheme, .dark)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .clipShape(.rect(cornerRadius: 12))
        .focusable()
        .focused($isFocused)
        .onKeyPress(.space) { player.togglePlaying(); return .handled }
        .onKeyPress(.leftArrow) { player.goBack(seconds: 1); return .handled }
        .onKeyPress(.rightArrow) { player.goBack(seconds: -1); return .handled }
        .onAppear { isFocused = true }
        .accessibilityElement(children: player.state == .ready ? .ignore : .contain)
        .accessibilityLabel("Video")
        .accessibilityHint("Press Space to play or pause")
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
