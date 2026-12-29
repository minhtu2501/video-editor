import SwiftUI

struct PreviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let isReady = model.player.state == .ready
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                PlayerScreen(loadingMessage: "Getting your video ready to watch…")
                HStack(spacing: 12) {
                    PlayPauseButton()
                    Button { model.player.startOver() } label: { Label("Start Over", systemImage: "backward.end.fill") }
                        .buttonStyle(.big())
                }
                .disabled(!isReady)
            }
            .padding(.horizontal, 28).padding(.vertical, 18)
            Divider()
            HStack(spacing: 12) {
                Button { model.goBackAndChange() } label: { Label("Go Back and Change", systemImage: "arrow.left") }
                    .buttonStyle(.big())
                Spacer()
                Button("Save Somewhere Else") { model.saveSomewhereElse() }
                    .buttonStyle(.big())
                    .disabled(!isReady)
                Button { model.save() } label: { Label("Save Finished Video", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.big(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isReady)
            }
            .padding(.horizontal, 28).padding(.vertical, 18)
        }
    }
}
