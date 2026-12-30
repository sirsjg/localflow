import Foundation

struct Snippet: Codable {
    var trigger: String
    var expansion: String
}

/// User configuration, stored as JSON in ~/Library/Application Support/LocalFlow/config.json.
/// Keys missing from the file fall back to the defaults below.
struct Config: Codable {
    /// Hold to dictate; double-tap for hands-free. One of: rightOption, leftOption,
    /// rightCommand, leftCommand, rightControl, rightShift, fn.
    var dictationKey = "rightOption"
    /// Hold to speak an instruction that edits the selected text (or writes new text).
    var commandKey = "rightCommand"
    var handsFreeDoubleTap = true
    var playSounds = true
    var maxRecordingSeconds = 600

    /// local | openai. "local" runs whisper.cpp on this Mac; "openai" sends audio to an
    /// OpenAI-compatible transcription API (OpenAI, Groq, a self-hosted server, ...).
    var speechProvider = "local"
    /// Base URL of the OpenAI-compatible speech API; "/audio/transcriptions" is appended.
    var speechBaseURL = "https://api.openai.com/v1"
    /// Model name to send to the speech API. Required when speechProvider is "openai".
    var speechModel = ""

    /// Where whisper-server lives. If it isn't there, the usual Homebrew locations are tried.
    var whisperServerPath = "/opt/homebrew/bin/whisper-server"
    var whisperModel = "ggml-large-v3-turbo.bin"
    var vadModel = "ggml-silero-v5.1.2.bin"
    var whisperPort = 8178
    var whisperThreads = 8
    /// Spoken language code ("en", "de", ...) or "auto".
    var language = "en"

    /// auto | anthropic | openai | ollama | none. "auto" uses Claude when an Anthropic key is set,
    /// then the OpenAI-compatible service when it has a key and a model, otherwise Ollama.
    var cleanupProvider = "auto"
    /// Base URL of an OpenAI-compatible chat API; "/chat/completions" is appended.
    var openaiBaseURL = "https://api.openai.com/v1"
    /// Model name to send to that API. Required when cleanupProvider is "openai".
    var openaiModel = ""
    var anthropicModel = "claude-opus-5-5"
    var anthropicEffort = "low"
    var ollamaURL = "http://127.0.0.1:11434"
    var ollamaModel = "qwen3:4b-instruct"
    /// "off", "default", or a level such as "low" (gpt-oss).
    var ollamaThink = "off"
    /// Context window for Ollama requests; large enough for an hour-long meeting transcript.
    var ollamaContextTokens = 32768
    var cleanupTimeoutSeconds = 30.0

    /// Meeting notes are saved here as Markdown.
    var meetingsFolder = "~/Documents/LocalFlow Meetings"
    /// Cancel speaker echo so call audio from speakers isn't also transcribed as "Me".
    var meetingEchoCancellation = true
    /// Offer to take notes when a call app (Zoom, Teams, Meet, ...) starts using the microphone.
    var meetingDetection = true

    /// Words and names to spell correctly (biases both whisper and the cleanup model).
    var dictionary: [String] = []
    /// Deterministic fixes applied after cleanup, e.g. {"wisper flow": "Wispr Flow"}.
    var replacements: [String: String] = [:]
    /// Say the trigger phrase, get the expansion.
    var snippets: [Snippet] = []

    /// Bundle ID (or prefix ending in "*") -> style name.
    var appStyles: [String: String] = Config.defaultAppStyles
    var styles: [String: String] = Config.defaultStyles

    /// Put the previous clipboard contents back after pasting.
    var restoreClipboard = true

    static let defaultStyles: [String: String] = [
        "default": "Clear, natural prose with standard punctuation and capitalization.",
        "casual": "Chat message. Casual and concise, sentence case. Drop the final period when the message is a single short sentence. Don't add greetings or sign-offs the speaker didn't say.",
        "formal": "Email or document. Complete sentences, proper punctuation, paragraph breaks between ideas. If the speaker dictates a greeting or sign-off, put each on its own line.",
        "code": "Technical context (code editor, terminal, or AI coding assistant). Preserve identifiers, file names, commands, flags, and version numbers exactly; write spoken identifiers in their code form (camelCase, snake_case, file.ext). Plain prose otherwise, no flourishes.",
    ]

