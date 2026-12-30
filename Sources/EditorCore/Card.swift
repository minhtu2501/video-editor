import CoreImage
import CoreText
import Foundation

/// Words on a picture of their own, at the start or at the end of the video.
public struct Card: Sendable {
    let text: String
    let backdrop: Look.Backdrop
    /// A small picture from next to the card, for the soft backdrop.
    let neighbor: CGImage?
    let size: CGSize
    let accent: Look.Accent?

    public init(text: String, backdrop: Look.Backdrop, neighbor: CGImage?, size: CGSize, accent: Look.Accent? = nil) {
        self.text = Look.shown(text)
        self.backdrop = backdrop
        self.neighbor = neighbor
        self.size = size
        self.accent = accent
    }

    /// The card as it will be in the video, to be shown while the words are typed.
    public func image() -> CGImage? {
        guard let picture = try? picture(with: CIContext(options: Composer.untouchedColors)), let colors = StoredColors.ordinary.colorSpace else { return nil }
        let image = CIImage(cvPixelBuffer: picture, options: [.colorSpace: colors])
        return CIContext().createCGImage(image, from: image.extent)
    }

    /// The card in the colours of ordinary video.
    func picture(with context: CIContext) throws -> CVPixelBuffer {
        let frame = CGRect(origin: .zero, size: size), result = try Self.empty(size)
        if backdrop == .soft, let neighbor {
            // Shrunk first, which also turns its colours into ordinary ones.
            let scale = max(size.width / CGFloat(neighbor.width), size.height / CGFloat(neighbor.height)) / 4
            let small = try Self.empty(CGSize(width: size.width / 4, height: size.height / 4))
            try Self.draw(into: small) { canvas, whole in
                canvas.interpolationQuality = .high
                canvas.setFillColor(gray: 0, alpha: 1)
                canvas.fill(whole)
                canvas.draw(neighbor, in: CGRect(x: 0, y: 0, width: CGFloat(neighbor.width) * scale, height: CGFloat(neighbor.height) * scale)
                    .offsetBy(dx: (whole.width - CGFloat(neighbor.width) * scale) / 2, dy: (whole.height - CGFloat(neighbor.height) * scale) / 2))
            }
            let picture = CIImage(cvPixelBuffer: small, options: [.colorSpace: NSNull()])
            // Darker than beside a picture, so that the words stand out from anything.
            context.render(Composer.softened(picture, filling: frame, light: 0.45), to: result, bounds: frame, colorSpace: nil)
        }
        try Self.draw(into: result) { canvas, whole in
            if backdrop != .soft || neighbor == nil {
                canvas.setFillColor(backdrop.color)
                canvas.fill(whole)
            }
            accent?.draw(on: canvas, whole.size)
            if backdrop == .soft { canvas.setShadow(offset: .zero, blur: size.width / 100, color: CGColor(gray: 0, alpha: 0.6)) }
            let (words, area) = layout()
            CTFrameDraw(CTFramesetterCreateFrame(words, CFRange(), CGPath(rect: area, transform: nil), nil), canvas)
        }
        return result
    }

    /// A drawing needs some of it for itself.
    private var room: CGSize {
        accent == nil ? CGSize(width: size.width * 0.84, height: size.height * 0.72) : CGSize(width: size.width * 0.74, height: size.height * 0.56)
    }

    /// As large as the words allow, in lines of about the same length, in the middle.
    func layout() -> (words: CTFramesetter, area: CGRect) {
        var points = min(size.width, size.height) / 9, words = words(points)
        while points > 40, !fits(words, in: room) { points *= 0.94; words = self.words(points) }

        // The narrowest that needs no more lines. Otherwise a single word could be left over for the last one.
        let lines = lines(words, width: room.width).count
        var narrow = room.width / 3, wide = room.width
        while wide - narrow > 4 {
            let middle = (narrow + wide) / 2
            if self.lines(words, width: middle).count > lines || !holdsWords(words, width: middle) { narrow = middle } else { wide = middle }
        }
        let height = CTFramesetterSuggestFrameSizeWithConstraints(words, CFRange(), nil, CGSize(width: wide, height: .infinity), nil).height.rounded(.up) + 2
        return (words, CGRect(x: (size.width - wide) / 2, y: (size.height - height) / 2, width: wide, height: height))
    }

    /// At most four lines, and no word cut in two. Very long words, or many wide ones, may not fit like that however small they
    /// are. They stay large enough to read instead, and take more lines or go on in the next one.
    private func fits(_ words: CTFramesetter, in room: CGSize) -> Bool {
        lines(words, width: room.width).count <= 4 && holdsWords(words, width: room.width)
            && CTFramesetterSuggestFrameSizeWithConstraints(words, CFRange(), nil, CGSize(width: room.width, height: .infinity), nil).height <= room.height
    }

    func lines(_ words: CTFramesetter, width: CGFloat) -> [String] {
        let frame = CTFramesetterCreateFrame(words, CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 100_000), transform: nil), nil)
        return (CTFrameGetLines(frame) as! [CTLine]).map {
            let range = CTLineGetStringRange($0)
            return (text as NSString).substring(with: NSRange(location: range.location, length: range.length))
        }
    }

    /// Whether every line but the last ends between two words.
    private func holdsWords(_ words: CTFramesetter, width: CGFloat) -> Bool {
        lines(words, width: width).dropLast().allSatisfy { $0.last?.isWhitespace == true || $0.last == "-" }
    }

    private func words(_ points: CGFloat) -> CTFramesetter {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, points, "vi" as CFString)!
        // Vietnamese letters carry marks above and below, which must not touch those of the next line.
        var alignment = CTTextAlignment.center, height: CGFloat = 1.18
        let style = withUnsafePointer(to: &alignment) { alignment in
            withUnsafePointer(to: &height) { height in
                CTParagraphStyleCreate([
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignment),
                    CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: MemoryLayout<CGFloat>.size, value: height),
                ], 2)
            }
        }
        return CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): backdrop == .cream ? CGColor(srgbRed: 0.17, green: 0.15, blue: 0.13, alpha: 1) : CGColor(gray: 1, alpha: 1),
        ]))
    }

    private static func empty(_ size: CGSize) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { throw ClipProblem.unreadable }
        return buffer
    }

    private static func draw(into buffer: CVPixelBuffer, _ body: (CGContext, CGRect) throws -> Void) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let colors = StoredColors.ordinary.colorSpace,
              let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colors,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw ClipProblem.unreadable }
        try body(canvas, CGRect(x: 0, y: 0, width: width, height: height))
    }
}

extension Look.Backdrop {
    /// For the soft one, what stands in while there is no picture to blur.
    public var color: CGColor {
        switch self {
        case .soft, .slate: CGColor(srgbRed: 0x1E / 255, green: 0x24 / 255, blue: 0x2B / 255, alpha: 1)
        case .cream: CGColor(srgbRed: 0xF4 / 255, green: 0xEF / 255, blue: 0xE6 / 255, alpha: 1)
        case .black: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        }
    }
}
