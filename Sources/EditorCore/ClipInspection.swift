@preconcurrency import AVFoundation
import UniformTypeIdentifiers

extension Clip {
    /// Opens a chosen file and checks that this version can handle it.
    public init(at url: URL) async throws(ClipProblem) {
        guard !url.isOnlyOnline else { throw .notOnThisMac }
        let file = try FileStamp(of: url)
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            let photo = try Photo(url: url)
            _ = try photo.image(largestSide: 480) // really opens it
            self.init(photo: url, taken: photo.taken, file: file)
            return
        }
        let source = try await SourceTracks(url: url)
        let pictureStarts: [CMTime]
        do {
            pictureStarts = try await source.checkedPictureStarts()
        } catch {
            throw error as? ClipProblem ?? .unreadable
        }
        self.init(media: .video(url), duration: source.end - source.origin, pictureStarts: pictureStarts,
                  taken: await source.taken, file: file, hasSound: source.audio != nil)
    }

    /// The same for whoever must not wait for good: a disk may never answer, and nobody can wake up who waits for it. `patience` is
    /// in seconds. A stop is answered within two of them.
    public static func open(_ url: URL, patience: Double = 60) async throws -> Clip {
        do {
            return try await Attempt.result(patience: patience) { _ in try await Clip(at: url) }
        } catch is Attempt.Stuck {
            throw Task.isCancelled ? CancellationError() : ClipProblem.stuck
        }
    }

    /// Whether nothing has happened to the file since it was opened. Does not open it.
    public var isFileUntouched: Bool { file?.isUntouched(at: url) == true && !url.isOnlyOnline }

    /// Marks made in one video mean nothing in another, and nobody chose a photo that merely has the name of the chosen one.
    /// Comes before anything is read.
    func checkFile() throws(ClipProblem) {
        guard !url.isOnlyOnline else { throw .notOnThisMac }
        if let file, try !file.isStillTrue(of: url) { throw isPhoto ? .anotherPhoto : .anotherVideo }
    }
}

extension URL {
    /// Online-only files look normal in Finder, but opening one would wait for a download.
    var isOnlyOnline: Bool {
        Self.beforeLooking(self)
        var info = stat()
        return stat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0 || Self.standInsForOnlineFiles.contains(self)
    }

    /// Only macOS can make such a file, so the tests name ordinary ones that are to be taken for one.
    @TaskLocal static var standInsForOnlineFiles: Set<URL> = []
    /// The tests let it take as long as a disk that does not answer.
    @TaskLocal static var beforeLooking: @Sendable (URL) -> Void = { _ in }
}

extension SourceTracks {
    fileprivate var taken: Date? {
        get async {
            let date = try? await asset.load(.creationDate)?.load(.dateValue)
            // Files without a date often say 1904 or 1970.
            return date.flatMap { $0.timeIntervalSince1970 > 1 ? $0 : nil }
        }
    }

    /// When each picture appears in clip time, once everything about the file has been found acceptable.
    fileprivate func checkedPictureStarts() async throws -> [CMTime] {
        guard try await asset.load(.isPlayable), try await !asset.load(.hasProtectedContent),
              try await video.load(.isDecodable) else { throw ClipProblem.unreadable }

        let pictures = try await video.load(.formatDescriptions)
        guard !pictures.isEmpty, pictures.allSatisfy({ Self.isUsablePicture($0) && StoredColors($0) == colors })
        else { throw ClipProblem.unsupported }
        if let audio, try await !Self.isOrdinarySound(audio.track) { throw ClipProblem.unsupported }

        // Slow motion and holes in the picture.
        let mappings = try await video.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
        guard mappings.allSatisfy({ $0.source.duration == $0.target.duration }),
              zip(mappings, mappings.dropFirst()).allSatisfy({ $0.target.end == $1.target.start })
        else { throw ClipProblem.unsupported }

        return try pictureStarts(in: mappings)
    }

    /// H.264 with 8 bits or HEVC with 8 or 10, which includes the HDR videos of iPhones.
    private static func isUsablePicture(_ format: CMFormatDescription) -> Bool {
        guard let atoms = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        else { return false }
        if let dolby = (atoms["dvvC"] ?? atoms["dvcC"]) as? Data, !hasFallback(dolby, transfer: StoredColors(format).transfer) { return false }
        // The second byte of either header names the profile; the listed ones are the everyday ones.
        if let header = atoms["avcC"] as? Data, header.count > 1 { return [66, 77, 88, 100].contains(header[1]) }
        if let header = atoms["hvcC"] as? Data, header.count > 1 { return [1, 2, 3].contains(header[1] & 0x1F) }
        return false
    }

    /// This app, like most players, shows Dolby Vision without Dolby's additions. That only works when the file is made
    /// for it, and says the same about its colours in both places.
    private static func hasFallback(_ dolby: Data, transfer: String) -> Bool {
        guard dolby.count > 4 else { return false }
        switch dolby[4] >> 4 {
        case 1: return transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
        case 2: return transfer == kCVImageBufferTransferFunction_ITU_R_709_2 as String
        case 4: return transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String
        default: return false
        }
    }

    static func isOrdinarySound(_ track: AVAssetTrack) async throws -> Bool {
        let formats = try await track.load(.formatDescriptions)
        return !formats.isEmpty && formats.allSatisfy { format in
            guard let sound = format.audioStreamBasicDescription, (1...2).contains(sound.mChannelsPerFrame) else { return false }
            return [kAudioFormatLinearPCM, kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2]
                .contains(sound.mFormatID)
        }
    }

    /// The file lists its pictures on a clock of their own, and `mappings` tells which stretches of it are shown when.
    private func pictureStarts(in mappings: [CMTimeMapping]) throws -> [CMTime] {
        guard let cursor = video.makeSampleCursorAtFirstSampleInDecodeOrder() else { throw ClipProblem.unreadable }
        var stored: [CMTime] = []
        repeat { stored.append(cursor.presentationTimeStamp) } while cursor.stepInDecodeOrder(byCount: 1) == 1
        stored.sort()
        return mappings.flatMap { mapping in
            // A stretch usually starts in the middle of a picture, or a rounding error away from one.
            let first = mapping.source.start + CMTime(value: 1, timescale: 1000), shift = mapping.target.start - origin
            return [shift] + stored.lazy.filter { $0 > first && $0 < mapping.source.end }.map { $0 - mapping.source.start + shift }
        }
    }
}

extension Clip {
    /// A small still of the picture shown at `time`.
    public func thumbnail(at time: CMTime = .zero) async throws -> CGImage {
        try checkFile()
        if case .photo(let url) = media { return try Photo(url: url, file: file).image(largestSide: 480) }
        let source = try await SourceTracks(url: url)
        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        return try await generator.image(at: source.origin + time).image
    }
}