    static let defaultAppStyles: [String: String] = [
        "com.tinyspeck.slackmacgap": "casual",
        "com.apple.MobileSMS": "casual",
        "com.hnc.Discord": "casual",
        "net.whatsapp.WhatsApp": "casual",
        "ru.keepcoder.Telegram": "casual",
        "com.microsoft.teams2": "casual",
        "com.apple.mail": "formal",
        "com.microsoft.Outlook": "formal",
        "com.superhuman.electron": "formal",
        "com.microsoft.Word": "formal",
        "com.apple.iWork.Pages": "formal",
        "com.microsoft.VSCode": "code",
        "com.todesktop.230313mzl4w4u92": "code",
        "com.apple.dt.Xcode": "code",
        "com.apple.Terminal": "code",
        "com.googlecode.iterm2": "code",
        "com.mitchellh.ghostty": "code",
        "dev.warp.Warp-Stable": "code",
        "dev.zed.Zed": "code",
        "com.jetbrains.*": "code",
    ]

    static var supportDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalFlow", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var modelsDir: URL { supportDir.appendingPathComponent("models", isDirectory: true) }
    static var fileURL: URL { supportDir.appendingPathComponent("config.json") }

    var whisperModelPath: String { Config.modelsDir.appendingPathComponent(whisperModel).path }

    /// The configured whisper-server, or one in a usual Homebrew location (Apple silicon, Intel).
    var resolvedWhisperServerPath: String? {
        let candidates = [(whisperServerPath as NSString).expandingTildeInPath,
                          "/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Everything the speech engine depends on; a change here means it has to restart.
    var speechSettings: [String] {
        [speechProvider, speechBaseURL, speechModel, whisperServerPath, whisperModel, vadModel,
         String(whisperPort), String(whisperThreads), language]
    }
    var vadModelPath: String { Config.modelsDir.appendingPathComponent(vadModel).path }

    func style(forBundleID bundleID: String?) -> (name: String, instructions: String) {
        var name = "default"
        if let id = bundleID {
            if let exact = appStyles[id] {
                name = exact
            } else if let match = appStyles.first(where: { $0.key.hasSuffix("*") && id.hasPrefix(String($0.key.dropLast())) }) {
                name = match.value
            }
        }
        return (name, styles[name] ?? styles["default"] ?? Config.defaultStyles["default"]!)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private var dictionaryValue: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Config.encoder.encode(self))) as? [String: Any] ?? [:]
    }

    /// The settings that differ from `other`, as config-file keys and values.
    func changes(from other: Config) -> [String: Any] {
        let old = other.dictionaryValue
        return dictionaryValue.filter { key, value in !(value as AnyObject).isEqual(old[key]) }
    }

    /// Changes these settings in the config file without rewriting the rest of it.
    static func patchFile(_ changes: [String: Any]) {
        guard !changes.isEmpty,
              var json = (try? Data(contentsOf: fileURL)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        else { return }
        json.merge(changes) { _, new in new }
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: fileURL)
        }
    }

    /// Loads the config file, writing a default one on first run. Unknown or missing
    /// keys are tolerated by overlaying the file onto the encoded defaults.
    static func load() throws -> Config {
        let url = fileURL
        let defaults = Config()
        let encoder = Config.encoder
        guard FileManager.default.fileExists(atPath: url.path) else {
            try encoder.encode(defaults).write(to: url)
            return defaults
        }
        let base = try JSONSerialization.jsonObject(with: encoder.encode(defaults)) as! [String: Any]
        guard let user = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw NSError(domain: "LocalFlow", code: 1, userInfo: [NSLocalizedDescriptionKey: "config.json must be a JSON object"])
        }
        let merged = base.merging(user) { _, new in new }
        return try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: merged))
    }
}
