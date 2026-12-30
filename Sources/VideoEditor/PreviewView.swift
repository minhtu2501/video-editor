import EditorCore
import SwiftUI

struct PreviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isCompact) private var isCompact

    var body: some View {
        let player = model.player, isReady = player.state == .ready
        let gap: CGFloat = isCompact ? 8 : 14
        VStack(spacing: 0) {
            Fitting {
                VStack(spacing: gap) {
                    if case .failed = player.state { PartName(part: Text(verbatim: " ")) } else { FinishBar(part: part ?? Text(verbatim: " ")) }
                    PlayerScreen(loadingMessage: "Getting your video ready to watch…")
                    if !player.hasFailed { // then they would do nothing, and what went wrong needs the room
                        SeekBar(duration: player.duration, part: part) { width in
                            // A line wherever a new part starts.
                            ZStack(alignment: .leading) {
                                ForEach(player.pieces.dropFirst(), id: \.start.seconds) { piece in
                                    Rectangle().fill(Palette.ink.color)
                                        .frame(width: 3)
                                        .offset(x: width * piece.start.seconds / max(player.duration.seconds, 0.001) - 1.5)
                                }
                            }
                        }
                        Flow {
                            PlayPauseButton()
                            FromStartButton()
                            if player.pieces.count > 1 {
                                Button { player.showPiece(-1) } label: { Label("Previous Part", systemImage: "backward.fill") }
                                    .disabled(player.currentPiece == 0)
                                Button { player.showPiece(1) } label: { Label("Next Part", systemImage: "forward.fill") }
                                    .disabled(player.currentPiece == player.pieces.count - 1)
                            }
                        }
                        .buttonStyle(.big())
                        .disabled(!isReady)
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, gap)
            }
            Divider()
            // Always in sight, because this says where the video goes.
            NameAndFolder().padding(.horizontal, 28).padding(.vertical, gap)
            Divider()
            BottomBar {
                Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                    .buttonStyle(.big())
                Button { model.save() } label: { Label("Save Finished Video", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isReady)
            }
        }
    }

    private var part: Text? {
        let player = model.player
        guard player.state == .ready, player.pieces.indices.contains(player.currentPiece) else { return nil }
        let shown = player.pieces[player.currentPiece]
        switch shown.content {
        case .title: return Text("Title at the start")
        case .note: return Text("Words at the end")
        case .part(let id):
            guard let clip = model.clips.first(where: { $0.id == id }) else { return nil }
            // The words are not counted.
            let parts = player.pieces.filter { $0.clip != nil }, number = parts.prefix { $0.start <= shown.start }.count
            return Text("Part \(number) of \(parts.count): \(clip.url.friendlyName)")
        }
    }
}

/// What the video will be called and where it will be, before anything is written. Both are fine as they are.
struct NameAndFolder: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isTyping: Bool

    var body: some View {
        @Bindable var model = model
        let destination = model.destination
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Name of the video").textStyle(.label).fixedSize()
                    .accessibilityHidden(true)
                TextField("Name of the video", text: $model.name, prompt: Text(verbatim: model.suggestedName))
                    .bigField(isTyping: isTyping)
                    .accessibilityLabel("Name of the video") // macOS says nothing of a hidden one
                    .focused($isTyping)
                    .onSubmit { isTyping = false }
                    .frame(minWidth: 200)
                Button { model.chooseFolder() } label: { Label("Choose Another Folder", systemImage: "folder") }
                    .buttonStyle(.big())
                    .fixedSize()
            }
            Text("Your video will be saved in the folder “\(destination.folder.folderName)” with the name “\(destination.name)”.")
                .textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
    }
}
