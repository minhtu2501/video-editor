import CoreVideo
import Foundation
import ImageIO

/// A still picture, read the way any photo app shows it: turned upright, and no larger than needed.
struct Photo: Sendable {
    let url: URL
    /// What the file was like when the user chose it.
    let file: FileStamp?
    /// How large the picture is once it is upright.
    let size: CGSize
    /// By the camera's clock.
    let taken: Date?

    init(url: URL, file stamp: FileStamp? = nil) throws(ClipProblem) {
        self.url = url
        self.file = stamp
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
              let details = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
              let width = details[kCGImagePropertyPixelWidth] as? Double, width > 0,
              let height = details[kCGImagePropertyPixelHeight] as? Double, height > 0
        else { throw ClipProblem(with: url) }
        // From 5 on, the picture is stored lying on its side.
        let isOnItsSide = (details[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        size = isOnItsSide ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let camera = details[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        // Without a time zone, the one of this Mac is the best guess.
        let zone = camera?[kCGImagePropertyExifOffsetTimeOriginal] as? String
        format.dateFormat = zone == nil ? "yyyy:MM:dd HH:mm:ss" : "yyyy:MM:dd HH:mm:ssZZZZZ"
        taken = (camera?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap { format.date(from: $0 + (zone ?? "")) }
    }

    func image(largestSide: Int) throws(ClipProblem) -> CGImage {
        guard !url.isOnlyOnline else { throw .notOnThisMac }
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(file, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: largestSide,
              ] as CFDictionary)
        else { throw ClipProblem(with: url) }
        // A photo is read when it is about to be shown, long after everything was checked.
        if let stamp = self.file, try !stamp.isStillTrue(of: url) { throw .anotherPhoto }
        return image
    }

    /// The picture in the colours of ordinary video, as large as the finished video can show it, even once it has grown.
    func picture() throws -> CVPixelBuffer {
        let image = try image(largestSide: 2016)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer, let colors = StoredColors.ordinary.colorSpace else { throw ClipProblem.unreadable }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                     bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colors,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw ClipProblem.unreadable }
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // Black shows through where a photo is transparent.
        canvas.setFillColor(gray: 0, alpha: 1)
        canvas.fill(whole)
        canvas.draw(image, in: whole)
        return buffer
    }
}
