import CoreGraphics
import EditorCore
import SwiftUI

/// Next to the name of the part on screen, what the app adds to the photos and videos. Each button says how it is now, and all
/// of it is fine as it is.
struct FinishBar: View {
    private enum Sheet: Identifiable { case look, words; var id: Self { self } }

    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    @State private var sheet: Sheet?
    let part: Text

    var body: some View {
        // Above the video, where they take no room from it.
        ViewThatFits(in: .horizontal) {
            row(Text("Look: \(Text(model.look.backdrop.name))"), letters: 24)
            row(Text(model.look.backdrop.name), letters: 14)
        }
        .onChange(of: sheet != nil) { model.isFinishing = sheet != nil }
        // The preview shows what was changed once it is seen again, not while the sheet lies over it.
        .sheet(item: $sheet, onDismiss: model.watchAgain) { sheet in
            switch sheet {
            case .look: LookSheet()
            case .words: WordsSheet()
            }
        }
    }

    private func open(_ next: Sheet) {
        model.player.pause()
        sheet = next
    }

    private func row(_ look: Text, letters: Int) -> some View {
        HStack(spacing: 12) {
            PartName(part: part).frame(minWidth: 0, idealWidth: 340 * scale, maxWidth: .infinity)
            Group {
                Button { open(.look) } label: { Label { look } icon: { Image(systemName: "photo.artframe") } }
                    .accessibilityLabel(Text("Look: \(Text(model.look.backdrop.name))"))
                Button { open(.words) } label: { Label { words(letters) } icon: { Image(systemName: "textformat") } }
            }
            .buttonStyle(.big())
            .fixedSize()
        }
    }

    private func words(_ letters: Int) -> Text {
        func short(_ text: String) -> String { text.count > letters ? text.prefix(letters - 2).trimmingCharacters(in: .whitespaces) + "…" : text }
        if !model.look.title.isEmpty { return Text("Title: “\(short(model.look.title))”") }
        if !model.look.note.isEmpty { return Text("Closing words: “\(short(model.look.note))”") }
        return Text("Add a Title")
    }
}

struct PartName: View {
    let part: Text

    var body: some View {
        part.textStyle(.heading).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Look.Backdrop {
    var name: LocalizedStringKey {
        switch self {
        case .soft: "Soft background"
        case .cream: "Cream background"
        case .slate: "Dark background"
        case .black: "Black background"
        }
    }

    /// Under its picture, where the first word goes without saying.
    fileprivate var shortName: LocalizedStringKey {
        switch self {
        case .soft: "Soft"
        case .cream: "Cream"
        case .slate: "Dark"
        case .black: "Black"
        }
    }
}

/// A sheet as wide as a question, that scrolls if the window is too low for it. The buttons stay in sight.
private struct Finish<Content: View, Buttons: View>: View {
    @Environment(\.textScale) private var scale
    @State private var height: CGFloat = 0
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        let room = NSApp.windows.first { $0.styleMask.contains(.closable) && !($0 is NSPanel) }?.frame.height ?? 820
        VStack(alignment: .leading, spacing: 18) {
            Text(title).textStyle(.title)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content }
                    .padding(8) // room for the line around what has the focus
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.horizontal, -8)
            .frame(height: min(height, max(160, room - 230 * scale)))
            Flow(ends: .apart, spacing: 24) { buttons }
        }
        .multilineTextAlignment(.leading)
        .padding(28)
        .frame(width: 760 * min(scale, 1.25))
        .foregroundStyle(Palette.ink.color)
        .background(Palette.canvas.color)
    }
}

/// Every choice is taken at once, and Undo takes it back.
private struct LookSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picture: CGImage?

    var body: some View {
        let look = model.look
        Finish(title: "How your video looks") {
            Text("Behind photos and videos that do not fill the picture:").textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 14) {
                ForEach(Look.Backdrop.allCases, id: \.self) { backdrop in
                    Button { model.changeLook { $0.backdrop = backdrop } } label: {
                        VStack(spacing: 8) {
                            Sample(picture: picture, backdrop: backdrop)
                            Label { Text(backdrop.shortName) } icon: { if look.backdrop == backdrop { Image(systemName: "checkmark.circle.fill") } }
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.big(fillsWidth: true))
                    .overlay { if look.backdrop == backdrop { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.ink.color, lineWidth: 4) } }
                    .accessibilityLabel(Text(backdrop.name))
                    .accessibilityAddTraits(look.backdrop == backdrop ? .isSelected : [])
                }
            }
            Check(isOn: look.hasFades, title: "Soft changes between photos and videos",
                  text: "Each one turns gently into the next instead of jumping.") { model.changeLook { $0.hasFades.toggle() } }
            Check(isOn: look.hasPhotoMotion, title: "Gentle movement in photos",
                  text: "Photos slowly come a little closer while they are shown.") { model.changeLook { $0.hasPhotoMotion.toggle() } }
        } buttons: {
            Color.clear.frame(width: 0, height: 0) // so that Done is on the right, as in the other sheet
            Button("Done") { dismiss() }
                .buttonStyle(.big(.primary))
                .keyboardShortcut(.defaultAction)
        }
        .task {
            guard let clip = model.clips.first else { return }
            picture = try? await clip.thumbnail(at: clip.keptRanges[0].start)
        }
    }

    /// One of the user's own pictures as it would be seen, always with room beside it.
    private struct Sample: View {
        let picture: CGImage?
        let backdrop: Look.Backdrop

        var body: some View {
            Color(cgColor: backdrop.color)
                .overlay {
                    if backdrop == .soft, let picture {
                        Image(decorative: picture, scale: 1).resizable().scaledToFill().blur(radius: 8).brightness(-0.15)
                    }
                }
                .clipped()
                .overlay {
                    ZStack {
                        Color.gray
                        if let picture { Image(decorative: picture, scale: 1).resizable().scaledToFill() }
                    }
                    .aspectRatio(0.6, contentMode: .fit)
                    .clipped()
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.edge.color))
        }
    }
}

