import Foundation
import FluidAudio

/// Tells the voices on the other side of a call apart, on device (FluidAudio, Core ML).
final class SpeakerDiarizer: @unchecked Sendable {
    private let manager: OfflineDiarizerManager
    private let prepared: Task<Void, Error>

    /// Nil before macOS 15, where FluidAudio's offline diarization can crash in BNNS.
    static func make() -> SpeakerDiarizer? {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15 ? SpeakerDiarizer() : nil
    }

    private init() {
        let manager = OfflineDiarizerManager()
        self.manager = manager
        // Loads the models during the meeting; the first time, this downloads them (about 22 MB).
        prepared = Task { try await manager.prepareModels() }
    }

    /// For each sample range of `audio` (16 kHz mono), the voice that speaks most in it, numbered
    /// "1", "2", ... in order of first appearance, or nil where it heard no voice.
    func people(in audio: [Float], ranges: [Range<Int>]) async throws -> [String?] {
        try await prepared.value
        let segments: [TimedSpeakerSegment]
        do {
            segments = try await manager.process(audio: audio).segments
        } catch OfflineDiarizationError.noSpeechDetected {
            return ranges.map { _ in nil }
        }
        var numbers: [String: String] = [:]
        return ranges.map { range in
            let start = Float(range.lowerBound) / 16000, end = Float(range.upperBound) / 16000
            var spoken: [String: Float] = [:]
            for segment in segments {
                let overlap = min(end, segment.endTimeSeconds) - max(start, segment.startTimeSeconds)
                if overlap > 0 { spoken[segment.speakerId, default: 0] += overlap }
            }
            guard let id = spoken.max(by: { $0.value < $1.value })?.key else { return nil }
            if numbers[id] == nil { numbers[id] = String(numbers.count + 1) }
            return numbers[id]
        }
    }
}
