@preconcurrency import AVFoundation
import CoreImage
import VideoToolbox

/// One photo, kept part or card, and where it goes.
final class Shot: Sendable {
    /// All of it, including what it shares with the ones before and after it.
    let timeRange: CMTimeRange
    let content: Content
    /// From the stored picture, seen as a square of size 1, to its place in the result. Both count from the top left.
    let placement: CGAffineTransform
    /// Grows a little while it is shown.
    let grows: Bool

    enum Content {
        case video(CMPersistentTrackID, StoredColors)
        case photo(Photo)
        case card(Card)
    }

    init(timeRange: CMTimeRange, content: Content, placement: CGAffineTransform, grows: Bool = false) {
        self.timeRange = timeRange
        self.content = content
        self.placement = placement
        self.grows = grows
    }

    /// Slow enough that nobody gets dizzy: never more than a twentieth, however long it takes.
    func size(at time: CMTime) -> CGFloat {
        grows ? 1 + 0.05 * min(max((time - timeRange.start).seconds / timeRange.duration.seconds, 0), 1) : 1
    }
}

/// What is on screen for a while: one shot, or one that turns into the next.
final class Scene: NSObject, AVVideoCompositionInstructionProtocol, Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    /// Whether every picture is another one, even of a photo. Otherwise macOS may show the same one all the time.
    let containsTweening: Bool
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let shots: [Shot]
    let backdrop: Look.Backdrop
    /// While the whole video begins, and while it ends.
    let opening: CMTimeRange, closing: CMTimeRange

    var requiredSourceTrackIDs: [NSValue]? {
        shots.compactMap { if case .video(let trackID, _) = $0.content { trackID as NSNumber } else { nil } }
    }

    init(timeRange: CMTimeRange, shots: [Shot], backdrop: Look.Backdrop, opening: CMTimeRange, closing: CMTimeRange) {
        self.timeRange = timeRange
        self.shots = shots
        self.backdrop = backdrop
        self.opening = opening
        self.closing = closing
        containsTweening = shots.count > 1 || shots.contains(where: \.grows)
            || [opening, closing].contains { $0.intersection(timeRange).duration > .zero }
    }

    /// Whether the same source would look different a moment later.
    func changes(at time: CMTime) -> Bool {
        shots.count > 1 || shots[0].grows || opening.containsTime(time) || closing.containsTime(time)
    }

    /// How much of the second shot is there. It is never all or nothing, because those two pictures come before and after.
    func share(at time: CMTime) -> CGFloat {
        let step = Assembly.frameDuration.seconds
        return ((time - timeRange.start).seconds + step) / (timeRange.duration.seconds + step)
    }

    /// 1 for full light. The very first picture is not black, because chat apps and Finder show it in place of the video.
    func light(at time: CMTime) -> CGFloat {
        if opening.containsTime(time) { return 0.4 + 0.6 * (time - opening.start).seconds / opening.duration.seconds }
        if closing.containsTime(time) { return max(0, (closing.end - time - Assembly.frameDuration).seconds / closing.duration.seconds) }
        return 1
    }
}