/// Something that is either there or not, with a word about what it does.
private struct Check: View {
    let isOn: Bool
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    let change: () -> Void

    var body: some View {
        Button(action: change) {
            HStack(spacing: 14) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square").textStyle(.title)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).textStyle(.label)
                    Text(text).textStyle(.body)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.big(fillsWidth: true))
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(text))
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

/// Two boxes for words, and what becomes of them. They are taken over together, so that one Undo takes them back.
private struct WordsSheet: View {
    private enum Place { case title, note }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Place?
    /// Which of the two is shown.
    @State private var shown = Place.title
    @State private var title = ""
    @State private var note = ""
    @State private var neighbors: [Place: CGImage] = [:]
    @State private var card: CGImage?

    private struct Wanted: Equatable { let place: Place, text: String, hasNeighbor: Bool }
    private var wanted: Wanted { Wanted(place: shown, text: shown == .title ? title : note, hasNeighbor: neighbors[shown] != nil) }

    var body: some View {
        let size = model.player.pictureSize
        Finish(title: "Words at the start and at the end") {
            Text("Leave a box empty if you do not want any words there.").textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 24) {
                ZStack {
                    Color(cgColor: model.look.backdrop.color)
                    if let card { Image(decorative: card, scale: 1).resizable() }
                }
                .aspectRatio(size.width / size.height, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.edge.color))
                .frame(maxWidth: 330, maxHeight: 220)
                .fixedSize(horizontal: size.width < size.height, vertical: false)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    field("Title at the start", text: $title, .title)
                        .onSubmit { typing = .note }
                    field("Words at the end", text: $note, .note).padding(.top, 10)
                        .onSubmit { finish() }
                }
            }
        } buttons: {
            Button("Remove the Words") {
                title = ""
                note = ""
            }
            .buttonStyle(.big())
            .disabled(title.isEmpty && note.isEmpty)
            Button("Done") { finish() }.buttonStyle(.big(.primary))
        }
        .onChange(of: typing) { if let typing { shown = typing } }
        .task {
            title = model.look.title
            note = model.look.note
            typing = .title
            guard model.look.backdrop == .soft, let first = model.clips.first, let last = model.clips.last else { return }
            neighbors[.title] = try? await first.thumbnail(at: first.keptRanges[0].start)
            neighbors[.note] = try? await last.thumbnail(at: last.lastKeptPicture)
        }
        .task(id: wanted) {
            let next = Card(text: wanted.text, backdrop: model.look.backdrop, neighbor: neighbors[shown], size: size)
            let image = await Task.detached { next.image() }.value
            if !Task.isCancelled { card = image }
        }
    }

    private func field(_ label: LocalizedStringKey, text: Binding<String>, _ place: Place) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).textStyle(.label).accessibilityHidden(true)
            TextField(label, text: text, prompt: Text(verbatim: ""))
                .bigField(isTyping: typing == place)
                .accessibilityLabel(label)
                .focused($typing, equals: place)
                .onChange(of: text.wrappedValue) { _, new in
                    if new.count > Look.mostLetters { text.wrappedValue = String(new.prefix(Look.mostLetters)) }
                }
        }
    }

    private func finish() {
        model.changeLook {
            $0.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        dismiss()
    }
}

extension View {
    /// For a box to type in, as easy to see and to hit as the buttons.
    func bigField(isTyping: Bool) -> some View {
        textFieldStyle(.plain)
            .labelsHidden()
            .textStyle(.body)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Palette.surface.color, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder((isTyping ? Palette.ink : Palette.edge).color, lineWidth: isTyping ? 3 : 1.5))
    }
}
