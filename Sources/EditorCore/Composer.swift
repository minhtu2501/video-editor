@preconcurrency import AVFoundation
import CoreImage
import VideoToolbox

/// One photo or kept part on screen, and where it goes.
final class Shot: NSObject, AVVideoCompositionInstructionProtocol, Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let content: Content
    /// From the stored picture, seen as a square of size 1, to its place in the result. Both count from the top left.
    let placement: CGAffineTransform

    enum Content {
        case video(CMPersistentTrackID, StoredColors)
        case photo(Photo)
    }

    var requiredSourceTrackIDs: [NSValue]? {
        switch content {
        case .video(let trackID, _): [trackID as NSNumber]
        case .photo: []
        }
    }

    init(timeRange: CMTimeRange, content: Content, placement: CGAffineTransform) {
        self.timeRange = timeRange
        self.content = content
        self.placement = placement
    }
}

/// Draws every picture of the result, for preview and saving alike: in ordinary colours, upright and whole on black. The
/// player asks for them through AVFoundation, `MovieWriter` by itself.
///
/// macOS could do this by itself, but each time it starts converting HDR colours to ordinary ones, it leaves the first
/// picture unconverted: a flash at every cut to an iPhone clip. So `Assembly` labels everything in the composition as
/// ordinary, which makes macOS pass the stored colours on untouched, and they are converted here by their true label.
final class Composer: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
    ]]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] =
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
    let supportsWideColorSourceFrames = true
    let supportsHDRSourceFrames = true

    /// Moves pictures around without touching their colours.
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    private let converter = ColorConverter()
    /// The photo on screen, so that it is only read once.
    private var photo: (url: URL, picture: CVPixelBuffer)?
    private var photoFailed: (@Sendable (ClipProblem) -> Void)?
    private let lock = NSLock()

    func tellAboutPhotos(_ photoFailed: @escaping @Sendable (ClipProblem) -> Void) { lock.withLock { self.photoFailed = photoFailed } }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        do {
            guard let shot = request.videoCompositionInstruction as? Shot,
                  let result = request.renderContext.newPixelBuffer() else { throw ClipProblem.unreadable }
            try draw(shot, from: request.sourceTrackIDs.first.flatMap { request.sourceFrame(byTrackID: $0.int32Value) }, into: result)
            request.finish(withComposedVideoFrame: result)
        } catch {
            request.finish(with: error)
        }
    }

    /// `source` is what the video shows at that moment. A photo does not need it.
    func draw(_ shot: Shot, from source: CVPixelBuffer?, into result: CVPixelBuffer) throws {
        lock.lock()
        defer { lock.unlock() }
        let picture: CVPixelBuffer
        switch shot.content {
        case .video(_, let colors):
            guard let source else { throw ClipProblem.unreadable }
            picture = try converter.ordinary(source, storedIn: colors)
        case .photo(let next):
            picture = try self.picture(of: next)
        }
        let frame = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(result), height: CVPixelBufferGetHeight(result))
        context.render(Self.place(picture, by: shot.placement, in: frame), to: result, bounds: frame, colorSpace: nil)
    }

    private func picture(of next: Photo) throws -> CVPixelBuffer {
        if let photo, photo.url == next.url { return photo.picture }
        do {
            let picture = try next.picture()
            photo = (next.url, picture)
            return picture
        } catch {
            photoFailed?(error as? ClipProblem ?? .unreadable)
            photoFailed = nil
            throw error
        }
    }

    private static func place(_ picture: CVPixelBuffer, by placement: CGAffineTransform, in frame: CGRect) -> CIImage {
        // Core Image counts from the bottom left.
        let seen = CVImageBufferGetCleanRect(picture)
        let toSquare = CGAffineTransform(a: 1 / seen.width, b: 0, c: 0, d: -1 / seen.height,
                                         tx: -seen.minX / seen.width, ty: seen.maxY / seen.height)
        let toFrame = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: frame.height)
        let area = CGRect(x: 0, y: 0, width: 1, height: 1).applying(placement.concatenating(toFrame))
        // Without the clamping, the outermost pixels would fade into the black around them.
        return CIImage(cvPixelBuffer: picture, options: [.colorSpace: NSNull()]).cropped(to: seen).clampedToExtent()
            .transformed(by: toSquare.concatenating(placement).concatenating(toFrame), highQualityDownsample: true)
            .cropped(to: area)
            .composited(over: CIImage(color: .black).cropped(to: frame))
    }
}

extension AVPlayerItem {
    /// Photos are read while the item plays, and the player says nothing when one cannot be shown. `photoFailed` hears
    /// about the first one, on a queue of AVFoundation. The item needs to have its video composition by now.
    public func tellAboutPhotos(_ photoFailed: @escaping @Sendable (ClipProblem) -> Void) {
        (customVideoCompositor as? Composer)?.tellAboutPhotos(photoFailed)
    }
}

