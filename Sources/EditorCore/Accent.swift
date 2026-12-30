import CoreGraphics
import Foundation

extension Look {
    /// A small drawing around the words at the start and at the end. All of it is drawn here, from nothing but lines and curves.
    public enum Accent: String, Codable, CaseIterable, Sendable {
        /// Balloons and bits of paper in the air.
        case balloons
        /// The sun over some waves, and a paper plane on its way.
        case journey
        /// Peach blossom, as in the north of Vietnam at Tet, and yellow apricot blossom, as in the south.
        case blossoms
    }
}

extension Look.Accent {
    /// Stays near the edges, so that there is room for the words in the middle, see `Card.room`.
    func draw(on canvas: CGContext, _ size: CGSize) {
        canvas.saveGState()
        defer { canvas.restoreGState() }
        switch self {
        case .balloons: Self.drawBalloons(canvas, size)
        case .journey: Self.drawJourney(canvas, size)
        case .blossoms: Self.drawBlossoms(canvas, size)
        }
    }

    private static func color(_ code: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(code >> 16 & 0xFF) / 255, green: CGFloat(code >> 8 & 0xFF) / 255, blue: CGFloat(code & 0xFF) / 255, alpha: alpha)
    }

    // MARK: Birthday

    private static func drawBalloons(_ canvas: CGContext, _ size: CGSize) {
        let unit = min(size.width, size.height), colors: [UInt32] = [0xE8505B, 0xF2B134, 0x3FA7D6, 0x59B37A, 0xB07CC6]
        // How far from the side and from the bottom, and how large.
        for (number, balloon) in [(0.10, 0.36, 0.072), (0.055, 0.22, 0.058), (0.165, 0.20, 0.06)].enumerated() {
            for isRight in [false, true] {
                let x = unit * balloon.0, radius = unit * balloon.2 * (isRight ? 0.95 : 1)
                let middle = CGPoint(x: isRight ? size.width - x : x, y: unit * (balloon.1 + (isRight ? 0.03 : 0)))
                drawBalloon(canvas, at: middle, radius, color(colors[(number + (isRight ? 3 : 0)) % colors.count]), leaning: isRight ? 1 : -1)
            }
        }
        // Always the same ones: the preview and the video must not differ. Between them there is room in the upper part.
        for number in 0..<34 {
            let across = (Double(number) * 0.618).truncatingRemainder(dividingBy: 1), down = (Double(number) * 0.367).truncatingRemainder(dividingBy: 1)
            canvas.saveGState()
            canvas.translateBy(x: size.width * (0.02 + 0.96 * across), y: size.height - unit * (0.02 + 0.13 * down))
            canvas.rotate(by: Double(number) * 1.9)
            canvas.setFillColor(color(colors[number % colors.count]))
            let long = unit * 0.02, wide = unit * 0.009
            if number % 3 == 0 { canvas.fillEllipse(in: CGRect(x: -wide * 0.7, y: -wide * 0.7, width: wide * 1.4, height: wide * 1.4)) }
            else { canvas.fill(CGRect(x: -long / 2, y: -wide / 2, width: long, height: wide)) }
            canvas.restoreGState()
        }
    }

    private static func drawBalloon(_ canvas: CGContext, at middle: CGPoint, _ radius: CGFloat, _ color: CGColor, leaning side: CGFloat) {
        let low = CGPoint(x: middle.x, y: middle.y - radius * 1.28)
        canvas.setStrokeColor(Self.color(0x9A948A))
        canvas.setLineWidth(max(1.5, radius * 0.035))
        canvas.move(to: low)
        canvas.addCurve(to: CGPoint(x: low.x - side * radius * 0.3, y: -radius), control1: CGPoint(x: low.x + side * radius * 0.5, y: low.y * 0.65),
                        control2: CGPoint(x: low.x - side * radius * 0.7, y: low.y * 0.35))
        canvas.strokePath()
        canvas.setFillColor(color)
        // Wider above than below.
        let shape = CGMutablePath(), top = middle.y + radius * 1.12
        shape.move(to: CGPoint(x: middle.x, y: top))
        for turn in [1.0, -1.0] {
            shape.move(to: CGPoint(x: middle.x, y: top))
            shape.addCurve(to: CGPoint(x: middle.x + turn * radius, y: middle.y + radius * 0.1), control1: CGPoint(x: middle.x + turn * radius * 0.58, y: top),
                           control2: CGPoint(x: middle.x + turn * radius, y: middle.y + radius * 0.68))
            shape.addCurve(to: CGPoint(x: middle.x, y: middle.y - radius * 1.18), control1: CGPoint(x: middle.x + turn * radius, y: middle.y - radius * 0.55),
                           control2: CGPoint(x: middle.x + turn * radius * 0.42, y: middle.y - radius * 1.02))
            shape.closeSubpath()
        }
        shape.addLines(between: [CGPoint(x: low.x - radius * 0.14, y: low.y - radius * 0.02), CGPoint(x: low.x + radius * 0.14, y: low.y - radius * 0.02), CGPoint(x: low.x, y: low.y + radius * 0.2)])
        shape.closeSubpath()
        canvas.addPath(shape)
        canvas.fillPath()
        canvas.saveGState()
        canvas.translateBy(x: middle.x - radius * 0.42, y: middle.y + radius * 0.5)
        canvas.rotate(by: -0.6)
        canvas.setFillColor(gray: 1, alpha: 0.4)
        canvas.fillEllipse(in: CGRect(x: -radius * 0.12, y: -radius * 0.24, width: radius * 0.24, height: radius * 0.48))
        canvas.restoreGState()
    }

    // MARK: Travel

    private static func drawJourney(_ canvas: CGContext, _ size: CGSize) {
        let unit = min(size.width, size.height)
        // The sun goes down behind the waves.
        let sun = CGPoint(x: size.width - unit * 0.24, y: unit * 0.115), radius = unit * 0.075
        canvas.setFillColor(color(0xF5A742))
        canvas.fillEllipse(in: CGRect(x: sun.x - radius, y: sun.y - radius, width: radius * 2, height: radius * 2))
        canvas.setStrokeColor(color(0xF5A742))
        canvas.setLineCap(.round)
        canvas.setLineWidth(unit * 0.008)
        for ray in 0...6 {
            let angle = Double(ray) * .pi / 6, from = radius * 1.28, to = radius * 1.55
            canvas.move(to: CGPoint(x: sun.x + cos(angle) * from, y: sun.y + sin(angle) * from))
            canvas.addLine(to: CGPoint(x: sun.x + cos(angle) * to, y: sun.y + sin(angle) * to))
        }
        canvas.strokePath()
        for (number, wave) in [(0.105, 0x5FB6C9), (0.07, 0x3C93AE), (0.035, 0x236F8E)].enumerated() {
            let long = unit * 0.24, high = unit * 0.013, middle = unit * wave.0, start = -long * (0.25 + 0.31 * CGFloat(number))
            canvas.setFillColor(color(UInt32(wave.1)))
            canvas.move(to: CGPoint(x: start, y: 0))
            canvas.addLine(to: CGPoint(x: start, y: middle))
            var x = start, isUp = true
            while x < size.width {
                canvas.addQuadCurve(to: CGPoint(x: x + long / 2, y: middle), control: CGPoint(x: x + long / 4, y: middle + (isUp ? 2 : -2) * high))
                x += long / 2
                isUp.toggle()
            }
            canvas.addLine(to: CGPoint(x: x, y: 0))
            canvas.closePath()
            canvas.fillPath()
        }
        // The way that the plane has come.
        let nose = CGPoint(x: unit * 0.50, y: size.height - unit * 0.055)
        canvas.setStrokeColor(color(0x9FB4BF))
        canvas.setLineWidth(unit * 0.006)
        canvas.setLineDash(phase: 0, lengths: [unit * 0.016, unit * 0.018])
        canvas.move(to: CGPoint(x: -unit * 0.02, y: size.height - unit * 0.20))
        canvas.addCurve(to: CGPoint(x: nose.x - unit * 0.12, y: nose.y - unit * 0.035), control1: CGPoint(x: unit * 0.10, y: size.height - unit * 0.02),
                        control2: CGPoint(x: unit * 0.22, y: size.height - unit * 0.18))
        canvas.strokePath()
        canvas.translateBy(x: nose.x, y: nose.y)
        canvas.rotate(by: 0.28)
        func fill(_ points: [(Double, Double)], _ code: UInt32) {
            canvas.setFillColor(color(code))
            canvas.addLines(between: points.map { CGPoint(x: $0.0 * unit, y: $0.1 * unit) })
            canvas.closePath()
            canvas.drawPath(using: .fillStroke)
        }
        // On a light background nobody would see it otherwise.
        canvas.setLineDash(phase: 0, lengths: [])
        canvas.setLineJoin(.round)
        canvas.setLineWidth(unit * 0.0025)
        canvas.setStrokeColor(color(0x7F9BA8))
        fill([(0, 0), (-0.12, 0.035), (-0.085, 0)], 0xF7FAFB)
        fill([(0, 0), (-0.085, 0), (-0.088, -0.045)], 0xB9CDD6)
        fill([(0, 0), (-0.088, -0.045), (-0.062, -0.008)], 0x8FAAB6)
    }

    // MARK: Tet

    private static func drawBlossoms(_ canvas: CGContext, _ size: CGSize) {
        let unit = min(size.width, size.height)
        // Seen from the upper right corner, and then the same turned around for the lower left one.
        let flowers = [(0.045, 0.335, 0.044), (0.075, 0.215, 0.058), (0.155, 0.135, 0.053), (0.255, 0.105, 0.046), (0.135, 0.045, 0.040), (0.365, 0.060, 0.040), (0.02, 0.09, 0.034)]
        let buds = [(0.055, 0.425), (0.315, 0.140), (0.445, 0.050), (0.475, 0.028), (0.215, 0.050)]
        for isApricot in [false, true] {
            canvas.saveGState()
            if isApricot { canvas.rotate(by: .pi) } else { canvas.translateBy(x: size.width, y: size.height) }
            // To the left and down from the corner.
            canvas.scaleBy(x: -unit, y: -unit)
            canvas.setStrokeColor(color(0x8A6248))
            canvas.setLineCap(.round)
            func twig(_ width: Double, _ from: (Double, Double), _ over: (Double, Double), _ to: (Double, Double)) {
                canvas.setLineWidth(width)
                canvas.move(to: CGPoint(x: from.0, y: from.1))
                canvas.addQuadCurve(to: CGPoint(x: to.0, y: to.1), control: CGPoint(x: over.0, y: over.1))
                canvas.strokePath()
            }
            twig(0.014, (-0.03, 0.30), (0.05, 0.17), (0.17, 0.12))
            twig(0.009, (0.16, 0.124), (0.28, 0.085), (0.475, 0.03))
            twig(0.007, (0.01, 0.245), (0.06, 0.31), (0.055, 0.42))
            twig(0.006, (0.07, 0.175), (0.09, 0.09), (0.215, 0.052))
            twig(0.006, (0.24, 0.095), (0.28, 0.13), (0.315, 0.138))
            twig(0.006, (0.02, 0.22), (0.03, 0.15), (0.02, 0.09))
            let petal: UInt32 = isApricot ? 0xF7C52B : 0xF193AC, inner: UInt32 = isApricot ? 0xE39A12 : 0xD9476F
            for bud in buds {
                canvas.setFillColor(color(isApricot ? 0x7FA65A : inner))
                canvas.fillEllipse(in: CGRect(x: bud.0 - 0.0105, y: bud.1 - 0.0105, width: 0.021, height: 0.021))
                canvas.setFillColor(color(petal))
                canvas.fillEllipse(in: CGRect(x: bud.0 - 0.006, y: bud.1 - 0.0085, width: 0.014, height: 0.014))
            }
            for (number, flower) in flowers.enumerated() {
                drawFlower(canvas, at: CGPoint(x: flower.0, y: flower.1), flower.2, turned: Double(number) * 0.7, color(petal), color(inner))
            }
            canvas.restoreGState()
        }
    }

    private static func drawFlower(_ canvas: CGContext, at middle: CGPoint, _ radius: CGFloat, turned: Double, _ petal: CGColor, _ inner: CGColor) {
        canvas.saveGState()
        canvas.translateBy(x: middle.x, y: middle.y)
        canvas.rotate(by: turned)
        for _ in 0..<5 {
            canvas.rotate(by: 2 * .pi / 5)
            canvas.addEllipse(in: CGRect(x: radius * 0.12, y: -radius * 0.38, width: radius * 0.88, height: radius * 0.76))
            canvas.setFillColor(petal)
            canvas.setStrokeColor(inner.copy(alpha: 0.55)!)
            canvas.setLineWidth(radius * 0.035)
            canvas.drawPath(using: .fillStroke)
        }
        canvas.setStrokeColor(inner)
        canvas.setFillColor(inner)
        canvas.setLineWidth(radius * 0.035)
        for _ in 0..<10 {
            canvas.rotate(by: 2 * .pi / 10)
            canvas.move(to: .zero)
            canvas.addLine(to: CGPoint(x: radius * 0.42, y: 0))
            canvas.strokePath()
            canvas.fillEllipse(in: CGRect(x: radius * 0.40, y: -radius * 0.045, width: radius * 0.09, height: radius * 0.09))
        }
        canvas.fillEllipse(in: CGRect(x: -radius * 0.13, y: -radius * 0.13, width: radius * 0.26, height: radius * 0.26))
        canvas.restoreGState()
    }
}
