import CoreGraphics
import EditorCore
import SwiftUI

/// Next to the name of the part on screen, what the app adds to the photos and videos. Each button says how it is now, and all
/// of it is fine as it is.
struct FinishBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    let part: Text

    var body: some View {
        @Bindable var model = model
        // Above the video, where they take no room from it.
        ViewThatFits(in: .horizontal) {
            row(Text("Look: \(look)"), letters: 24, Text("Title or Closing Words"))
            row(look, letters: 14, Text("Add Words"))
            row(model.session.plan.template.map { Text($0.name) } ?? Text(model.look.backdrop.shortName), letters: 8, Text("Words"))
        }
        // The preview shows what was changed once it is seen again, not while the sheet lies over it.
        .sheet(item: $model.finishing, onDismiss: model.watchAgain) { sheet in
            switch sheet {
            case .music: MusicSheet()
            case .look: LookSheet()
            case .words: WordsSheet()
            }
        }
    }

    private var look: Text { model.session.plan.template.map { Text($0.name) } ?? Text(model.look.backdrop.name) }

    private func open(_ next: AppModel.Finishing) {
        model.player.pause()
        model.finishing = next
    }

    /// `letters` is how much of the words there is room for, and `invitation` what stands there without any.
    private func row(_ look: Text, letters: Int, _ invitation: Text) -> some View {
        HStack(spacing: 12) {
            PartName(part: part).frame(minWidth: 0, idealWidth: 340 * scale, maxWidth: .infinity)
            Group {
                Button { open(.music) } label: { Label { music(letters) } icon: { Image(systemName: "music.note") } }
                    .accessibilityLabel(model.music.map { Text("Music: “\($0.name)”") } ?? Text("Add Music"))
                Button { open(.look) } label: { Label { look } icon: { Image(systemName: "photo.artframe") } }
                    .accessibilityLabel(Text("Look: \(self.look)"))
                Button { open(.words) } label: { Label { words(letters) ?? invitation } icon: { Image(systemName: "textformat") } }
            }
            .buttonStyle(.big())
            .fixedSize()
        }
    }

    private func short(_ text: String, _ letters: Int) -> String {
        text.count > letters ? text.prefix(letters - 2).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    /// The sign beside it says what it is when there is little room.
    private func music(_ letters: Int) -> Text {
        guard let name = model.music?.name else { return Text("Add Music") }
        return letters < 20 ? Text(verbatim: "“\(short(name, letters))”") : Text("Music: “\(short(name, letters))”")
    }

    private func words(_ letters: Int) -> Text? {
        if !model.look.title.isEmpty { return letters < 10 ? Text(verbatim: "“\(short(model.look.title, letters))”") : Text("Title: “\(short(model.look.title, letters))”") }
        if !model.look.note.isEmpty { return letters < 10 ? Text(verbatim: "“\(short(model.look.note, letters))”") : Text("Closing words: “\(short(model.look.note, letters))”") }
        return nil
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

/// A sheet as wide as a question, that scrolls if the window is too low for it. The buttons stay in sight. `content` is told
/// whether there is so little room that everything has to be closer together. `status` stays in sight, too, just above the buttons.
struct Finish<Content: View, Buttons: View>: View {
    @Environment(\.textScale) private var scale
    @State private var height: CGFloat = 0
    @State private var statusHeight: CGFloat = 0
    let title: LocalizedStringKey
    var status: AnyView?
    @ViewBuilder let content: (_ isTight: Bool) -> Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        let window = NSApp.windows.first { $0.styleMask.contains(.closable) && !($0 is NSPanel) }?.frame.height ?? 820
        let isTight = window < 640 * scale, gap: CGFloat = isTight ? 10 : 18
        VStack(alignment: .leading, spacing: gap) {
            Text(title).textStyle(.title)
            ScrollView {
                VStack(alignment: .leading, spacing: gap) { content(isTight) }
                    .padding(8) // room for the line around what has the focus
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.horizontal, -8)
            .frame(height: min(height, max(160, window - (isTight ? 168 : 230) * scale - (status == nil ? 0 : statusHeight + gap))))
            if let status { status.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { statusHeight = $0 } }
            Flow(ends: .apart, spacing: 24) { buttons }
        }
        .multilineTextAlignment(.leading)
        .padding(isTight ? 18 : 28)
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
    @State private var cards: [Template: CGImage?] = [:]

    var body: some View {
        let look = model.look
        Finish(title: "How your video looks") { isTight in
            Text("For a special day, everything at once:").textStyle(.body)
            HStack(alignment: .top, spacing: 14) {
                occasion(nil, isTight: isTight)
                ForEach(Template.allCases) { occasion($0, isTight: isTight) }
            }
            Group {
                if model.session.plan.template == .tet, model.music == nil {
                    Text("Tet comes without a song. If you have a Tet song that you like, you can add it under Music.")
                } else {
                    Text("This chooses a background, a song, a title and drawings around it. Words you typed and what you chose under Music stay.")
                }
            }
            .textStyle(.body).fixedSize(horizontal: false, vertical: true)
            Text("Behind photos and videos that do not fill the picture:").textStyle(.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 14) {
                ForEach(Look.Backdrop.allCases, id: \.self) { backdrop in
                    Button { model.changeLook(decided: [.backdrop]) { $0.backdrop = backdrop } } label: {
                        VStack(spacing: 8) {
                            Sample(picture: picture, backdrop: backdrop).frame(maxHeight: isTight ? 44 : nil)
                            Label { Text(backdrop.shortName) } icon: { if look.backdrop == backdrop { Image(systemName: "checkmark.circle.fill") } }
                        }
                        .padding(.vertical, isTight ? 0 : 6)
                    }
                    .buttonStyle(.big(fillsWidth: true))
                    .overlay { if look.backdrop == backdrop { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.ink.color, lineWidth: 4) } }
                    .accessibilityLabel(Text(backdrop.name))
                    .accessibilityAddTraits(look.backdrop == backdrop ? .isSelected : [])
                }
            }
            Check(isOn: look.hasFades, title: "Soft changes between photos and videos",
                  text: "Pictures and sound change gently. The start and the end are soft, too.") { model.changeLook { $0.hasFades.toggle() } }
            Check(isOn: look.hasPhotoMotion, title: "Gentle movement in photos",
                  text: model.reducesMotion() && !look.hasPhotoMotion ? "This Mac is set to show less movement, so this is off at first. You can still turn it on."
                      : "Photos slowly come a little closer while they are shown.") { model.changeLook { $0.hasPhotoMotion.toggle() } }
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
        .task(id: picture) {
            let neighbor = picture
            cards = await Task.detached {
                Dictionary(uniqueKeysWithValues: Template.allCases.map {
                    ($0, Card(text: $0.titles[0], backdrop: $0.backdrop, neighbor: neighbor, size: CGSize(width: 960, height: 540), accent: $0.accent).image())
                })
            }.value
        }
    }

    /// Nil for doing without.
    private func occasion(_ template: Template?, isTight: Bool) -> some View {
        let isChosen = model.session.plan.template == template, name = template.map { Text($0.name) } ?? Text("No template")
        return Button { model.choose(template) } label: {
            VStack(spacing: 8) {
                Group {
                    if let template {
                        Color(cgColor: template.backdrop.color)
                            .overlay { if let card = cards[template] ?? nil { Image(decorative: card, scale: 1).resizable() } }
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.edge.color))
                    } else {
                        Sample(picture: picture, backdrop: .soft)
                    }
                }
                .frame(maxHeight: isTight ? 44 : nil)
                Label { name } icon: { if isChosen { Image(systemName: "checkmark.circle.fill") } }
                    .lineLimit(1).minimumScaleFactor(0.75) // nothing jumps when the check mark comes
            }
            .padding(.vertical, isTight ? 0 : 6)
        }
        .buttonStyle(.big(fillsWidth: true))
        .overlay { if isChosen { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.ink.color, lineWidth: 4) } }
        .accessibilityLabel(name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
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
    /// Typing the same words as those of a template makes them the user's own.
    @State private var isTitleTouched = false
    @State private var neighbors: [Place: CGImage] = [:]
    @State private var card: CGImage?

    private struct Wanted: Equatable { let place: Place, text: String, hasNeighbor: Bool }
    private var wanted: Wanted { Wanted(place: shown, text: shown == .title ? title : note, hasNeighbor: neighbors[shown] != nil) }

    var body: some View {
        let size = model.player.pictureSize
        Finish(title: "Words at the start and at the end") { _ in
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
                    suggestions(model.session.plan.template?.titles, for: $title)
                    field("Words at the end", text: $note, .note).padding(.top, 10)
                        .onSubmit { finish() }
                    suggestions(model.session.plan.template?.notes, for: $note)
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
        .onChange(of: title) { if title != model.look.title { isTitleTouched = true } }
        .task {
            title = model.look.title
            note = model.look.note
            typing = .title
            guard model.look.backdrop == .soft, let first = model.clips.first, let last = model.clips.last else { return }
            neighbors[.title] = try? await first.thumbnail(at: first.keptRanges[0].start)
            neighbors[.note] = try? await last.thumbnail(at: last.lastKeptPicture)
        }
        .task(id: wanted) {
            let next = Card(text: wanted.text, backdrop: model.look.backdrop, neighbor: neighbors[shown], size: size, accent: model.look.accent)
            let image = await Task.detached { next.image() }.value
            if !Task.isCancelled { card = image }
        }
    }

    private func field(_ label: LocalizedStringKey, text: Binding<String>, _ place: Place) -> some View {
        let tooMany = Self.excess(text.wrappedValue)
        return VStack(alignment: .leading, spacing: 6) {
            Text(label).textStyle(.label).accessibilityHidden(true)
            TextField(label, text: text, prompt: Text(verbatim: ""))
                .bigField(isTyping: typing == place)
                .accessibilityLabel(label)
                .accessibilityHint(tooMany.map(Self.tooLong) ?? "")
                .focused($typing, equals: place)
                .onChange(of: tooMany != nil) { if let tooMany { announce(Self.tooLong(tooMany)) } }
            // Nothing is ever cut off: only the user knows what can go.
            if let tooMany { Warning(text: Text(Self.tooLong(tooMany))) }
        }
    }

    /// Only as long as nothing would be lost by pressing one: the box is empty, or holds one of them or of another template.
    @ViewBuilder private func suggestions(_ all: [String]?, for text: Binding<String>) -> some View {
        if let all, Look.tidy(text.wrappedValue).isEmpty || Template.allCases.contains(where: { ($0.titles + $0.notes).contains(text.wrappedValue) }) {
            Flow(ends: .leading, spacing: 8) {
                ForEach(all.filter { $0 != text.wrappedValue }, id: \.self) { words in
                    Button { text.wrappedValue = words } label: { Text(verbatim: words) }.buttonStyle(.big()).accessibilityLabel(Text("Write “\(words)”"))
                }
            }
        }
    }

    /// How many letters have to go. Nil if all of them fit.
    private static func excess(_ text: String) -> Int? {
        let count = Look.tidy(text).count
        return count > Look.mostLetters ? count - Look.mostLetters : nil
    }

    private static func tooLong(_ excess: Int) -> String {
        String(localized: "There is only room for \(Look.mostLetters) letters and spaces. Please take out \(excess).")
    }

    /// Goes to the box with too many words instead, if there is one.
    private func finish() {
        for (place, text) in [(Place.title, title), (.note, note)] {
            guard let excess = Self.excess(text) else { continue }
            typing = place
            return announce(Self.tooLong(excess))
        }
        model.changeLook(decided: isTitleTouched ? [.title] : []) {
            $0.title = Look.tidy(title)
            $0.note = Look.tidy(note)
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
