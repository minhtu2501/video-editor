@preconcurrency import AVFoundation

/// Turns an assembly into an `.mp4` with an exact number of pictures and sound samples.
///
/// `AVAssetExportSession` cut pictures correctly, but its sound copied the source's rate and channels and
/// left out silent stretches at the end, so every picture and sample is scheduled here instead.
enum MovieWriter {
    private static let sampleRate = 48_000
    private static let samplesPerPicture = sampleRate / 30
    private static let bytesPerSample = 4 // two 16-bit channels

    /// Small enough to send: a minute is about 27 MB. Measured on moving water, which is hard to keep small, and on phone
    /// videos: next to the 12 million used before, the difference is hard to see, even in a still. See the README.
    static let pictureBitRate = 3_500_000
    static let soundBitRate = 128_000

    /// The places where macOS can keep a save waiting for good. The tests hold it up there.
    enum Stage { case opening, drawing, closing, finishing, givingUp }

    /// `progress` gets the part of the pictures that is in the file, and nil once they all are: nobody can measure the rest.
    /// Every step that waits for macOS does so on a thread of its own: `attempt` can be left, but the thread cannot be woken.
    static func write(_ assembly: Assembly, to url: URL, for attempt: Attempt = Attempt(),
                      progress: @escaping @Sendable (Double?) -> Void = { _ in },
                      reaching: @escaping @Sendable (Stage) -> Void = { _ in },
                      hasRoom: @escaping @Sendable (AVAssetWriterInput) -> Bool = \.isReadyForMoreMediaData) async throws {
        try Task.checkCancellation()
        let job = try await aside {
            reaching(.opening)
            return try Job(assembly, url: url, attempt: attempt, progress: progress, reaching: reaching, hasRoom: hasRoom)
        }
        do {
            try await withTaskCancellationHandler {
                async let pictures: Void = job.feed(.pictures)
                async let sound: Void = job.feed(.sound)
                _ = await (pictures, sound)
                try await aside {
                    reaching(.closing)
                    job.closeReaders()
                }
                try await job.finish()
            } onCancel: {
                job.stop(because: CancellationError())
            }
        } catch {
            // Only now: the writer must not be cancelled in the middle of an `append`.
            try? await aside {
                reaching(.givingUp)
                job.writer.cancelWriting()
            }
            throw error
        }
    }

