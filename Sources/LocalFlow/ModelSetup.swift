import Foundation

/// Whether a local model is in place, for the setup window.
enum ModelState: Equatable {
    /// An external service does this job, so there is nothing to install.
    case notNeeded
    case ready
    /// Something to download; the text says what and how big.
    case missing(String)
    /// Fraction done, or nil when the size is unknown.
    case downloading(Double?)
    /// Something the user has to fix outside the app.
    case blocked(String)
}

/// Checks for and downloads the local speech and cleanup models, so a Homebrew install needs
/// no setup script.
@MainActor
final class ModelSetup: ObservableObject {
    @Published private(set) var speech = ModelState.notNeeded
    @Published private(set) var cleanup = ModelState.notNeeded
    @Published var error: String?
    var config = Config()
    /// The cleanup service in use ("auto" already resolved).
    var usesOllama = false
    /// Called when the speech model has arrived, so the speech engine can start.
    var onSpeechReady: (() -> Void)?
    private var observation: NSKeyValueObservation?

    static let whisperModelsURL = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/"
    static let vadModelsURL = "https://huggingface.co/ggml-org/whisper-vad/resolve/main/"

    func refresh() {
        if case .downloading = speech {} else { speech = speechState() }
        if case .downloading = cleanup { return }
        guard usesOllama else { cleanup = .notNeeded; return }
        Task { cleanup = await ollamaState() }
    }

    private func speechState() -> ModelState {
        guard config.speechProvider == "local" else { return .notNeeded }
        guard config.resolvedWhisperServerPath != nil else {
            return .blocked("whisper.cpp is missing. In Terminal, run: brew install whisper-cpp")
        }
        return FileManager.default.fileExists(atPath: config.whisperModelPath) ? .ready : .missing("About 1.6 GB")
    }

    private func ollamaState() async -> ModelState {
        guard let url = URL(string: config.ollamaURL)?.appendingPathComponent("api/tags"),
              let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 3)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .blocked("Ollama isn't running. Install it from ollama.com, or pick another cleanup service in Settings.") }
        let names = (json["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let wanted = config.ollamaModel
        return names.contains { $0 == wanted || $0 == wanted + ":latest" } ? .ready : .missing(wanted)
    }

    func downloadSpeech() {
        guard case .missing = speech else { return }
        error = nil
        speech = .downloading(0)
        let config = config
        Task {
            do {
                try FileManager.default.createDirectory(at: Config.modelsDir, withIntermediateDirectories: true)
                // The small voice-activity model first; it is optional, so its failure isn't fatal.
                if !FileManager.default.fileExists(atPath: config.vadModelPath) {
                    try? await download(Self.vadModelsURL + config.vadModel, to: config.vadModelPath, report: false)
                }
                try await download(Self.whisperModelsURL + config.whisperModel, to: config.whisperModelPath, report: true)
                speech = .ready
                onSpeechReady?()
            } catch {
                self.error = "Speech model download failed: \(error.localizedDescription)"
                speech = speechState()
            }
        }
    }

    private func download(_ source: String, to path: String, report: Bool) async throws {
        guard let url = URL(string: source) else { throw HTTP.error("Bad model URL: \(source)") }
        let file: URL = try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: url) { file, response, error in
                guard let file, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    return continuation.resume(throwing: error ?? HTTP.error("HTTP \(status) from \(url.host ?? "server")"))
                }
                // The temporary file is deleted when this handler returns, so move it first.
                let kept = URL(fileURLWithPath: path + ".part")
                try? FileManager.default.removeItem(at: kept)
                do {
                    try FileManager.default.moveItem(at: file, to: kept)
                    continuation.resume(returning: kept)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            if report {
                observation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in
                        if case .downloading = self?.speech { self?.speech = .downloading(fraction) }
                    }
                }
            }
            task.resume()
        }
        try? FileManager.default.removeItem(atPath: path)
        try FileManager.default.moveItem(at: file, to: URL(fileURLWithPath: path))
    }

    /// Asks Ollama to pull the cleanup model. Ollama reports no usable progress this way.
    func downloadCleanup() {
        guard case .missing = cleanup else { return }
        error = nil
        cleanup = .downloading(nil)
        let config = config
        Task {
            do {
                let request = try HTTP.post(config.ollamaURL, "api/pull", timeout: 3600)
                let body = try JSONSerialization.data(withJSONObject: ["model": config.ollamaModel, "stream": false])
                _ = try await HTTP.json(request, body: body, service: "Ollama")
            } catch {
                self.error = "Cleanup model download failed: \(error.localizedDescription)"
            }
            cleanup = await ollamaState()
        }
    }
}
