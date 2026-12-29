@preconcurrency import AVFoundation

extension Clip {
    /// Opens a chosen file and checks that this version can handle it.
    public init(videoAt url: URL) async throws(ClipProblem) {
        try Self.checkIsOnThisMac(url)
        let source = try await SourceTracks(url: url)
        let frameDuration: CMTime
        do {
            frameDuration = try await source.checkedFrameDuration()
        } catch {
            throw error as? ClipProblem ?? .unreadable
        }
        self.init(media: .video(url), duration: source.end - source.origin, frameDuration: frameDuration)
    }

    /// Online-only files look normal in Finder, but opening one would wait for a download.
    private static func checkIsOnThisMac(_ url: URL) throws(ClipProblem) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw .missing }
        if info.st_flags & UInt32(SF_DATALESS) != 0 { throw .notOnThisMac }
    }
}

extension SourceTracks {
    /// How long each picture lasts, once everything else about the file has been found acceptable.
    fileprivate func checkedFrameDuration() async throws -> CMTime {
        guard try await asset.load(.isPlayable), try await !asset.load(.hasProtectedContent),
              try await video.load(.isDecodable) else { throw ClipProblem.unreadable }

        let (transform, segments, timescale) = try await video.load(.preferredTransform, .segments, .naturalTimeScale)
        guard transform.isIdentity, pictureSize.width > pictureSize.height else { throw ClipProblem.upright }

        let pictures = try await video.load(.formatDescriptions)
        guard !pictures.isEmpty, pictures.allSatisfy(Self.isOrdinaryPicture) else { throw ClipProblem.unsupported }
        if let audio {
            let sounds = try await audio.track.load(.formatDescriptions)
            guard !sounds.isEmpty, sounds.allSatisfy(Self.isOrdinarySound) else { throw ClipProblem.unsupported }
        }

        // Slow motion and holes in the picture.
        let mappings = segments.filter { !$0.isEmpty }.map(\.timeMapping)
        guard mappings.allSatisfy({ $0.source.duration == $0.target.duration }),
              zip(mappings, mappings.dropFirst()).allSatisfy({ $0.target.end == $1.target.start })
        else { throw ClipProblem.unsupported }

        return try steadyFrameDuration(tick: CMTime(value: 1, timescale: timescale))
    }

    /// H.264 or HEVC, 8 bits, standard brightness range.
    private static func isOrdinaryPicture(_ format: CMFormatDescription) -> Bool {
        let transfer = format.extensions[.transferFunction]
        if transfer == .transferFunction(.itu_R_2100_HLG) || transfer == .transferFunction(.smpte_ST_2084_PQ) { return false }
        guard let atoms = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        else { return false }
        // The second byte of either header names the profile; the listed ones are the 8-bit, everyday ones.
        if let header = atoms["avcC"] as? Data, header.count > 1 { return [66, 77, 88, 100].contains(header[1]) }
        if let header = atoms["hvcC"] as? Data, header.count > 1 { return [1, 3].contains(header[1] & 0x1F) }
        return false
    }

    private static func isOrdinarySound(_ format: CMFormatDescription) -> Bool {
        guard let sound = format.audioStreamBasicDescription, (1...2).contains(sound.mChannelsPerFrame) else { return false }
        return [kAudioFormatLinearPCM, kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2]
            .contains(sound.mFormatID)
    }

    /// Every picture must last equally long, give or take the rounding of the file's own clock.
    private func steadyFrameDuration(tick: CMTime) throws -> CMTime {
        guard let cursor = video.makeSampleCursorAtFirstSampleInDecodeOrder() else { throw ClipProblem.unreadable }
        var shortest = CMTime.positiveInfinity, longest = CMTime.zero, total = CMTime.zero, count: Int64 = 0
        var last = cursor.currentSampleDuration
        // The very last picture often has an odd length, so each one is only counted once another follows it.
        while cursor.stepInDecodeOrder(byCount: 1) == 1 {
            shortest = min(shortest, last)
            longest = max(longest, last)
            total = total + last
            count += 1
            last = cursor.currentSampleDuration
        }
        guard count > 0 else { return last > .zero ? last : Assembly.frameDuration }
        let allowance = min(tick, CMTime(value: 2, timescale: 1000))
        guard shortest > .zero, longest - shortest <= allowance else { throw ClipProblem.unsupported }
        if shortest == longest { return shortest }
        return CMTime(seconds: total.seconds / Double(count), preferredTimescale: 90_000)
    }
}

extension Clip {
    /// A small still of the picture shown at `time`.
    public func thumbnail(at time: CMTime = .zero) async throws -> CGImage {
        let source = try await SourceTracks(url: url)
        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 480, height: 480)
        return try await generator.image(at: source.origin + time).image
    }
}
