import AppKit
import CoreMedia
import EditorCore
import SwiftUI

/// Sizes for eyes that are not young any more. They grow with the text size set for the Mac, see `TextScale`.
enum TextStyle {
    case title, heading, body, label, small

    var size: CGFloat {
        switch self {
        case .title: 32
        case .heading: 23
        case .body, .label: 20
        case .small: 18
        }
    }

    var weight: Font.Weight {
        switch self {
        case .title: .bold
        case .heading, .label: .semibold
        case .body, .small: .regular
        }
    }
}

extension View {
    func textStyle(_ style: TextStyle) -> some View { modifier(ScaledText(style: style)) }
}

private struct ScaledText: ViewModifier {
    @Environment(\.textScale) private var scale
    let style: TextStyle

    func body(content: Content) -> some View {
        content
            .font(.system(size: style.size * scale, weight: style.weight))
            // Vietnamese letters carry their marks above and below.
            .lineSpacing(style == .body || style == .small ? 4 : 0)
    }
}

/// How much larger than usual the user wants text on this Mac (System Settings > Accessibility > Display > Text size).
/// macOS only applies that to some of Apple's own apps and offers other apps no way to ask, so this reads the setting.
/// If it is ever kept in another way, the text stays as it is now, which is large already.
enum TextScale {
    static var current: CGFloat {
        let key = "FontSizeCategory"
        // Launching with `-FontSizeCategory '{global = AX1;}'` tries out a size without touching the Mac's setting.
        let setting = UserDefaults.standard.dictionary(forKey: key)
            ?? CFPreferencesCopyAppValue(key as CFString, "com.apple.universalaccess" as CFString) as? [String: Any]
        return scale(for: setting?["global"] as? String)
    }

    /// Goes less far than for the small text of other apps.
    static func scale(for category: String?) -> CGFloat {
        switch category?.replacing("UICTContentSizeCategory", with: "").replacing("Accessibility", with: "AX") {
        case "XL": 1.1
        case "XXL": 1.2
        case "XXXL": 1.3
        case "AX1", "AXM": 1.4
        case "AX2", "AX3", "AX4", "AX5", "AXL", "AXXL", "AXXXL", "AXXXXL": 1.5
        default: 1
        }
    }

    /// The largest sizes need a larger window, or the buttons would push each other out of sight. In the smallest one text
    /// is a fifth larger than usual.
    static func fitting(_ scale: CGFloat, in window: CGSize) -> CGFloat {
        min(scale, max(1.2, min(window.width / 800, window.height / 560)))
    }
}

extension EnvironmentValues {
    @Entry var textScale: CGFloat = 1
    /// Whether the window is so low that everything around the video has to be closer together.
    @Entry var isCompact = false
}

/// A colour for light and one for dark appearance.
struct Shade: Sendable {
    let light: UInt32
    let dark: UInt32

    var color: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            func part(_ shift: UInt32) -> CGFloat { CGFloat(value >> shift & 0xFF) / 255 }
            return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
        })
    }
}

/// Text on its own ground has a contrast of at least 7:1, which is recommended for low vision, and 4.5:1 on a button that
/// cannot be pressed. Edges of things that can be used have at least 3:1. `StyleTests` measures all of them.
enum Palette {
    static let canvas = Shade(light: 0xF7F6F2, dark: 0x1E1F22)
    static let surface = Shade(light: 0xFFFFFF, dark: 0x2A2C31)
    static let ink = Shade(light: 0x1C1C1E, dark: 0xF2F2F0)
    static let quietInk = Shade(light: 0x55534D, dark: 0xC2C3C7)
    static let edge = Shade(light: 0x85827A, dark: 0x8A8D94)
    /// Around cards, where the contents tell enough.
    static let quietEdge = Shade(light: 0xB9B6AE, dark: 0x5A5D64)

    static let onFill = Shade(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let primary = Shade(light: 0x05479E, dark: 0x1B52A6)
    static let keep = Shade(light: 0x085929, dark: 0x0F6130)
    static let stop = Shade(light: 0x8C1A14, dark: 0x9C231C)
    /// Around the ones above. In the dark they would hardly stand out otherwise.
    static let fillEdge = Shade(light: 0x1C1C1E, dark: 0x9DA7B8)
    static let disabledFill = Shade(light: 0xE6E4DE, dark: 0x3A3D43)
    static let disabledInk = Shade(light: 0x5F5D57, dark: 0xB4B6BB)

    static let warning = Shade(light: 0xFFF1D0, dark: 0x3B2E12)
    static let warningInk = Shade(light: 0x6B4200, dark: 0xFFD98A)
    static let warningEdge = Shade(light: 0x9A6200, dark: 0xC99A3A)
    static let removeInk = Shade(light: 0x9B1C1C, dark: 0xFFA59D)

    static let track = Shade(light: 0xD9D7D0, dark: 0x3A3D43)
    static let kept = Shade(light: 0x178A44, dark: 0x4CC077)
}

/// Large, high-contrast, always labeled in words. Tab reaches it, and Space or Return presses it on every Mac;
/// a plain SwiftUI button only does that after the user turns on a setting for it.
struct BigButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool
    let kind: BigButtonLook.Kind
    /// For a column of buttons that should all be equally wide.
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(BigButtonLook(kind: kind, fillsWidth: fillsWidth))
            .focusable(false)
            .overlay {
                if isFocused { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.ink.color, lineWidth: 3).padding(-6) }
            }
            .focusable(isEnabled)
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.space, .return]) { _ in configuration.trigger(); return .handled }
    }
}

