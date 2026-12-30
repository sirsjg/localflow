import XCTest
@testable import LocalFlow

final class LocalFlowTests: XCTestCase {
    func testExtractTakesTaggedText() {
        XCTAssertEqual(Cleaner.extract(tag: "cleaned", from: "Sure!\n<cleaned>\nHello there.\n</cleaned>"), "Hello there.")
        XCTAssertEqual(Cleaner.extract(tag: "cleaned", from: "<cleaned>cut off"), "cut off")
        XCTAssertEqual(Cleaner.extract(tag: "cleaned", from: "  no tags  "), "no tags")
    }

    func testPostProcessAppliesReplacementsAndSnippets() {
        var config = Config()
        config.replacements = ["wisper flow": "Wispr Flow"]
        config.snippets = [Snippet(trigger: "my calendar link", expansion: "https://cal.example/$me")]
        XCTAssertEqual(Cleaner.postProcess("I use Wisper Flow.  \nBook via my calendar link", config: config),
                       "I use Wispr Flow.\nBook via https://cal.example/$me")
        // Whole words only.
        config.replacements = ["cat": "dog"]
        XCTAssertEqual(Cleaner.postProcess("cat concatenate", config: config), "dog concatenate")
    }

    func testStripNonSpeech() {
        XCTAssertEqual(WhisperServer.stripNonSpeech(" [BLANK_AUDIO] "), "")
        XCTAssertEqual(WhisperServer.stripNonSpeech("Thank you."), "")
        XCTAssertEqual(WhisperServer.stripNonSpeech("(music) Thank you for coming."), "Thank you for coming.")
    }

    func testStyleForBundleID() {
        let config = Config()
        XCTAssertEqual(config.style(forBundleID: "com.tinyspeck.slackmacgap").name, "casual")
        XCTAssertEqual(config.style(forBundleID: "com.jetbrains.intellij").name, "code")
        XCTAssertEqual(config.style(forBundleID: "com.example.unknown").name, "default")
        XCTAssertEqual(config.style(forBundleID: nil).name, "default")
    }

    func testProviderSelection() {
        let cleaner = Cleaner()
        cleaner.config.cleanupProvider = "none"
        XCTAssertEqual(cleaner.provider, .none)
        cleaner.config.cleanupProvider = "ollama"
        XCTAssertEqual(cleaner.provider, .ollama(model: cleaner.config.ollamaModel))
        cleaner.config.cleanupProvider = "openai"
        cleaner.config.openaiBaseURL = "https://api.example.com/v1"
        cleaner.config.openaiModel = "some-model"
        XCTAssertEqual(cleaner.provider, .openai(model: "some-model", host: "api.example.com"))
    }

    func testPostRejectsBadBaseURL() {
        XCTAssertThrowsError(try HTTP.post("not a url", "chat/completions", timeout: 1))
        XCTAssertThrowsError(try HTTP.post("", "chat/completions", timeout: 1))
        let request = try? HTTP.post("http://127.0.0.1:1234/v1", "chat/completions", timeout: 1, bearer: "k")
        XCTAssertEqual(request?.url?.absoluteString, "http://127.0.0.1:1234/v1/chat/completions")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "authorization"), "Bearer k")
    }

    func testMultipartBody() {
        var request = URLRequest(url: URL(string: "http://127.0.0.1")!)
        let body = String(decoding: HTTP.multipart(wav: Data("RIFF".utf8), fields: [("model", "m")], into: &request), as: UTF8.self)
        let boundary = request.value(forHTTPHeaderField: "content-type")!.components(separatedBy: "boundary=")[1]
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"audio.wav\""))
        XCTAssertTrue(body.contains("name=\"model\"\r\n\r\nm\r\n"))
        XCTAssertTrue(body.hasSuffix("--\(boundary)--\r\n"))
    }

    func testUpdateVersions() {
        let cask = "cask \"localflow\" do\n  version \"1.2.3\"\n  sha256 \"abc\"\nend\n"
        XCTAssertEqual(UpdateChecker.parseCaskVersion(cask), "1.2.3")
        XCTAssertNil(UpdateChecker.parseCaskVersion("404: Not Found"))
        XCTAssertTrue(UpdateChecker.isNewer("0.2.0", than: "0.1.9"))
        XCTAssertTrue(UpdateChecker.isNewer("0.10.0", than: "0.9.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.2.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.2.0-beta.1", than: "0.1.0"))
    }

    func testConfigChanges() {
        var edited = Config()
        XCTAssertTrue(edited.changes(from: Config()).isEmpty)
        edited.dictationKey = "fn"
        edited.playSounds = false
        edited.dictionary = ["Kubernetes"]
        let changes = edited.changes(from: Config())
        XCTAssertEqual(Set(changes.keys), ["dictationKey", "playSounds", "dictionary"])
        XCTAssertEqual(changes["dictationKey"] as? String, "fn")
        XCTAssertEqual(changes["playSounds"] as? Bool, false)
    }
}