/// How a file says its colours are to be understood.
struct StoredColors: Equatable, Sendable {
    static let ordinary = StoredColors(primaries: kCVImageBufferColorPrimaries_ITU_R_709_2 as String,
                                       transfer: kCVImageBufferTransferFunction_ITU_R_709_2 as String,
                                       matrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
    let primaries: String
    let transfer: String
    let matrix: String
}

extension StoredColors {
    /// What a file does not say is taken to be ordinary.
    init(_ format: CMFormatDescription) {
        func label(_ key: CFString) -> String? { CMFormatDescriptionGetExtension(format, extensionKey: key) as? String }
        self.init(primaries: label(kCMFormatDescriptionExtension_ColorPrimaries) ?? Self.ordinary.primaries,
                  transfer: label(kCMFormatDescriptionExtension_TransferFunction) ?? Self.ordinary.transfer,
                  matrix: label(kCMFormatDescriptionExtension_YCbCrMatrix) ?? Self.ordinary.matrix)
    }

    var colorSpace: CGColorSpace? {
        CVImageBufferCreateColorSpaceFromAttachments([
            kCVImageBufferColorPrimariesKey: primaries, kCVImageBufferTransferFunctionKey: transfer, kCVImageBufferYCbCrMatrixKey: matrix,
        ] as CFDictionary)?.takeRetainedValue()
    }

    /// Everything `label` changes.
    static let keys = [kCVImageBufferCGColorSpaceKey, kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey]

    func label(_ buffer: CVPixelBuffer) {
        // This one would win over the other three.
        CVBufferRemoveAttachment(buffer, kCVImageBufferCGColorSpaceKey)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries as CFString, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer as CFString, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix as CFString, .shouldPropagate)
    }
}

extension AVMutableCompositionTrack {
    /// Makes macOS hand over every picture exactly as it is stored.
    func labelAsOrdinaryColors() throws {
        for format in formatDescriptions as! [CMFormatDescription] {
            var details = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
            details[kCMFormatDescriptionExtension_ColorPrimaries as String] = StoredColors.ordinary.primaries
            details[kCMFormatDescriptionExtension_TransferFunction as String] = StoredColors.ordinary.transfer
            details[kCMFormatDescriptionExtension_YCbCrMatrix as String] = StoredColors.ordinary.matrix
            let atomsKey = kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String
            if var atoms = details[atomsKey] as? [String: Any] {
                for name in ["dvvC", "dvcC"] { atoms[name] = nil } // Dolby Vision
                details[atomsKey] = atoms
            }
            var relabelled: CMFormatDescription?
            let size = format.dimensions
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: format.mediaSubType.rawValue, width: size.width, height: size.height,
                                           extensions: details as CFDictionary, formatDescriptionOut: &relabelled)
            guard let relabelled else { throw ClipProblem.unreadable }
            replaceFormatDescription(format, with: relabelled)
        }
    }
}

/// Apple's own colour conversion, the one its video export uses.
final class ColorConverter {
    private var session: VTPixelTransferSession?
    private var pool: (buffers: CVPixelBufferPool, width: Int, height: Int)?

    func ordinary(_ picture: CVPixelBuffer, storedIn colors: StoredColors) throws -> CVPixelBuffer {
        if colors == .ordinary { return picture }
        // The picture belongs to macOS, so it gets its own labels back afterwards.
        let labels = StoredColors.keys.map { key in
            var mode = CVAttachmentMode.shouldPropagate
            return (key, CVBufferCopyAttachment(picture, key, &mode), mode)
        }
        defer {
            for (key, value, mode) in labels {
                CVBufferRemoveAttachment(picture, key)
                if let value { CVBufferSetAttachment(picture, key, value, mode) }
            }
        }
        colors.label(picture)
        let result = try emptyPicture(like: picture)
        try check(VTPixelTransferSessionTransferImage(try preparedSession(), from: picture, to: result))
        return result
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    private func preparedSession() throws -> VTPixelTransferSession {
        if let session { return session }
        var created: VTPixelTransferSession?
        try check(VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &created))
        guard let created else { throw ClipProblem.unreadable }
        for (key, value) in [(kVTPixelTransferPropertyKey_DestinationColorPrimaries, StoredColors.ordinary.primaries),
                             (kVTPixelTransferPropertyKey_DestinationTransferFunction, StoredColors.ordinary.transfer),
                             (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, StoredColors.ordinary.matrix)] {
            try check(VTSessionSetProperty(created, key: key, value: value as CFString))
        }
        session = created
        return created
    }

    private func emptyPicture(like picture: CVPixelBuffer) throws -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        if pool?.width != width || pool?.height != height {
            var buffers: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:],
            ] as CFDictionary, &buffers)
            pool = buffers.map { ($0, width, height) }
        }
        var result: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool.buffers, &result) }
        guard let result else { throw ClipProblem.unreadable }
        return result
    }
}
