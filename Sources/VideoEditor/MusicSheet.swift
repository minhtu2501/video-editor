import AVFoundation
import Combine
import EditorCore
import Observation
import SwiftUI

/// Plays a song by itself, to find out whether it is the right one.
@MainActor @Observable
final class ListeningModel {
    private(set) var song: Music?
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private var watchers: Set<AnyCancellable> = []
    /// Goes up with everything that is started or stopped, so that a file that is slow to open cannot start to play later.
    @ObservationIgnored private var turn = 0
    /// Told if a song breaks off, or never begins.
    @ObservationIgnored var hasFailed: () -> Void = {}

    /// Stops it if it is playing already.
    func toggle(_ next: Music) async throws(SongProblem) {
        let wasPlaying = song == next
        stop()
        guard !wasPlaying else { return }
        song = next
        let mine = turn, url: URL
        do { url = try await next.file() } catch {
            guard mine == turn else { return }
            stop()
            throw error
        }
        guard mine == turn else { return }
        let item = AVPlayerItem(url: url), center = NotificationCenter.default
        center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item).map { _ in true }
            .merge(with: center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item).map { _ in false },
                   item.publisher(for: \.status).filter { $0 == .failed }.map { _ in false },
                   // A disk that no longer answers says nothing at all.
                   Just(false).delay(for: 15, scheduler: DispatchQueue.main).filter { [weak item] _ in item?.status == .unknown })
            .receive(on: DispatchQueue.main).sink { [weak self] isOver in
                MainActor.assumeIsolated {
                    guard let self, mine == self.turn else { return }
                    self.stop()
                    if !isOver { self.hasFailed() }
                }
            }.store(in: &watchers)
        // About as loud as any other song.
        player.volume = Float(min(next.gain, 1))
        player.replaceCurrentItem(with: item)
        player.play()
    }

    func stop() {
        turn += 1
        watchers = []
        player.pause()
        player.replaceCurrentItem(with: nil)
        song = nil
    }
}

extension Music {
    /// What people call it.
    var name: String {
        switch song {
        case .builtIn(let id): SongCatalog.current.songs.first { $0.id == id }?.title(in: Locale.appLanguage) ?? id
        case .own(let url, _): url.friendlyName
        case .online(let song): song.title(in: Locale.appLanguage)
        }
    }
}

extension Locale {
    static var appLanguage: String { app.language.languageCode?.identifier ?? "vi" }
}

extension SongProblem {
    var message: LocalizedStringResource {
        switch self {
        case .protected: "This song is protected by a music app, so it cannot be added to a video. Please choose another song."
        case .unreadable: "This song cannot be used. The file may be damaged, or of a kind that does not work here yet. Please choose another song."
        case .tooShort: "This is only a short sound, not a whole song. Please choose another song."
        case .missing: "The song is no longer where it was. It may have been moved or deleted."
        case .noAccess: "This Mac does not let the app open this song."
        case .notOnThisMac: "This song is not on this Mac yet. It is still stored online. Open its folder in Finder, then click the cloud next to its name to download it."
        case .anotherSong: "This is not the same song as before. It is only used if you choose it again."
        case .clipNotHeard: "The app could not listen to one of your videos to the end, so the music cannot be fitted to it."
        case .notHereAnyMore: "This song came from the internet and is no longer on this Mac."
        case .offline: "There is no internet connection right now. You can still use the built-in music or a song from this Mac."
        case .tooSlow: "The internet is too slow right now. Try again later, or use the built-in music."
        case .notReachable: "Songs from the internet cannot be reached right now. Try again later, or use the built-in music."
        case .damagedOnTheWay: "The song was damaged on its way, so it is not used. Try again, or choose another song."
        case .notKept: "The song could not be kept on this Mac. There may not be enough free space."
        }
    }
}

/// Every choice is taken at once, and Undo takes it back.
struct MusicSheet: View {
    private enum Place { case builtIn, own }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var place = Place.builtIn
    @FocusState private var focus: Place?

