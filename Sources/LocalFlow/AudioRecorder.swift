import AVFoundation

struct Recording {
    let samples: [Float]  // 16 kHz mono
    let duration: TimeInterval
    let peakLevel: Float

    /// 16-bit PCM WAV, the format whisper.cpp expects.
    var wavData: Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1))  // PCM, mono
        append(UInt32(16000)); append(UInt32(32000))  // sample rate, byte rate
        append(UInt16(2)); append(UInt16(16))  // block align, bits per sample
        data.append(contentsOf: Array("data".utf8)); append(byteCount)
        data.reserveCapacity(data.count + samples.count * 2)
        for s in samples {
            append(Int16(max(-1, min(1, s)) * Float(Int16.max)))
        }
        return data
    }
}

/// Records the default input device into memory.
final class AudioRecorder {
    var onLevel: ((Float) -> Void)?

    private var engine: AVAudioEngine?
    private var samples: [Float] = []
    private var sampleRate: Double = 48000
    private var peak: Float = 0
    private let lock = NSLock()

    var isRecording: Bool { engine != nil }

    func start() throws {
        guard engine == nil else { return }
        // A fresh engine each time picks up input-device changes (AirPods, USB mics).
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "LocalFlow", code: 2, userInfo: [NSLocalizedDescriptionKey: "No microphone available"])
        }
        lock.lock(); samples.removeAll(keepingCapacity: true); peak = 0; lock.unlock()
        sampleRate = format.sampleRate
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<channelCount {
            let p = channels[c]
            for i in 0..<n { mono[i] += p[i] }
        }
        if channelCount > 1 {
            let scale = 1 / Float(channelCount)
            for i in 0..<n { mono[i] *= scale }
        }
        var sum: Float = 0
        for v in mono { sum += v * v }
        let rms = n > 0 ? (sum / Float(n)).squareRoot() : 0
        lock.lock()
        samples.append(contentsOf: mono)
        peak = max(peak, rms)
        lock.unlock()
        onLevel?(rms)
    }

    func stop() -> Recording {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        lock.lock()
        let captured = samples
        let peakLevel = peak
        samples = []
        lock.unlock()
        return Recording(
            samples: Self.resample(captured, from: sampleRate),
            duration: Double(captured.count) / sampleRate,
            peakLevel: peakLevel
        )
    }

    func cancel() { _ = stop() }

    static func resample(_ input: [Float], from rate: Double) -> [Float] {
        guard !input.isEmpty, rate != 16000,
              let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(input.count))
        else { return input }
        inBuffer.frameLength = AVAudioFrameCount(input.count)
        input.withUnsafeBufferPointer { inBuffer.floatChannelData![0].update(from: $0.baseAddress!, count: input.count) }
        let capacity = AVAudioFrameCount(Double(input.count) * 16000 / rate) + 4096
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return input }
        var fed = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return inBuffer
        }
        if error != nil { return input }
        return Array(UnsafeBufferPointer(start: outBuffer.floatChannelData![0], count: Int(outBuffer.frameLength)))
    }
}
