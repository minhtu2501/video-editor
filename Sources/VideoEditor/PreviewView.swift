import EditorCore
import SwiftUI

struct PreviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player, isReady = player.state == .ready
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                PlayerScreen(loadingMessage: "Getting your video ready to watch…")
                SeekBar(duration: player.duration, part: part) { width in
                    // A gap wherever a new part starts.
                    ForEach(player.pieces.dropFirst(), id: \.start.seconds) { piece in
                        Rectangle().fill(.primary.opacity(0.75))
                            .frame(width: 3)
                            .offset(x: width * piece.start.seconds / max(player.duration.seconds, 0.001) - 1.5)
                    }
                }
                HStack(spacing: 12) {
                    PlayPauseButton()
                    Button { player.startOver() } label: { Label("Play From Start", systemImage: "backward.end.fill") }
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
            .padding(.horizontal, 28).padding(.vertical, 18)
            Divider()
            HStack(spacing: 12) {
                SavePlace(destination: model.destination)
                Spacer(minLength: 0)
                Button { model.chooseFolder() } label: { Label("Choose Another Folder", systemImage: "folder") }
                    .buttonStyle(.big())
            }
            .padding(.horizontal, 28).padding(.top, 14)
            HStack(spacing: 12) {
                Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                    .buttonStyle(.big())
                Spacer()
                Button { model.save() } label: { Label("Save Finished Video", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isReady)
            }
            .padding(.horizontal, 28).padding(.vertical, 14)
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
private struct SavePlace: View {
    let destination: MovieSaver.Destination

    var body: some View {
        Text("Your video will be saved in the folder “\(destination.folder.folderName)” with the name “\(destination.name)”.")
            .font(.bigBody)
            .fixedSize(horizontal: false, vertical: true)
    }
}
