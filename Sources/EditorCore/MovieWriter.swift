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

    /// Nothing has moved on for a long time, and never will.
    struct Stuck: Error {}

    /// In seconds. Reading up to the first picture of a part can take a while: a long way from the last whole picture, a
    /// slow disk.
    static let patience = 60.0

    /// macOS can stop in the middle of handing over the pictures of a video, for good and without an error. The two ways of
    /// reading that were seen to do it are not used any more (see `openNextStretch`), but whoever waits for the next picture
    /// cannot be woken. So after `patience`, or shortly after a stop, that thread is left behind and this throws all the
    /// same. It must then be expected to still have the file open.
    static func write(_ assembly: Assembly, to url: URL, patience: Double = patience, composer: Composer = Composer(),
                      progress: @escaping @Sendable (Double) -> Void, finishing: () -> Void = {}) async throws {
        try Task.checkCancellation()
        let pictureCount = assembly.pictureCount
        let job = try Job(assembly, composer: composer, url: url)
        do {
            try await withTaskCancellationHandler {
                async let pictures: Void = job.feed(job.videoInput) {
                    try job.nextPicture(of: pictureCount, progress: progress)
                }
                async let sound: Void = job.feed(job.audioInput) {
                    try job.nextSound(of: pictureCount * samplesPerPicture)
                }
                let watch = job.watch(patience: patience)
                _ = await (pictures, sound)
                watch.cancel()
                try await job.finish(at: CMTime(value: CMTimeValue(pictureCount), timescale: 30), started: finishing)
            } onCancel: {
                job.stop(because: CancellationError())
            }
        } catch {
            // It must not be cancelled in the middle of an `append`, and one that was left behind may still get to that.
            if !job.isLeftBehind { job.writer.cancelWriting() }
            throw error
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
        private let composer: Composer
        private let shots: [Shot]
        private let canvases: CVPixelBufferPool
        private let soundSource: (reader: AVAssetReader, output: AVAssetReaderAudioMixOutput)?
        private let soundFormat: CMAudioFormatDescription

        private var picturesWritten = 0
        private var currentPicture: CVPixelBuffer?
        private var waitingPicture: (start: CMTime, image: CVPixelBuffer)?
        private var drawn: (shot: Shot, from: CVPixelBuffer?, image: CVPixelBuffer)?
        private var picturesAreOver = false
        private var samplesWritten = 0
        private var waitingSound: (start: Int, data: Data)?
        private var soundIsOver = false

        init(_ assembly: Assembly, composer: Composer, url: URL) throws {
            composition = assembly.composition
            guard let track = composition.tracks(withMediaType: .video).first else { throw ClipProblem.unreadable }
            pictureTrack = track
            stretches = track.segments.filter { !$0.isEmpty }.map(\.timeMapping.target)[...]
            self.composer = composer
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

            guard writer.startWriting() else { throw writer.error ?? SaveProblem.failed }
            writer.startSession(atSourceTime: .zero)
        }

        private let lock = NSLock()
        private var firstFailure: (any Error)?
        /// Whoever waits for the file to be finished.
        private var finishing: CheckedContinuation<Void, Never>?
        private var failure: (any Error)? { lock.withLock { firstFailure } }
        /// Whoever waits for the pictures and for the sound to be over.
        private var feeding: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]
        /// Counts the pictures and stretches of sound.
        private var steps = 0
        private var wasLeftBehind = false
        /// The threads of the pictures and of the sound that have not come to their end.
        private var working = 2
        var isLeftBehind: Bool { lock.withLock { wasLeftBehind } }

        /// Looks twice a second. While the Mac sleeps nobody looks, so that time does not count.
        func watch(patience: Double) -> any DispatchSourceTimer {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "EditorCore.MovieWriter.watch"))
            var seen = 0, quiet = 0.0
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler {
                let (steps, isStopping) = self.lock.withLock { (self.steps, self.firstFailure != nil) }
                quiet = steps == seen ? quiet + 0.5 : 0
                seen = steps
                if quiet >= (isStopping ? min(patience, 2) : patience) { self.leaveBehind() }
            }
            timer.resume()
            return timer
        }

        private func leaveBehind() {
            lock.withLock {
                guard !feeding.isEmpty else { return }
                wasLeftBehind = true
                if firstFailure == nil { firstFailure = Stuck() }
                feeding.values.forEach { $0.resume() }
                feeding = [:]
            }
        }

        /// Both sides notice this before their next picture or stretch of sound.
        func stop(because error: any Error) {
            let isFinishing = lock.withLock {
                if firstFailure == nil { firstFailure = error }
                return finishing != nil
            }
            // Not while feeding: the writer must not be cancelled in the middle of an `append`.
            guard isFinishing else { return }
            writer.cancelWriting()
            // A cancelled writer sometimes never reports back.
            stopWaiting()
        }

        private func stopWaiting() {
            lock.withLock {
                finishing?.resume()
                finishing = nil
            }
        }

        /// Completes the file, or throws if anything stopped the work before the file was complete.
        func finish(at end: CMTime, started: () -> Void) async throws {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    guard firstFailure == nil else { return continuation.resume() }
                    finishing = continuation
                    writer.endSession(atSourceTime: end)
                    // After a stop, whoever stopped answers for the end, once the writer has really let go.
                    writer.finishWriting { if self.failure == nil { self.stopWaiting() } }
                }
                started()
            }
            if let failure { throw failure }
            guard writer.status == .completed else { throw writer.error ?? SaveProblem.failed }
        }

        /// Feeds an input whenever it has room, until `next` runs out. Reading blocks its thread, so this
        /// stays off Swift's shared threads. It polls because the callback of `requestMediaDataWhenReady`
        /// never comes back once writing stops.
        func feed(_ input: AVAssetWriterInput, next: @escaping @Sendable () throws -> CMSampleBuffer?) async {
            nonisolated(unsafe) let input = input
            await withCheckedContinuation { continuation in
                lock.withLock { feeding[ObjectIdentifier(input)] = continuation }
                DispatchQueue(label: "EditorCore.MovieWriter", qos: .userInitiated).async {
                    do {
                        while self.failure == nil {
                            guard self.writer.status == .writing else { throw self.writer.error ?? SaveProblem.failed }
                            guard input.isReadyForMoreMediaData else { usleep(2000); continue }
                            // Whatever drawing leaves behind goes at once, not at the end of a long video.
                            guard let sample = try autoreleasepool(invoking: next) else { input.markAsFinished(); break }
                            guard input.append(sample) else { throw self.writer.error ?? SaveProblem.failed }
                            self.lock.withLock { self.steps += 1 }
                        }
                    } catch {
                        self.stop(because: error)
                    }
                    self.leave(input)
                }
            }
        }

        /// The last one closes whatever is still open.
        private func leave(_ input: AVAssetWriterInput) {
            let (waiting, isLast, isLate) = lock.withLock {
                working -= 1
                return (feeding.removeValue(forKey: ObjectIdentifier(input)), working == 0, wasLeftBehind)
            }
            if isLast {
                for reader in [pictureSource?.reader, soundSource?.reader] where reader?.status == .reading { reader?.cancelReading() }
                // Nobody else is there to do it any more.
                if isLate { writer.cancelWriting() }
            }
            waiting?.resume()
        }

        func nextPicture(of count: Int, progress: (Double) -> Void) throws -> CMSampleBuffer? {
            guard picturesWritten < count else { return nil }
            let now = CMTime(value: CMTimeValue(picturesWritten), timescale: 30)
            // Each picture of a clip is on screen until the next one is due.
            while !picturesAreOver, waitingPicture.map({ $0.start <= now }) ?? true {
                if let waitingPicture { currentPicture = waitingPicture.image }
                waitingPicture = nil
                if let sample = pictureSource?.output.copyNextSampleBuffer() {
                    guard let image = sample.imageBuffer else { throw SaveProblem.failed }
                    waitingPicture = (sample.presentationTimeStamp, image)
                } else {
                    if let reader = pictureSource?.reader, reader.status == .failed { throw reader.error ?? SaveProblem.failed }
                    picturesAreOver = try !openNextStretch()
                }
            }
            guard let shot = shots.last(where: { $0.timeRange.start <= now }) else { throw SaveProblem.failed }
            let image = try draw(shot)
            let timing = CMSampleTimingInfo(duration: Assembly.frameDuration, presentationTimeStamp: now, decodeTimeStamp: .invalid)
            picturesWritten += 1
            // One that was left behind has nothing to tell any more.
            if failure == nil { progress(Double(picturesWritten) / Double(count)) }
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
            return true
        }

        /// The same picture is only drawn once, however long it is on screen: a photo, or a clip with few pictures.
        private func draw(_ shot: Shot) throws -> CVPixelBuffer {
            if let drawn, drawn.shot === shot, drawn.from === currentPicture { return drawn.image }
            var canvas: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, canvases, &canvas)
            guard let canvas else { throw SaveProblem.failed }
            try composer.draw(shot, from: currentPicture, into: canvas)
            StoredColors.ordinary.label(canvas)
            drawn = (shot, currentPicture, canvas)
            return canvas
        }

        /// The next stretch of sound: real sound where there is some, otherwise silence up to the next real sound.
        func nextSound(of count: Int) throws -> CMSampleBuffer? {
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
                return bytes.isEmpty ? try nextSound(of: count) : try sound(Data(bytes))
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
