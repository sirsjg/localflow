import Foundation

/// Runs whisper.cpp's HTTP server as a child process so the model stays loaded in memory.
final class WhisperServer {
    private var process: Process?
    private var port = 8178
    private var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    static var logURL: URL {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/LocalFlow", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("whisper-server.log")
    }

    func start(config: Config) async throws {
        stop()
        port = config.whisperPort
        let fm = FileManager.default
        guard let serverPath = config.resolvedWhisperServerPath else {
            throw HTTP.error("whisper-server not found at \(config.whisperServerPath). Run: brew install whisper-cpp")
        }
        guard fm.fileExists(atPath: config.whisperModelPath) else {
            throw HTTP.error("Speech model missing: \(config.whisperModelPath). Run ./setup.sh")
        }
        // An orphaned server from a previous run that crashed is still usable.
        if await isReady() { return }

        var args = [
            "-m", config.whisperModelPath,
            "--host", "127.0.0.1", "--port", String(port),
            "-t", String(config.whisperThreads),
            "-l", config.language,
            "--suppress-nst", "--no-timestamps",
        ]
        if fm.fileExists(atPath: config.vadModelPath) {
            args += ["--vad", "-vm", config.vadModelPath]
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: serverPath)
        process.arguments = args
        fm.createFile(atPath: Self.logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: Self.logURL)
        process.standardOutput = log
        process.standardError = log
        try process.run()
        self.process = process

        for _ in 0..<120 {
            if !process.isRunning {
                throw HTTP.error("whisper-server exited; see \(Self.logURL.path)")
            }
            if await isReady() { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw HTTP.error("whisper-server did not start within 30s; see \(Self.logURL.path)")
    }

    func stop() {
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func isReady() async -> Bool {
        var request = URLRequest(url: baseURL)
        request.timeoutInterval = 1
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    func transcribe(wav: Data, prompt: String?) async throws -> String {
        var request = try HTTP.post(baseURL.absoluteString, "inference", timeout: 120)
        var fields = [("response_format", "json"), ("temperature", "0.0")]
        if let prompt, !prompt.isEmpty { fields.append(("prompt", prompt)) }
        let body = HTTP.multipart(wav: wav, fields: fields, into: &request)
        let json = try await HTTP.json(request, body: body, service: "Transcription")
        if let message = json["error"] as? String { throw HTTP.error("Transcription failed: \(message)") }
        return Self.stripNonSpeech(json["text"] as? String ?? "")
    }

    /// Removes markers like [BLANK_AUDIO] or (music) and whisper's stock hallucinations on silence.
    static func stripNonSpeech(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"\[[^\]]*\]|\((?:music|silence|inaudible|applause|laughter|noise)[^)]*\)"#,
                                          with: "", options: [.regularExpression, .caseInsensitive])
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        let hallucinations: Set<String> = ["thank you.", "thanks for watching!", "thank you for watching.", "you", "bye.", "."]
        if hallucinations.contains(t.lowercased()) { return "" }
        return t
    }
}
