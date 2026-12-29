@preconcurrency import AVFoundation
import UniformTypeIdentifiers

extension Clip {
    /// Opens a chosen file and checks that this version can handle it.
    public init(at url: URL) async throws(ClipProblem) {
        if let problem = Self.problem(finding: url) { throw problem }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            let photo = try Photo(url: url)
            _ = try photo.image(largestSide: 480) // really opens it
            self.init(photo: url, taken: photo.taken ?? Self.creationDate(of: url))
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
                  taken: await source.taken ?? Self.creationDate(of: url))
    }

    /// The same clip after its file has been opened again, perhaps days later. If the file holds another video by now, the
    /// marks mean nothing any more, and the whole video is kept.
    public func reopened() async throws(ClipProblem) -> Clip {
        let found = try await Clip(at: url)
        var clip = self
        clip.pictureStarts = found.pictureStarts
        if !isPhoto, found.duration != duration {
            clip.duration = found.duration
            clip.moments = []
        }
        return clip
    }

    /// Whether the file can be found, without opening it.
    public var problemFinding: ClipProblem? { Self.problem(finding: url) }

    /// Online-only files look normal in Finder, but opening one would wait for a download.
    private static func problem(finding url: URL) -> ClipProblem? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return .missing }
        return info.st_flags & UInt32(SF_DATALESS) != 0 ? .notOnThisMac : nil
    }

    private static func creationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }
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
        if case .photo(let url) = media { return try Photo(url: url).image(largestSide: 480) }
        let source = try await SourceTracks(url: url)
        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        return try await generator.image(at: source.origin + time).image
    }
}
