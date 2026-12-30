import Foundation
import CoreGraphics

struct TranscriptSegment: Identifiable {
    let id = UUID()
    let speaker: Speaker
    let start: TimeInterval
    let text: String
    /// Where this chunk sits in the session's recording of the other side.
    var otherAudio: Range<Int>?
    /// Which voice on the other side ("1", "2", ...), set when the meeting stops.
    var person: String?

    /// "Me", "Person 1", "Person 2", ..., or "Them" when the voice is unknown.
    var label: String {
        if speaker == .me { return Speaker.me.rawValue }
        return person.map { "Person \($0)" } ?? Speaker.them.rawValue
    }
}

/// One recorded meeting: live transcription, "what did I miss?", and the final summary.
/// The Markdown file is rewritten as segments arrive, so a crash loses at most one chunk.
@MainActor
final class MeetingSession: ObservableObject {
    enum Phase: Equatable {
        case starting, recording, finishing, summarizing, done
        case failed(String)
    }

    @Published var title = ""
    @Published private(set) var phase: Phase = .starting
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var summary: String?
    @Published private(set) var catchUpText: String?
    @Published private(set) var isCatchingUp = false
    @Published private(set) var pendingChunks = 0
    @Published var notice: String?
    @Published private(set) var needsPermission = false
    /// Names the user gave the other speakers, keyed by label ("Person 1" -> "Sarah").
    @Published private(set) var names: [String: String] = [:]
    var namedSummary: String? { summary.map(applyNames) }

    let startedAt = Date()
    private(set) var endedAt: Date?
    private(set) var fileURL: URL

    private let capture = MeetingCapture()
    private let speech: Transcriber
    private let cleaner: Cleaner
    private let diarizer = SpeakerDiarizer.make()
    private let config: Config
    private var queueTail: Task<Void, Never>?
    /// Every chunk from the other side, kept so the voices can be told apart at the end.
    /// About 230 MB per hour of the other side talking; fine for meetings.
    private var otherAudio: [Float] = []

    var isActive: Bool { phase == .starting || phase == .recording || phase == .finishing || phase == .summarizing }

    init(speech: Transcriber, cleaner: Cleaner, config: Config) {
        self.speech = speech
        self.cleaner = cleaner
        self.config = config
        fileURL = Self.folder(config).appendingPathComponent("\(Self.filePrefix(startedAt)) Meeting.md")
    }