/// Draws every picture of the result, for preview and saving alike: in ordinary colours, upright and whole. The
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

    static var untouchedColors: [CIContextOption: Any] { [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false] }
    /// Moves pictures around without touching their colours.
    private let context = CIContext(options: untouchedColors)
    /// One for each track, because while one part turns into the next both may need one.
    private var converters: [CMPersistentTrackID: ColorConverter] = [:]
    /// The photos and cards on screen, so that each is only read once.
    private var stills: [ObjectIdentifier: CVPixelBuffer] = [:]
    private var photoFailed: (@Sendable (ClipProblem) -> Void)?
    private let lock = NSLock()

    func tellAboutPhotos(_ photoFailed: @escaping @Sendable (ClipProblem) -> Void) { lock.withLock { self.photoFailed = photoFailed } }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        do {
            guard let scene = request.videoCompositionInstruction as? Scene,
                  let result = request.renderContext.newPixelBuffer() else { throw ClipProblem.unreadable }
            let sources = request.sourceTrackIDs.map { ($0.int32Value, request.sourceFrame(byTrackID: $0.int32Value)) }
            try draw(scene, at: request.compositionTime, from: Dictionary(uniqueKeysWithValues: sources).compactMapValues { $0 }, into: result)
            request.finish(withComposedVideoFrame: result)
        } catch {
            request.finish(with: error)
        }
    }

    /// `sources` are what the videos show at that moment, by their tracks.
    func draw(_ scene: Scene, at time: CMTime, from sources: [CMPersistentTrackID: CVPixelBuffer], into result: CVPixelBuffer) throws {
        lock.lock()
        defer { lock.unlock() }
        stills = stills.filter { still in scene.shots.contains { ObjectIdentifier($0) == still.key } }
        let frame = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(result), height: CVPixelBufferGetHeight(result))
        let pictures = try scene.shots.map { shot in
            Self.place(try picture(of: shot, from: sources), as: shot, at: time, on: scene.backdrop, in: frame)
        }
        var whole = pictures[0]
        if pictures.count > 1 {
            whole = whole.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: pictures[1], kCIInputTimeKey: scene.share(at: time)])
        }
        let light = scene.light(at: time)
        if light < 1 { whole = whole.dimmed(to: light) }
        context.render(whole, to: result, bounds: frame, colorSpace: nil)
    }

    private func picture(of shot: Shot, from sources: [CMPersistentTrackID: CVPixelBuffer]) throws -> CVPixelBuffer {
        if case .video(let track, let colors) = shot.content {
            guard let source = sources[track] else { throw ClipProblem.unreadable }
            if colors == .ordinary { return source }
            let converter = converters[track] ?? ColorConverter()
            converters[track] = converter
            return try converter.ordinary(source, storedIn: colors)
        }
        if let still = stills[ObjectIdentifier(shot)] { return still }
        do {
            let still: CVPixelBuffer
            switch shot.content {
            case .photo(let photo): still = try photo.picture()
            case .card(let card): still = try card.picture(with: context)
            case .video: throw ClipProblem.unreadable
            }
            stills[ObjectIdentifier(shot)] = still
            return still
        } catch {
            photoFailed?(error as? ClipProblem ?? .unreadable)
            photoFailed = nil
            throw error
        }
    }

    private static func place(_ picture: CVPixelBuffer, as shot: Shot, at time: CMTime, on backdrop: Look.Backdrop, in frame: CGRect) -> CIImage {
        // Core Image counts from the bottom left.
        let seen = CVImageBufferGetCleanRect(picture)
        let toSquare = CGAffineTransform(a: 1 / seen.width, b: 0, c: 0, d: -1 / seen.height,
                                         tx: -seen.minX / seen.width, ty: seen.maxY / seen.height)
        let toFrame = shot.placement.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: frame.height))
        let area = CGRect(x: 0, y: 0, width: 1, height: 1).applying(toFrame), size = shot.size(at: time)
        // Without the clamping, the outermost pixels would fade into what is around them.
        let source = CIImage(cvPixelBuffer: picture, options: [.colorSpace: NSNull()]).cropped(to: seen).clampedToExtent()
        func placed(_ size: CGFloat) -> CGAffineTransform {
            toSquare.concatenating(toFrame).concatenating(CGAffineTransform(translationX: -area.midX, y: -area.midY))
                .concatenating(CGAffineTransform(scaleX: size, y: size)).concatenating(CGAffineTransform(translationX: area.midX, y: area.midY))
        }
        // A picture that grows does so in its place, whose edges stay where they are.
        let image = source.transformed(by: placed(size), highQualityDownsample: true).cropped(to: area)
        if area.insetBy(dx: -0.5, dy: -0.5).contains(frame) { return image.cropped(to: frame) }
        guard backdrop == .soft else { return image.composited(over: CIImage(color: backdrop.stored).cropped(to: frame)) }
        let filled = placed(max(frame.width / area.width, frame.height / area.height))
        let small = source.transformed(by: filled.concatenating(CGAffineTransform(scaleX: 0.25, y: 0.25)), highQualityDownsample: true)
        return image.composited(over: softened(small, filling: frame, light: 0.7))
    }

    /// A blurred copy that looks far away and does not draw the eye. `small` is the picture at a quarter of the size, which is
    /// a lot faster to blur and looks the same.
    static func softened(_ small: CIImage, filling frame: CGRect, light: CGFloat) -> CIImage {
        small.cropped(to: CGRect(x: 0, y: 0, width: frame.width / 4, height: frame.height / 4))
            // Otherwise the edges would fade away.
            .clampedToExtent().applyingGaussianBlur(sigma: 12)
            .transformed(by: CGAffineTransform(scaleX: 4, y: 4)).cropped(to: frame)
            .dimmed(to: light)
    }
}

private extension CIImage {
    func dimmed(to light: CGFloat) -> CIImage {
        applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: light, y: 0, z: 0, w: 0),
                                                     "inputGVector": CIVector(x: 0, y: light, z: 0, w: 0),
                                                     "inputBVector": CIVector(x: 0, y: 0, z: light, w: 0)])
    }
}

private extension Look.Backdrop {
    /// Its colour the way ordinary video stores it.
    var stored: CIColor {
        let parts = StoredColors.ordinary.colorSpace.flatMap { color.converted(to: $0, intent: .relativeColorimetric, options: nil) }?.components ?? [0, 0, 0]
        return CIColor(red: parts[0], green: parts[1], blue: parts[2])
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
