import Foundation

/// Speech-to-text. Uses the local whisper server, or an OpenAI-compatible transcription API
/// when `speechProvider` is "openai".
final class Transcriber {
    private let server = WhisperServer()
    private var config = Config()

    private var isRemote: Bool { config.speechProvider == "openai" }

    /// What the menu shows, e.g. "On this Mac (ggml-large-v3-turbo.bin)".
    var label: String {
        isRemote ? "\(config.speechModel) at \(HTTP.host(config.speechBaseURL))" : "On this Mac (\(config.whisperModel))"
    }

    /// Gets ready to transcribe: starts the local server, or checks the remote settings.
    func start(config: Config) async throws {
        self.config = config
        switch config.speechProvider {
        case "local":
            try await server.start(config: config)
        case "openai":
            server.stop()
            guard !config.speechModel.isEmpty else { throw HTTP.error("Set speechModel in the config to use an external speech service") }
            _ = try HTTP.post(config.speechBaseURL, "audio/transcriptions", timeout: 1)
        default:
            throw HTTP.error("Unknown speechProvider \"\(config.speechProvider)\"; use \"local\" or \"openai\"")
        }
    }

    func stop() { server.stop() }

    /// Transcribes 16 kHz mono WAV audio. `prompt` biases spelling (glossary, previous words).
    func transcribe(wav: Data, prompt: String?) async throws -> String {
        guard isRemote else { return try await server.transcribe(wav: wav, prompt: prompt) }
        var request = try HTTP.post(config.speechBaseURL, "audio/transcriptions", timeout: 120, bearer: apiKey)
        var fields = [("model", config.speechModel), ("response_format", "json"), ("temperature", "0")]
        if config.language != "auto" { fields.append(("language", config.language)) }
        if let prompt, !prompt.isEmpty { fields.append(("prompt", prompt)) }
        let body = HTTP.multipart(wav: wav, fields: fields, into: &request)
        let json = try await HTTP.json(request, body: body, service: "Speech service")
        return WhisperServer.stripNonSpeech(json["text"] as? String ?? "")
    }

    /// The speech key, or the cleanup service's key when both point at the same service.
    /// A key is never sent to a different service than the one it was entered for.
    private var apiKey: String? {
        Keychain.get(.speech) ?? (config.speechBaseURL == config.openaiBaseURL ? Keychain.get(.openai) : nil)
    }
}