    static func aside<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "EditorCore.MovieWriter", qos: .userInitiated).async {
                continuation.resume(with: Swift.Result { try work() })
            }
        }
    }

    /// Pictures and sound each have their own reader, input and counters, only touched from their own queue. With one
    /// reader for both, each would wait for the other, and stopping could get stuck: a reader must not be cancelled
    /// while something is being read from it.
    private final class Job: @unchecked Sendable {
        let writer: AVAssetWriter
        let videoInput: AVAssetWriterInput
        let audioInput: AVAssetWriterInput
        private let composition: AVComposition
        private let pictureTrack: AVCompositionTrack
        /// The stretches of the result that are still to be read, each from a single place in a single file.
        private var stretches: ArraySlice<CMTimeRange>
        private var pictureSource: (reader: AVAssetReader, output: AVAssetReaderTrackOutput)?
        private let composer = Composer()
        private let shots: [Shot]
        private let canvases: CVPixelBufferPool
        private let soundSource: (reader: AVAssetReader, output: AVAssetReaderAudioMixOutput)?
        private let soundFormat: CMAudioFormatDescription

        private let pictureCount: Int
        private var picturesWritten = 0
        /// `stretch` is where the stretch it was read from begins.
        private var currentPicture: (stretch: CMTime, image: CVPixelBuffer)?
        private var waitingPicture: (start: CMTime, stretch: CMTime, image: CVPixelBuffer)?
        private var currentStretch = CMTime.zero
        private var drawn: (shot: Shot, from: CVPixelBuffer?, image: CVPixelBuffer)?
        private var picturesAreOver = false
        private var samplesWritten = 0
        private var waitingSound: (start: Int, data: Data)?
        private var soundIsOver = false

        private let attempt: Attempt
        private let progress: @Sendable (Double?) -> Void
        private let reaching: @Sendable (Stage) -> Void
        private let hasRoom: @Sendable (AVAssetWriterInput) -> Bool

        init(_ assembly: Assembly, url: URL, attempt: Attempt, progress: @escaping @Sendable (Double?) -> Void,
             reaching: @escaping @Sendable (Stage) -> Void, hasRoom: @escaping @Sendable (AVAssetWriterInput) -> Bool) throws {
            self.attempt = attempt
            self.progress = progress
            self.reaching = reaching
            self.hasRoom = hasRoom
            pictureCount = assembly.pictureCount
            composition = assembly.composition
            guard let track = composition.tracks(withMediaType: .video).first else { throw ClipProblem.unreadable }
            pictureTrack = track
            stretches = track.segments.filter { !$0.isEmpty }.map(\.timeMapping.target)[...]
            shots = assembly.shots
            var canvases: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: assembly.pictureSize.width, kCVPixelBufferHeightKey: assembly.pictureSize.height,
                kCVPixelBufferIOSurfacePropertiesKey: [:],
            ] as CFDictionary, &canvases)
            guard let canvases else { throw SaveProblem.failed }
            self.canvases = canvases

            let pcm: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ]
            soundFormat = AVAudioFormat(settings: pcm)!.formatDescription
            let soundTracks = composition.tracks(withMediaType: .audio)
            if soundTracks.isEmpty {
                soundSource = nil
            } else {
                let reader = try AVAssetReader(asset: composition)
                let output = AVAssetReaderAudioMixOutput(audioTracks: soundTracks, audioSettings: pcm)
                reader.add(output)
                guard reader.startReading() else { throw reader.error ?? SaveProblem.failed }
                soundSource = (reader, output)
            }

            writer = try AVAssetWriter(url: url, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: assembly.pictureSize.width,
                AVVideoHeightKey: assembly.pictureSize.height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: pictureBitRate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoExpectedSourceFrameRateKey: 30,
                    AVVideoMaxKeyFrameIntervalKey: 60,
                ],
            ])
            videoInput.mediaTimeScale = 30_000
            audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: soundBitRate,
            ])
            writer.add(videoInput)
            writer.add(audioInput)

            try attempt.checkIsWanted()
            guard writer.startWriting() else { throw writer.error ?? SaveProblem.failed }
            writer.startSession(atSourceTime: .zero)
        }

        private let lock = NSLock()
        private var firstFailure: (any Error)?
        /// Whoever waits for the file to be finished.
        private var finishing: CheckedContinuation<Void, Never>?
        private var failure: (any Error)? { lock.withLock { firstFailure } }
        /// Finishing the file and giving it up, one after the other.
        private let ending = DispatchQueue(label: "EditorCore.MovieWriter.ending", qos: .userInitiated)

        /// Both sides notice this before their next picture or stretch of sound. Never waits for anything.
        func stop(because error: any Error) {
            let isFinishing = lock.withLock {
                if firstFailure == nil { firstFailure = error }
                return finishing != nil
            }
            // Not while feeding: the writer must not be cancelled in the middle of an `append`.
            guard isFinishing else { return }
            ending.async {
                self.reaching(.givingUp)
                self.writer.cancelWriting()
                // A cancelled writer sometimes never reports back.
                self.stopWaiting()
            }
        }

        private func stopWaiting() {
            lock.withLock {
                finishing?.resume()
                finishing = nil
            }
        }

        /// Completes the file, or throws if anything stopped the work before the file was complete.
        func finish() async throws {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    guard firstFailure == nil else { return continuation.resume() }
                    finishing = continuation
                    ending.async { self.finishWriting() }
                }
            }
            if let failure { throw failure }
            guard writer.status == .completed else { throw writer.error ?? SaveProblem.failed }
        }

        private func finishWriting() {
            attempt.isAlive()
            attempt.watchGrowth(in: writer.outputURL.deletingLastPathComponent())
            reaching(.finishing)
            // After a stop, whoever stopped answers for the end, once the writer has really let go.
            guard failure == nil else { return }
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(pictureCount), timescale: 30))
            writer.finishWriting { if self.failure == nil { self.stopWaiting() } }
        }

        /// Feeds an input whenever it has room, until there is nothing more. Reading blocks its thread, so this
        /// stays off Swift's shared threads. It polls because the callback of `requestMediaDataWhenReady`
        /// never comes back once writing stops.
        func feed(_ part: Attempt.Part) async {
            await withCheckedContinuation { continuation in
                DispatchQueue(label: "EditorCore.MovieWriter", qos: .userInitiated).async {
                    let input = part == .pictures ? self.videoInput : self.audioInput
                    self.attempt.isAlive(part)
                    do {
                        while self.failure == nil {
                            guard self.writer.status == .writing else { throw self.writer.error ?? SaveProblem.failed }
                            guard self.hasRoom(input) else { usleep(2000); continue }
                            // Whatever drawing leaves behind goes at once, not at the end of a long video.
                            guard let sample = try autoreleasepool(invoking: part == .pictures ? self.nextPicture : self.nextSound)
                            else { input.markAsFinished(); break }
                            // Reading may have taken so long that nobody wants it any more.
                            guard self.failure == nil else { break }
                            guard input.append(sample) else { throw self.writer.error ?? SaveProblem.failed }
                            // Only now. An input that never has room again is as stuck as a call that never comes back.
                            self.attempt.isAlive(part)
                            self.attempt.isAlive()
                            if part == .pictures { self.attempt.tell { self.progress(self.fractionWritten) } }
                        }
                    } catch {
                        self.stop(because: error)
                    }
                    self.attempt.isOver(part)
                    continuation.resume()
                }
            }
        }

        private var fractionWritten: Double? { picturesWritten < pictureCount ? Double(picturesWritten) / Double(pictureCount) : nil }

        /// Not before both sides are done: a reader must not be cancelled while something is being read from it.
        func closeReaders() {
            for reader in [pictureSource?.reader, soundSource?.reader] where reader?.status == .reading { reader?.cancelReading() }
        }

        private func nextPicture() throws -> CMSampleBuffer? {
            guard picturesWritten < pictureCount else { return nil }
            let now = CMTime(value: CMTimeValue(picturesWritten), timescale: 30)
            // Each picture of a clip is on screen until the next one is due.
            while !picturesAreOver, waitingPicture.map({ $0.start <= now }) ?? true {
                if let waitingPicture { currentPicture = (waitingPicture.stretch, waitingPicture.image) }
                waitingPicture = nil
                if let sample = pictureSource?.output.copyNextSampleBuffer() {
                    guard let image = sample.imageBuffer else { throw SaveProblem.failed }
                    waitingPicture = (sample.presentationTimeStamp, currentStretch, image)
                } else {
                    if let reader = pictureSource?.reader, reader.status == .failed { throw reader.error ?? SaveProblem.failed }
                    picturesAreOver = try !openNextStretch()
                }
            }
            guard let shot = shots.last(where: { $0.timeRange.start <= now }) else { throw SaveProblem.failed }
            // Should the first picture of a part come late, it is shown early. The one before belongs to another part.
            if case .video = shot.content, currentPicture.map({ $0.stretch < shot.timeRange.start }) ?? true {
                guard let next = waitingPicture, shot.timeRange.containsTime(next.stretch) else { throw SaveProblem.failed }
                currentPicture = (next.stretch, next.image)
                waitingPicture = nil
            }
            reaching(.drawing)
            let image = try draw(shot)
            let timing = CMSampleTimingInfo(duration: Assembly.frameDuration, presentationTimeStamp: now, decodeTimeStamp: .invalid)
            picturesWritten += 1
            return try CMSampleBuffer(imageBuffer: image, formatDescription: CMVideoFormatDescription(imageBuffer: image),
                                      sampleTiming: timing)
        }

        /// Each stretch gets a reader of its own, which hands over the pictures of the clip as they are. One reader for the
        /// whole result stops for good now and then where two stretches meet, if much else is going on. So does
        /// `AVAssetReaderVideoCompositionOutput`, which also loses a picture at times and shows the next one in its place.
        private func openNextStretch() throws -> Bool {
            guard let stretch = stretches.popFirst() else { return false }
            let reader = try AVAssetReader(asset: composition)
            let output = AVAssetReaderTrackOutput(track: pictureTrack, outputSettings: composer.sourcePixelBufferAttributes)
            output.alwaysCopiesSampleData = false
            reader.timeRange = stretch
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? SaveProblem.failed }
            pictureSource = (reader, output)
            currentStretch = stretch.start
            return true
        }

        /// The same picture is only drawn once, however long it is on screen: a photo, or a clip with few pictures.
        private func draw(_ shot: Shot) throws -> CVPixelBuffer {
            if let drawn, drawn.shot === shot, drawn.from === currentPicture?.image { return drawn.image }
            var canvas: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, canvases, &canvas)
            guard let canvas else { throw SaveProblem.failed }
            try composer.draw(shot, from: currentPicture?.image, into: canvas)
            StoredColors.ordinary.label(canvas)
            drawn = (shot, currentPicture?.image, canvas)
            return canvas
        }

        /// The next stretch of sound: real sound where there is some, otherwise silence up to the next real sound.
        private func nextSound() throws -> CMSampleBuffer? {
            let count = pictureCount * samplesPerPicture
            guard samplesWritten < count else { return nil }
            if waitingSound == nil, !soundIsOver {
                if let sample = soundSource?.output.copyNextSampleBuffer() {
                    let start = sample.presentationTimeStamp.convertScale(CMTimeScale(sampleRate), method: .default).value
                    waitingSound = (Int(start), try sample.dataBuffer?.dataBytes() ?? Data())
                } else {
                    if let reader = soundSource?.reader, reader.status == .failed { throw reader.error ?? SaveProblem.failed }
                    soundIsOver = true
                }
            }
            let room = count - samplesWritten
            if let (start, data) = waitingSound, start <= samplesWritten {
                waitingSound = nil
                // Overlap from rounding is dropped so later sound never slides.
                let bytes = data.dropFirst((samplesWritten - start) * bytesPerSample).prefix(room * bytesPerSample)
                return bytes.isEmpty ? try nextSound() : try sound(Data(bytes))
            }
            let silence = min(waitingSound.map { $0.start - samplesWritten } ?? room, room, sampleRate)
            return try sound(Data(count: silence * bytesPerSample))
        }

        private func sound(_ data: Data) throws -> CMSampleBuffer {
            let block = try CMBlockBuffer(length: data.count)
            try data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
            let sampleCount = data.count / bytesPerSample
            let sample = try CMSampleBuffer(
                dataBuffer: block, formatDescription: soundFormat, numSamples: sampleCount,
                presentationTimeStamp: CMTime(value: CMTimeValue(samplesWritten), timescale: CMTimeScale(sampleRate)),
                packetDescriptions: [])
            samplesWritten += sampleCount
            return sample
        }
    }
}
