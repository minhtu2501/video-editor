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
                    (part ?? Text(verbatim: " ")).textStyle(.heading).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PlayerScreen(loadingMessage: "Getting your video ready to watch…")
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
                        Button { player.startOver() } label: { Label("From Start", systemImage: "backward.end.fill") }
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
                .padding(.horizontal, 28).padding(.vertical, gap)
            }
            Divider()
            // Always in sight, because this says where the video goes.
            Destination().padding(.horizontal, 28).padding(.vertical, gap)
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
        guard player.state == .ready, player.pieces.indices.contains(player.currentPiece),
              let clip = model.clips.first(where: { $0.id == player.pieces[player.currentPiece].clip }) else { return nil }
        return Text("Part \(player.currentPiece + 1) of \(player.pieces.count): \(clip.url.friendlyName)")
    }
}

/// Where the video will be, before anything is written.
struct Destination: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let destination = model.destination
        HStack(spacing: 20) {
            Text("Your video will be saved in the folder “\(destination.folder.folderName)” with the name “\(destination.name)”.")
                .textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.chooseFolder() } label: { Label("Choose Another Folder", systemImage: "folder") }
                .buttonStyle(.big())
                .fixedSize()
        }
        .multilineTextAlignment(.leading)
    }
}
