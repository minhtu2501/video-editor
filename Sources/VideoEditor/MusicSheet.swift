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
        let mine = turn, recording: AVAsset
        do { recording = try await next.recording() } catch {
            guard mine == turn else { return }
            stop()
            throw error
        }
        guard mine == turn else { return }
        let item = AVPlayerItem(asset: recording), center = NotificationCenter.default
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
        case .damagedOnTheWay: "The downloaded song could not be checked, so it is not used. Try again, or choose another song."
        case .notKept: "The song could not be kept on this Mac. There may not be enough free space."
        }
    }

    /// Of a song from the internet.
    fileprivate var isWorthAnotherTry: Bool { [.offline, .tooSlow, .notReachable, .damagedOnTheWay, .notKept].contains(self) }
}

/// Every choice is taken at once, and Undo takes it back.
struct MusicSheet: View {
    private enum Place { case builtIn, online, own }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var place = Place.builtIn
    @FocusState private var focus: Place?

    var body: some View {
        Finish(title: "Music for your video", status: model.opening != nil || model.songProblem != nil ? AnyView(MusicStatus()) : nil) { _ in
            Text("The music plays softly under the whole video, and more softly while your videos have sound of their own.").textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                tab(.builtIn, "Built-in Music", systemImage: "music.note.list")
                tab(.online, "More Online", systemImage: "globe")
                tab(.own, "From This Mac", systemImage: "folder")
            }
            switch place {
            case .builtIn: builtIn
            case .online: OnlineSongs()
            case .own: own
            }
        } buttons: {
            Button("No Music") {
                model.listening.stop()
                model.use(nil)
                announce(String(localized: "Your video has no music."))
            }
            .buttonStyle(.big())
            .disabled(model.music == nil && model.session.plan.hasDeclinedMusic)
            Button("Done") { dismiss() }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
                // Whoever has just picked out a song would lose it. The way out is just above, see `MusicStatus`.
                .disabled(model.opening?.isForVideo == true)
        }
        .task {
            // Never at the songs from the internet: only the user opens those.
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
            model.stopListening()
            place = other
        } label: { Label(title, systemImage: systemImage) }
            .buttonStyle(.big(fillsWidth: true))
            .focused($focus, equals: other)
            .overlay { if place == other { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.ink.color, lineWidth: 4) } }
            .accessibilityAddTraits(place == other ? .isSelected : [])
    }

    @ViewBuilder private var builtIn: some View {
        let songs = SongCatalog.current.songs, language = Locale.appLanguage
        if let used = model.music?.online { OnlineRow(song: used) }
        if songs.isEmpty {
            Text("There is no built-in music yet. You can use a song of your own from this Mac.").textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(songs) { MusicRow(song: Music($0), detail: Text(verbatim: $0.mood(in: language))) }
    }

    @ViewBuilder private var own: some View {
        if let song = model.ownSong { MusicRow(song: song, detail: nil) }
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

/// The song that is on its way, with the way to stop it, or what came of the last one. It is always in sight, whichever songs are
/// shown and wherever they are scrolled to, so it must not know about any of that.
struct MusicStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let opening = model.opening {
            HStack(spacing: 14) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                if let name = opening.online?.title(in: Locale.appLanguage) {
                    Text("Getting “\(name)”…").textStyle(.body).lineLimit(1).truncationMode(.middle)
                    stop.accessibilityLabel(Text("Stop “\(name)”"))
                } else {
                    Text("Listening to the song first…").textStyle(.body)
                    stop
                }
            }
        } else if let problem = model.songProblem {
            let missed = model.missedSong?.song.title(in: Locale.appLanguage)
            VStack(alignment: .leading, spacing: 10) {
                Warning(text: missed.map { Text("“\($0)”: \(Text(problem.message))") } ?? Text(problem.message))
                if missed != nil, problem.isWorthAnotherTry { Button("Try Again") { Task { await model.tryAgain() } }.buttonStyle(.big()) }
            }
        }
    }

    private var stop: some View { Button("Stop") { model.stopOpeningSong() }.buttonStyle(.big()).fixedSize() }
}

/// Asks for the list as soon as it is seen, which is the first time that anything about music goes through the internet.
private struct OnlineSongs: View {
    @Environment(AppModel.self) private var model
    /// Nil for all of them.
    @State private var mood: String?
    @State private var tries = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            let songs = if case .found(let songs) = model.onlineSongs { songs } else { [OnlineSong]() }
            if let used = model.music?.online, !songs.contains(where: used.isSameRecording) { OnlineRow(song: used) }
            switch model.onlineSongs {
            case .unknown, .looking:
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Looking for more songs…").textStyle(.body)
                }
            case .problem(let problem):
                Text(problem.message).textStyle(.body).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { tries += 1 }.buttonStyle(.big(.primary))
            case .found([]):
                Text("There are no more songs yet. You can use the built-in music or a song from this Mac.").textStyle(.body)
                    .fixedSize(horizontal: false, vertical: true)
            case .found:
                let moods = OnlineSong.moods.filter { mood in songs.contains { $0.mood == mood } }
                if moods.count > 1 { Flow(ends: .leading, spacing: 8) { ForEach([nil] + moods, id: \.self, content: choice) } }
                ForEach(songs.filter { mood == nil || $0.mood == mood }) { OnlineRow(song: $0) }
            }
        }
        .task(id: tries) { await model.lookForOnlineSongs() }
    }

    private func choice(_ other: String?) -> some View {
        Button {
            model.stopListening()
            mood = other
        } label: { Text(other.flatMap(OnlineSong.name) ?? "All") }
            .buttonStyle(.big())
            .overlay { if mood == other { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.ink.color, lineWidth: 4) } }
            .accessibilityAddTraits(mood == other ? .isSelected : [])
    }
}

