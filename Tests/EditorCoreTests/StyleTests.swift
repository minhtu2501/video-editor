import Foundation
import Testing
@testable import VideoEditor

struct StyleTests {
    /// As defined by the Web Content Accessibility Guidelines.
    private static func contrast(_ one: UInt32, _ other: UInt32) -> Double {
        func light(_ color: UInt32) -> Double {
            func part(_ shift: UInt32) -> Double {
                let value = Double(color >> shift & 0xFF) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * part(16) + 0.7152 * part(8) + 0.0722 * part(0)
        }
        let both = [light(one), light(other)].sorted()
        return (both[1] + 0.05) / (both[0] + 0.05)
    }

    private static let pairs: [(name: String, front: Shade, back: Shade, least: Double)] = [
        ("text on the window", Palette.ink, Palette.canvas, 7), ("text on a card", Palette.ink, Palette.surface, 7),
        ("quiet text on the window", Palette.quietInk, Palette.canvas, 7), ("quiet text on a card", Palette.quietInk, Palette.surface, 7),
        ("main button", Palette.onFill, Palette.primary, 7), ("keep button", Palette.onFill, Palette.keep, 7),
        ("stop button", Palette.onFill, Palette.stop, 7), ("remove button", Palette.removeInk, Palette.surface, 7),
        ("button that cannot be pressed", Palette.disabledInk, Palette.disabledFill, 4.5),
        ("warning", Palette.warningInk, Palette.warning, 7), ("text on a warning", Palette.ink, Palette.warning, 7),
        ("edge of a button on the window", Palette.edge, Palette.canvas, 3), ("edge of a button on a card", Palette.edge, Palette.surface, 3),
        ("edge of a filled button", Palette.fillEdge, Palette.canvas, 3), ("edge of a warning", Palette.warningEdge, Palette.canvas, 3),
        ("edge of a warning inside", Palette.warningEdge, Palette.warning, 3), ("kept part on the bar", Palette.kept, Palette.track, 3),
    ]

    @Test func everythingStandsOutInLightAndDark() {
        #expect((Self.contrast(0, 0xFFFFFF) - 21).magnitude < 0.001)
        for pair in Self.pairs {
            let light = Self.contrast(pair.front.light, pair.back.light), dark = Self.contrast(pair.front.dark, pair.back.dark)
            print("contrast, \(pair.name): \(light.formatted(.number.precision(.fractionLength(2)))) light, \(dark.formatted(.number.precision(.fractionLength(2)))) dark")
            #expect(min(light, dark) >= pair.least, "\(pair.name)")
        }
    }

    /// However macOS spells the sizes.
    @Test func textGrowsWithTheSettingOfTheMacAndNeverShrinks() {
        let sizes = ["XS", "S", "M", "L", "XL", "XXL", "XXXL", "AX1", "AX2", "AX3", "AX4", "AX5"].map(TextScale.scale)
        #expect(sizes == sizes.sorted())
        #expect(sizes.first == 1 && sizes.last == 1.5)
        #expect(TextScale.scale(for: "UICTContentSizeCategoryAccessibilityM") == TextScale.scale(for: "AX1"))
        #expect([nil, "DEFAULT", "something new"].map(TextScale.scale) == [1, 1, 1])
    }

    @Test func textOnlyGrowsAsFarAsTheWindowHasRoom() {
        let smallest = CGSize(width: 1000, height: 540), usual = CGSize(width: 1200, height: 820), narrow = CGSize(width: 1000, height: 1200)
        #expect([1, 1.1, 1.5].map { TextScale.fitting($0, in: smallest) } == [1, 1.1, 1.2])
        #expect([1, 1.1, 1.5].map { TextScale.fitting($0, in: narrow) } == [1, 1.1, 1.25])
        #expect(TextScale.fitting(1.4, in: usual) == 1.4)
        #expect(TextScale.fitting(1.5, in: CGSize(width: 1400, height: 900)) == 1.5)
    }
}