    nonisolated static func folder(_ config: Config) -> URL {
        let url = URL(fileURLWithPath: (config.meetingsFolder as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func filePrefix(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: date)
    }

    // MARK: Recording

    func start() async {
        capture.onChunk = { [weak self] speaker, samples, start in
            Task { @MainActor in self?.enqueue(speaker: speaker, samples: samples, start: start) }
        }
        capture.onError = { [weak self] message in
            Task { @MainActor in self?.notice = message }
        }
        guard CGPreflightScreenCaptureAccess() else {
            phase = .failed("LocalFlow needs Screen & System Audio Recording permission to hear the other side of the call. Turn LocalFlow on under System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch LocalFlow.")
            needsPermission = true
            return
        }
        do {
            try await capture.start(echoCancellation: config.meetingEchoCancellation)
            phase = .recording
            save()
        } catch {
            phase = .failed("Couldn't start recording: \(error.localizedDescription). LocalFlow needs Microphone and Screen & System Audio Recording permission (System Settings → Privacy & Security).")
        }
    }

    /// For `--test-meeting`: run the pipeline on pre-recorded tracks instead of live capture.
    func startWithoutCapture() { phase = .recording }
    func feed(speaker: Speaker, samples: [Float], start: TimeInterval) {
        enqueue(speaker: speaker, samples: samples, start: start)
    }

    /// Chunks are transcribed one at a time, in arrival order.
    private func enqueue(speaker: Speaker, samples: [Float], start: TimeInterval) {
        pendingChunks += 1
        var range: Range<Int>?
        if speaker == .them {
            range = otherAudio.count..<otherAudio.count + samples.count
            otherAudio += samples
        }
        let previous = queueTail
        queueTail = Task { @MainActor in
            await previous?.value
            let wav = Recording(samples: samples, duration: 0, peakLevel: 0).wavData
            do {
                let text = try await speech.transcribe(wav: wav, prompt: prompt(for: speaker))
                if !text.isEmpty { insert(TranscriptSegment(speaker: speaker, start: start, text: text, otherAudio: range)) }
            } catch {
                notice = "Transcription error: \(error.localizedDescription)"
            }
            pendingChunks -= 1
        }
    }

    /// Glossary plus the speaker's last words, so whisper keeps names and context consistent.
    private func prompt(for speaker: Speaker) -> String? {
        var parts: [String] = []
        if !config.dictionary.isEmpty { parts.append("Glossary: \(config.dictionary.joined(separator: ", ")).") }
        if let last = segments.last(where: { $0.speaker == speaker }) { parts.append(String(last.text.suffix(200))) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func insert(_ segment: TranscriptSegment) {
        let index = segments.firstIndex { $0.start > segment.start } ?? segments.endIndex
        segments.insert(segment, at: index)
        save()
    }

    func name(for segment: TranscriptSegment) -> String { names[segment.label] ?? segment.label }

    /// The summary is written before the user may have named everyone, so names go in when shown.
    private func applyNames(_ text: String) -> String {
        names.filter { $0.key.hasPrefix("Person ") }.reduce(text) { text, entry in
            text.replacingOccurrences(of: "\\b\(entry.key)\\b", with: NSRegularExpression.escapedTemplate(for: entry.value),
                                      options: [.regularExpression, .caseInsensitive])
        }
    }

    /// Renames a speaker everywhere in the transcript. An empty name puts the label back.
    func rename(_ label: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[label] = name.isEmpty || name == label ? nil : name
        save()
    }

    func stop() async {
        guard phase == .recording else { return }
        phase = .finishing
        endedAt = Date()
        await capture.stop()
        // Let the final chunk callbacks land, then wait for the transcription queue to drain.
        try? await Task.sleep(nanoseconds: 200_000_000)
        while pendingChunks > 0 {
            await queueTail?.value
            await Task.yield()
        }
        await identifySpeakers()
        save()

        guard !segments.isEmpty else {
            summary = "_No speech was captured._"
            finish()
            return
        }
        guard cleaner.provider != .none else {
            finish()
            return
        }
        phase = .summarizing
        do {
            let text = try await cleaner.summarizeMeeting(transcript: transcriptText(), title: title)
            summary = text
            if title.isEmpty, let first = text.split(separator: "\n").first, first.hasPrefix("# ") {
                title = String(first.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
        } catch {
            notice = "Summary failed: \(error.localizedDescription). The transcript is saved."
        }
        finish()
    }

    /// Splits "Them" into Person 1, Person 2, ... now that the whole call is in.
    private func identifySpeakers() async {
        let indices = segments.indices.filter { segments[$0].otherAudio != nil }
        guard let diarizer, !indices.isEmpty else { return }
        do {
            let people = try await diarizer.people(in: otherAudio, ranges: indices.map { segments[$0].otherAudio! })
            for (i, person) in zip(indices, people) { segments[i].person = person }
        } catch {
            notice = "Couldn't tell the other speakers apart: \(error.localizedDescription)"
        }
        otherAudio = []
    }

    private func finish() {
        phase = .done
        save()
        // Name the file after the meeting now that there's a title.
        let name = title.trimmingCharacters(in: .whitespaces)
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?*\"<>|")).joined(separator: "-")
        guard !name.isEmpty else { return }
        let target = fileURL.deletingLastPathComponent()
            .appendingPathComponent("\(Self.filePrefix(startedAt)) \(name.prefix(80)).md")
        if target != fileURL, (try? FileManager.default.moveItem(at: fileURL, to: target)) != nil {
            fileURL = target
        }
    }

    // MARK: Catch-up

    func catchUp(minutes: Double = 5) async {
        guard !isCatchingUp else { return }
        let cutoff = Date().timeIntervalSince(startedAt) - minutes * 60
        let recent = segments.filter { $0.start >= cutoff }
        guard !recent.isEmpty else {
            catchUpText = "Nothing was said in the last \(Int(minutes)) minutes."
            return
        }
        guard cleaner.provider != .none else {
            catchUpText = "Catch-up needs a cleanup model."
            return
        }
        isCatchingUp = true
        defer { isCatchingUp = false }
        do {
            catchUpText = try await cleaner.catchUp(recentTranscript: transcriptText(recent))
        } catch {
            catchUpText = "Couldn't summarize: \(error.localizedDescription)"
        }
    }

    // MARK: Output

    static func timestamp(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    func transcriptText(_ segments: [TranscriptSegment]? = nil) -> String {
        (segments ?? self.segments)
            .map { "[\(Self.timestamp($0.start))] \(name(for: $0)): \($0.text)" }
            .joined(separator: "\n")
    }

    var markdown: String {
        let date = DateFormatter.localizedString(from: startedAt, dateStyle: .full, timeStyle: .short)
        let duration = Self.timestamp((endedAt ?? Date()).timeIntervalSince(startedAt))
        var out = "# \(title.isEmpty ? "Meeting" : title)\n\n_\(date) · \(duration)_\n\n"
        if let summary = namedSummary {
            // The summary's own "# Title" line is replaced by the header above.
            var lines = summary.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
            out += lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        } else if phase != .done {
            out += "_Recording in progress…_\n\n"
        }
        out += "## Transcript\n\n"
        out += segments.map { "**[\(Self.timestamp($0.start))] \(name(for: $0)):** \($0.text)" }.joined(separator: "\n\n")
        return out + "\n"
    }

    private func save() {
        try? markdown.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}