extension OnlineSong {
    /// In the order in which they are offered.
    static let moods = ["gentle", "happy", "peaceful", "nostalgic", "festive"]

    /// Nil for one that only a later version of the app knows.
    static func name(of mood: String) -> LocalizedStringResource? {
        switch mood {
        case "gentle": "Gentle"
        case "happy": "Happy"
        case "peaceful": "Peaceful"
        case "nostalgic": "Nostalgic"
        case "festive": "Festive"
        default: nil
        }
    }
}

/// A song that is not on this Mac before it is wanted.
private struct OnlineRow: View {
    @Environment(AppModel.self) private var model
    let song: OnlineSong

    var body: some View {
        let opening = model.opening, isComing = opening?.online == song
        let length = Text(verbatim: CMTime(seconds: song.seconds, preferredTimescale: 600).inWords)
        SongRow(name: song.title(in: Locale.appLanguage),
                detail: OnlineSong.name(of: song.mood).map { Text("\(Text($0)) · \(length)") } ?? length,
                isPlaying: model.listening.song?.online == song, isUsed: song.isSameRecording(as: model.music?.online),
                progress: isComing ? opening?.progress : nil) {
            if isComing { model.stopOpeningSong() } else { Task { await model.listen(to: song) } }
        } use: {
            Task { await model.use(song) }
        }
        // Whoever has just picked out another one would lose it.
        .disabled(!isComing && opening?.isForVideo == true)
    }
}

private struct MusicRow: View {
    @Environment(AppModel.self) private var model
    let song: Music
    let detail: Text?

    var body: some View {
        SongRow(name: song.name, detail: detail, isPlaying: model.listening.song == song, isUsed: model.music?.isSame(as: song) == true) {
            Task { await model.listen(to: song) }
        } use: {
            model.use(song)
            announce(String(localized: "“\(song.name)” is the music of your video now."))
        }
    }
}

/// One song, to be listened to and then used.
private struct SongRow: View {
    @Environment(AppModel.self) private var model
    let name: String
    let detail: Text?
    let isPlaying: Bool
    let isUsed: Bool
    /// How much of it has arrived, as long as it is on its way.
    var progress: Double?
    /// Or stop, if there is anything to stop.
    let listen: () -> Void
    let use: () -> Void

    var body: some View {
        // The buttons of every song are in the same place, however long the words are.
        VStack(alignment: .leading, spacing: 10) {
            title
            buttons
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .card()
            .accessibilityElement(children: .contain)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name).textStyle(.label).lineLimit(2)
            detail.textStyle(.body)
        }
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        let isComing = progress != nil, canStop = isPlaying || isComing
        return Flow(ends: .leading, spacing: 14) {
            Button(action: listen) {
                // Both labels are laid out so the button keeps its size.
                ZStack {
                    Label("Stop", systemImage: "stop.fill").opacity(canStop ? 1 : 0)
                    Label("Listen", systemImage: "play.fill").opacity(canStop ? 0 : 1)
                }
            }
            .buttonStyle(.big())
            .accessibilityLabel(canStop ? Text("Stop “\(name)”") : Text("Listen to “\(name)”"))
            ZStack {
                Label("In Your Video", systemImage: "checkmark.circle.fill").textStyle(.label)
                    .opacity(isUsed && !isComing ? 1 : 0)
                    .accessibilityHidden(!isUsed || isComing)
                Button("Use This Song", action: use)
                    .buttonStyle(.big())
                    .accessibilityLabel(Text("Use “\(name)”"))
                    .opacity(isUsed || isComing ? 0 : 1)
                    .disabled(isUsed || isComing)
                    .accessibilityHidden(isUsed || isComing)
                if let progress {
                    ProgressView(value: progress) { Text("Getting the song…").textStyle(.body) }
                }
            }
            .fixedSize()
            // Otherwise nobody could say so: it is in the video already.
            if isUsed, !isComing, model.isSongFromTemplate {
                Button("Keep This Song") { model.keepSong() }
                    .buttonStyle(.big())
                    .accessibilityLabel(Text("Keep “\(name)”, whichever template you choose"))
            }
        }
    }
}
