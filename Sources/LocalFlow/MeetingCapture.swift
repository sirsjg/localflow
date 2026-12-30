import AVFoundation
import ScreenCaptureKit

enum Speaker: String {
    case me = "Me"
    case them = "Them"
}

/// Splits a continuous audio stream into utterance-sized chunks, cutting at pauses.
final class SpeechChunker {
    let sampleRate: Double
    /// Called on the audio thread with the chunk's samples and its start time (seconds from meeting start).
    var onChunk: (([Float], TimeInterval) -> Void)?

    private let minSeconds = 6.0
    private let maxSeconds = 20.0
    private let pauseSeconds = 0.5
    private let silence: Float = 0.006
    private var buffer: [Float] = []
    private var bufferStart: TimeInterval = 0
    private var bufferPeak: Float = 0
    private var trailingSilence = 0
    private var totalSamples = 0
    private let lock = NSLock()

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if buffer.isEmpty { bufferStart = Double(totalSamples) / sampleRate }
        buffer.append(contentsOf: samples)
        totalSamples += samples.count
        var sum: Float = 0
        for s in samples { sum += s * s }
        let rms = (sum / Float(samples.count)).squareRoot()
        bufferPeak = max(bufferPeak, rms)
        trailingSilence = rms < silence ? trailingSilence + samples.count : 0

        let seconds = Double(buffer.count) / sampleRate
        if bufferPeak < silence, seconds > 2 {
            // Nothing but silence so far: drop it rather than send it to whisper.
            reset()
        } else if seconds >= maxSeconds || (seconds >= minSeconds && Double(trailingSilence) / sampleRate >= pauseSeconds) {
            emit()
        }
    }

    func flush() {
        lock.lock()
        defer { lock.unlock() }
        if bufferPeak >= silence, Double(buffer.count) / sampleRate > 0.5 { emit() } else { reset() }
    }

    private func emit() {
        let chunk = buffer
        let start = bufferStart
        reset()
        onChunk?(chunk, start)
    }

    private func reset() {
        buffer = []
        bufferPeak = 0
        trailingSilence = 0
    }
}

/// Captures the microphone ("Me") and everything the Mac plays ("Them") as two separate streams.
final class MeetingCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    /// 16 kHz mono chunks, tagged with speaker and start time.
    var onChunk: ((Speaker, [Float], TimeInterval) -> Void)?
    var onError: ((String) -> Void)?

    private var engine: AVAudioEngine?
    private var micChunker: SpeechChunker?
    private var stream: SCStream?
    private let systemChunker = SpeechChunker(sampleRate: 16000)
    private let systemQueue = DispatchQueue(label: "LocalFlow.systemAudio")

    func start(echoCancellation: Bool) async throws {
        systemChunker.onChunk = { [weak self] samples, start in self?.onChunk?(.them, samples, start) }
        try startMicrophone(echoCancellation: echoCancellation)
        do {
            try await startSystemAudio()
        } catch {
            stopMicrophone()
            throw error
        }
    }

    func stop() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        stopMicrophone()
        systemQueue.sync {}
        systemChunker.flush()
    }

    // MARK: Microphone

    private func startMicrophone(echoCancellation: Bool) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        var processed = false
        if echoCancellation {
            // Voice processing cancels the call audio coming out of the speakers, so
            // "Them" doesn't also get transcribed as "Me". Don't let it duck other audio.
            if (try? input.setVoiceProcessingEnabled(true)) != nil {
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
                processed = true
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw NSError(domain: "LocalFlow", code: 5, userInfo: [NSLocalizedDescriptionKey: "No microphone available"])
        }
        let chunker = SpeechChunker(sampleRate: format.sampleRate)
        chunker.onChunk = { [weak self] samples, start in
            self?.onChunk?(.me, AudioRecorder.resample(samples, from: format.sampleRate), start)
        }
        micChunker = chunker
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let channels = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            var mono: [Float]
            if processed || channelCount == 1 {
                // With voice processing, channel 0 carries the processed signal.
                mono = Array(UnsafeBufferPointer(start: channels[0], count: n))
            } else {
                mono = [Float](repeating: 0, count: n)
                for c in 0..<channelCount { for i in 0..<n { mono[i] += channels[c][i] / Float(channelCount) } }
            }
            chunker.append(mono)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch where processed {
            // Some input devices reject voice processing; fall back to the raw mic.
            input.removeTap(onBus: 0)
            try? input.setVoiceProcessingEnabled(false)
            return try startMicrophone(echoCancellation: false)
        }
        self.engine = engine
    }

    private func stopMicrophone() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        micChunker?.flush()
        micChunker = nil
    }

    // MARK: System audio (ScreenCaptureKit; needs Screen & System Audio Recording permission)

    private func startSystemAudio() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw NSError(domain: "LocalFlow", code: 6, userInfo: [NSLocalizedDescriptionKey: "No display found for audio capture"])
        }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 16000
        config.channelCount = 1
        // Video can't be turned off, so ask for the smallest, slowest stream possible.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: systemQueue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: systemQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        var bufferList = AudioBufferList()
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: &bufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer)
        guard status == noErr, let data = bufferList.mBuffers.mData else { return }
        let count = Int(bufferList.mBuffers.mDataByteSize) / MemoryLayout<Float>.size
        systemChunker.append(Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?("System audio capture stopped: \(error.localizedDescription)")
    }
}