    var body: some View {
        Finish(title: "Music for your video") { _ in
            Text("The music plays softly under the whole video, and more softly while your videos have sound of their own.").textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                tab(.builtIn, "Built-in Music", systemImage: "music.note.list")
                tab(.own, "From This Mac", systemImage: "folder")
            }
            if model.isOpeningSong {
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Listening to the song first…").textStyle(.body)
                    Button("Stop") { model.stopOpeningSong() }.buttonStyle(.big())
                }
            }
            if let problem = model.songProblem { Warning(text: Text(problem.message)) }
            switch place {
            case .builtIn: builtIn
            case .own: own
            }
        } buttons: {
            Button("No Music") {
                model.listening.stop()
                model.use(nil)
                announce(String(localized: "Your video has no music."))
            }
            .buttonStyle(.big())
            .disabled(model.music == nil)
            Button("Done") { dismiss() }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
                // Whoever has just picked out a song would lose it. The way out is above, whichever songs are shown.
                .disabled(model.isOpeningSong)
        }
        .task {
            if model.music?.isOwn ?? SongCatalog.current.songs.isEmpty { place = .own }
            focus = place
        }
        .onDisappear {
            model.listening.stop()
            model.songProblem = nil
        }
    }

    private func tab(_ other: Place, _ title: LocalizedStringKey, systemImage: String) -> some View {
        Button {
            model.listening.stop()
            place = other
        } label: { Label(title, systemImage: systemImage) }
            .buttonStyle(.big(fillsWidth: true))
            .focused($focus, equals: other)
            .overlay { if place == other { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.ink.color, lineWidth: 4) } }
            .accessibilityAddTraits(place == other ? .isSelected : [])
    }

    @ViewBuilder private var builtIn: some View {
        let songs = SongCatalog.current.songs, language = Locale.appLanguage
        if songs.isEmpty {
            Text("There is no built-in music yet. You can use a song of your own from this Mac.").textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(songs) { SongRow(song: Music($0), detail: Text(verbatim: $0.mood(in: language))) }
    }

    @ViewBuilder private var own: some View {
        if let song = model.ownSong { SongRow(song: song, detail: nil) }
        Text("Choose a song saved on your Mac. Songs from Apple Music and similar apps usually cannot be added.").textStyle(.body)
            .fixedSize(horizontal: false, vertical: true)
        Button { model.chooseSong() } label: {
            Label(model.ownSong == nil ? "Choose a Song…" : "Choose Another Song…", systemImage: "folder")
        }
        .buttonStyle(.big(model.ownSong == nil ? .primary : .plain))
        .disabled(model.isOpeningSong)
        Text("Please use a song that you are allowed to share. If you post the video on Facebook or YouTube, they may turn off its sound or not show it.")
            .textStyle(.body)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One song, to be listened to and then used.
private struct SongRow: View {
    @Environment(AppModel.self) private var model
    let song: Music
    let detail: Text?

    var body: some View {
        // The buttons of every song are in the same place, however long the words are.
        VStack(alignment: .leading, spacing: 10) { title; buttons }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .card()
            .accessibilityElement(children: .contain)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: song.name).textStyle(.label).lineLimit(2)
            detail.textStyle(.body)
        }
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        let isPlaying = model.listening.song == song, isUsed = model.music?.isSame(as: song) == true
        return HStack(spacing: 14) {
            Button { Task { await model.listen(to: song) } } label: {
                // Both labels are laid out so the button keeps its size.
                ZStack {
                    Label("Stop", systemImage: "stop.fill").opacity(isPlaying ? 1 : 0)
                    Label("Listen", systemImage: "play.fill").opacity(isPlaying ? 0 : 1)
                }
            }
            .buttonStyle(.big())
            .accessibilityLabel(isPlaying ? Text("Stop") : Text("Listen to “\(song.name)”"))
            ZStack {
                Label("In Your Video", systemImage: "checkmark.circle.fill").textStyle(.label)
                    .opacity(isUsed ? 1 : 0)
                    .accessibilityHidden(!isUsed)
                Button("Use This Song") {
                    model.use(song)
                    announce(String(localized: "“\(song.name)” is the music of your video now."))
                }
                .buttonStyle(.big())
                .accessibilityLabel(Text("Use “\(song.name)”"))
                .opacity(isUsed ? 0 : 1)
                .disabled(isUsed)
                .accessibilityHidden(isUsed)
            }
        }
        .fixedSize()
    }
}
