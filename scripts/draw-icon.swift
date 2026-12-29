// Draws the app's icon: a photo and a video that become one film. Run it after changing the drawing:
//     swift scripts/draw-icon.swift Sources/VideoEditor/Resources/AppIcon.icns
import AppKit

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// All measures are for a picture 1024 points wide.
func draw(in context: CGContext) {
    func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil) }
    func fill(_ path: CGPath, _ hex: UInt32, shadow: CGFloat = 0) {
        context.saveGState()
        if shadow > 0 { context.setShadow(offset: CGSize(width: 0, height: -shadow * context.ctm.a / 2), blur: shadow * context.ctm.a, color: CGColor(gray: 0, alpha: 0.35)) }
        context.addPath(path)
        context.setFillColor(color(hex))
        context.fillPath()
        context.restoreGState()
    }
    func shade(_ path: CGPath, from top: UInt32, to bottom: UInt32) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        let box = path.boundingBox
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
        context.restoreGState()
    }

    // The ground, in the shape and size macOS uses for icons.
    let ground = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    fill(ground, 0xF2A93B, shadow: 20)
    shade(ground, from: 0xFFD56B, to: 0xF08A24)

    // The photo behind: sky, sun and a hill, tilted as if put down by hand.
    context.saveGState()
    context.translateBy(x: 430, y: 600)
    context.rotate(by: 0.16)
    let photo = rounded(CGRect(x: -245, y: -190, width: 490, height: 380), 44)
    fill(photo, 0xFFFDF6, shadow: 22)
    let picture = CGPath(rect: CGRect(x: -207, y: -152, width: 414, height: 304), transform: nil)
    shade(picture, from: 0x7CC4F2, to: 0xD9F0FB)
    context.addPath(picture)
    context.clip()
    fill(CGPath(ellipseIn: CGRect(x: -170, y: 20, width: 104, height: 104), transform: nil), 0xFFE27A)
    fill(CGPath(ellipseIn: CGRect(x: -330, y: -420, width: 620, height: 420), transform: nil), 0x5DAE62)
    context.restoreGState()

    // The video in front.
    let video = rounded(CGRect(x: 300, y: 215, width: 520, height: 390), 64)
    fill(video, 0xFFFFFF, shadow: 30)
    shade(rounded(CGRect(x: 324, y: 239, width: 472, height: 342), 44), from: 0x1D63C4, to: 0x05479E)
    let corner: CGFloat = 26, middle = CGPoint(x: 572, y: 410)
    let points = [CGPoint(x: -78, y: 104), CGPoint(x: 108, y: 0), CGPoint(x: -78, y: -104)]
        .map { CGPoint(x: middle.x + $0.x, y: middle.y + $0.y) }
    let triangle = CGMutablePath()
    triangle.move(to: CGPoint(x: points[0].x, y: middle.y))
    for index in 0..<3 { triangle.addArc(tangent1End: points[index], tangent2End: points[(index + 1) % 3], radius: corner) }
    triangle.closeSubpath()
    fill(triangle, 0xFFFFFF)
}

let arguments = CommandLine.arguments
guard arguments.count == 2, arguments[1].hasSuffix(".icns") else { fatalError("Say where the .icns file goes.") }
let folder = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
// macOS makes the smaller sizes from these. Of its own accord it would put small pictures into a grey frame.
for points in [128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(in: context)
        let picture = NSBitmapImageRep(cgImage: context.makeImage()!)
        try picture.representation(using: .png, properties: [:])!
            .write(to: folder.appending(path: "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}
let tool = Process()
tool.executableURL = URL(filePath: "/usr/bin/iconutil")
tool.arguments = ["--convert", "icns", "--output", arguments[1], folder.path]
try tool.run()
tool.waitUntilExit()
guard tool.terminationStatus == 0 else { fatalError("iconutil failed.") }