struct BigButtonLook: ButtonStyle {
    enum Kind { case primary, keep, stop, plain, remove, step }
    let kind: Kind
    let fillsWidth: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isCompact) private var isCompact

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        configuration.label
            .textStyle(kind == .step ? .small : .label)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, kind == .step ? 12 : 16).padding(.vertical, 6)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: kind == .step ? 40 : isCompact ? 44 : fill == nil ? 46 : 52)
            .foregroundStyle((isEnabled ? ink : Palette.disabledInk).color)
            .background((isEnabled ? fill ?? Palette.surface : Palette.disabledFill).color, in: shape)
            .overlay { if isEnabled { shape.strokeBorder((fill == nil ? Palette.edge : Palette.fillEdge).color, lineWidth: 1.5) } }
            .contentShape(shape)
            .brightness(configuration.isPressed ? -0.12 : 0)
    }

    private var ink: Shade {
        switch kind {
        case .primary, .keep, .stop: Palette.onFill
        case .plain, .step: Palette.ink
        case .remove: Palette.removeInk
        }
    }

    private var fill: Shade? {
        switch kind {
        case .primary: Palette.primary
        case .keep: Palette.keep
        case .stop: Palette.stop
        case .plain, .remove, .step: nil
        }
    }
}

extension PrimitiveButtonStyle where Self == BigButtonStyle {
    static func big(_ kind: BigButtonLook.Kind = .plain, fillsWidth: Bool = false) -> BigButtonStyle {
        BigButtonStyle(kind: kind, fillsWidth: fillsWidth)
    }
}

/// Something that needs a look. Told by its sign and its words, not only by its colour.
struct Warning: View {
    let text: Text

    var body: some View {
        Label { text } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .textStyle(.label)
            .foregroundStyle(Palette.warningInk.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Palette.warning.color, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.warningEdge.color))
    }
}

extension View {
    func card() -> some View {
        background(Palette.surface.color, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.quietEdge.color))
    }
}

/// Moves things on screen, unless the user has asked the Mac for less motion. VoiceOver needs them in their place at once.
@MainActor func animated(_ animation: Animation = .default, _ body: () -> Void) {
    let mac = NSWorkspace.shared
    withAnimation(mac.accessibilityDisplayShouldReduceMotion || mac.isVoiceOverEnabled ? nil : animation, body)
}

extension CMTime {
    /// "2 minutes, 15 seconds", never less than one second.
    var inWords: String { words(atLeast: 1) }

    func words(atLeast least: Double) -> String {
        Duration.seconds(max(least, seconds.rounded()))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(.app))
    }

    /// "2:15", as on any player. Rounded like the words, so that both say the same.
    var onTheClock: String {
        let time = Duration.seconds(max(0, seconds.rounded()))
        return time.formatted(time >= .seconds(3600) ? .time(pattern: .hourMinuteSecond) : .time(pattern: .minuteSecond))
    }
}

extension ClipProblem {
    var message: LocalizedStringKey {
        switch self {
        case .unreadable: "This photo or video cannot be opened. It may be damaged."
        case .missing: "This photo or video is no longer where it was. It may have been moved or deleted."
        case .noAccess: "This Mac does not let the app open this photo or video."
        case .notOnThisMac: "This photo or video is not on this Mac yet. It is still stored online. Open its folder in Finder, then click the cloud next to its name to download it."
        case .unsupported: "This kind of video cannot be used yet."
        case .anotherVideo: "This is not the same video as before. All of it is kept now, so please pick the parts once more."
        case .stuck: "This photo or video took too long to open. Its disk may be slow, or not connected any more. Try again later."
        case .notTried: "This photo or video was not tried, because the ones before it took too long. Choose it again later."
        case .notHandedOver: "This photo or video could not be fetched from the Photos app. It may only be stored in iCloud. Open it once in the Photos app, wait until it is clear, then choose it here again."
        case .offline: "This photo or video is only stored in iCloud, and there is no internet connection right now. Choose it again when you are back online."
        case .noAnswer: "This photo or video took too long to arrive. The internet may be slow. Try again later, or open it in the Photos app first."
        case .noRoom: "There is not enough free space on this Mac for this photo or video. Empty the Trash, then choose it again."
        case .tooMuch: "This is more than the app can keep at once. Save this video first, then make another one with the rest."
        case .tooLarge: "This video is larger than the app can keep. Please choose a shorter one."
        case .roomTaken: "There is no room for it, because the app still keeps the photos and videos of another video."
        case .roomAgain: "There was no room for it as long as your last video was kept. There is more room now, so please choose it again."
        case .anotherPhoto: "This is not the same photo as before. The photo you choose will stay in the same place and be shown for the same length of time."
        }
    }
}

/// The photo, or a still from the video, shown while the user looks for the right one.
struct Thumbnail: View {
    private let time: CMTime
    private let picture: @Sendable () async throws -> CGImage
    @State private var image: CGImage?

    init(clip: Clip, time: CMTime = .zero) {
        self.time = time
        picture = { try await clip.thumbnail(at: time) }
    }

    init(of video: SavedVideo) {
        time = .zero
        picture = { try await video.poster() }
    }

    var body: some View {
        ZStack {
            Color.black
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 8))
        .task(id: time) { image = try? await picture() }
        .accessibilityHidden(true)
    }
}
