import CoreMedia
import EditorCore
import SwiftUI

extension Font {
    static let bigTitle = Font.system(size: 32, weight: .bold)
    static let bigHeading = Font.system(size: 23, weight: .semibold)
    static let bigBody = Font.system(size: 20)
}

/// Large, high-contrast, always labeled in words. Tab reaches it and Space presses it on every Mac;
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
                if isFocused { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary, lineWidth: 3).padding(-6) }
            }
            .focusable(isEnabled)
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(.space) { configuration.trigger(); return .handled }
    }
}

struct BigButtonLook: ButtonStyle {
    enum Kind { case primary, keep, stop, plain }
    let kind: Kind
    let fillsWidth: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        configuration.label
            .font(.system(size: 20, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 18)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 48)
            .foregroundStyle(fill == nil ? Color.primary : .white)
            .background(fill ?? Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(fill == nil ? 0.55 : 0), lineWidth: 1.5))
            .contentShape(shape)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .opacity(isEnabled ? 1 : 0.4)
    }

    /// White text on each of these is well above the 7:1 contrast recommended for low vision.
    private var fill: Color? {
        switch kind {
        case .primary: Color(red: 0.02, green: 0.28, blue: 0.62)
        case .keep: Color(red: 0.03, green: 0.35, blue: 0.16)
        case .stop: Color(red: 0.55, green: 0.10, blue: 0.08)
        case .plain: nil
        }
    }
}

extension PrimitiveButtonStyle where Self == BigButtonStyle {
    static func big(_ kind: BigButtonLook.Kind = .plain, fillsWidth: Bool = false) -> BigButtonStyle {
        BigButtonStyle(kind: kind, fillsWidth: fillsWidth)
    }
}

extension CMTime {
    /// "2 minutes, 15 seconds", never less than one second.
    var inWords: String {
        Duration.seconds(max(1, seconds.rounded()))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(.app))
    }
}

extension ClipProblem {
    var message: LocalizedStringKey {
        switch self {
        case .unreadable: "This video cannot be opened. It may be damaged."
        case .missing: "This video is no longer where it was. It may have been moved or deleted."
        case .notOnThisMac: "This video is not on this Mac yet. It is still stored online."
        case .upright: "This video was filmed upright. For now, only videos filmed sideways can be used."
        case .unsupported: "This kind of video cannot be used yet."
        }
    }
}

/// A still from the video, shown while the user looks for the right one.
struct Thumbnail: View {
    let clip: Clip
    var time = CMTime.zero
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 8))
        .task(id: time) { image = try? await clip.thumbnail(at: time) }
        .accessibilityHidden(true)
    }
}
