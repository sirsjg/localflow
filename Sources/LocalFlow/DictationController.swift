import Cocoa
import AVFoundation

/// The record -> transcribe -> clean up -> insert pipeline, driven by hotkey events.
final class DictationController {
    enum Mode: String { case dictation, command }

    enum State: Equatable {
        case idle
        case recording(mode: Mode, handsFree: Bool)
        case processing
    }

    private(set) var state: State = .idle { didSet { onStateChange?() } }
    var onStateChange: (() -> Void)?
    /// Set when something fails that the menu should show.
    var lastError: String?

    var config = Config()
    let hud = HUDController()
    let speech = Transcriber()
    let cleaner = Cleaner()
    let history = History()
    private let recorder = AudioRecorder()

    private var pressedAt = Date.distantPast
    private var lastTapAt = Date.distantPast
    private var context: AppContext?
    private var generation = 0
    private var showHUDWork: DispatchWorkItem?
    private var maxDurationWork: DispatchWorkItem?

    /// Presses shorter than this are taps (double-tap detection), not dictation.
    private let tapThreshold: TimeInterval = 0.3

    init() {
        recorder.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.hud.push(level: level) }
        }
    }

    func apply(config: Config) {
        self.config = config
        cleaner.config = config
        hud.model.stopHint = "\(HotkeyMonitor.displayName(config.dictationKey)) to stop · esc to cancel"
    }

    var isBusy: Bool { state != .idle }

    // MARK: Hotkeys

    func handle(_ event: HotkeyEvent) {
        switch (event, state) {
        case (.dictationDown, .idle):
            startRecording(mode: .dictation, handsFree: false)
        case (.dictationDown, .recording(.dictation, true)):
            stopAndProcess()
        case (.dictationUp, .recording(.dictation, false)):
            if Date().timeIntervalSince(pressedAt) < tapThreshold {
                cancelRecording()
                if config.handsFreeDoubleTap, Date().timeIntervalSince(lastTapAt) < 0.5 {
                    lastTapAt = .distantPast
                    startRecording(mode: .dictation, handsFree: true)
                } else {
                    lastTapAt = Date()
                }
            } else {
                stopAndProcess()
            }
        case (.commandDown, .idle):
            startRecording(mode: .command, handsFree: false)
        case (.commandUp, .recording(.command, _)):
            if Date().timeIntervalSince(pressedAt) < tapThreshold { cancelRecording() } else { stopAndProcess() }
        case (.chord, .recording(_, false)):
            // The hotkey was used as a modifier for a shortcut; not a dictation.
            cancelRecording()
        case (.escape, .recording):
            cancelRecording()
            hud.show(.message("Cancelled"), autoHideAfter: 0.8)
        case (.escape, .processing):
            generation += 1
            state = .idle
            hud.show(.message("Cancelled"), autoHideAfter: 0.8)
        default:
            break
        }
    }

    // MARK: Recording

    private func startRecording(mode: Mode, handsFree: Bool) {
        let app = NSWorkspace.shared.frontmostApplication
        let style = config.style(forBundleID: app?.bundleIdentifier)
        context = AppContext(appName: app?.localizedName ?? "Unknown app", bundleID: app?.bundleIdentifier,
                             styleName: style.name, styleInstructions: style.instructions)
        do {
            try recorder.start()
        } catch {
            fail("Microphone: \(error.localizedDescription)")
            return
        }
        pressedAt = Date()
        state = .recording(mode: mode, handsFree: handsFree)
        hud.resetLevels()

        // Only show the HUD once this is clearly a dictation and not a tap or shortcut.
        let showWork = DispatchWorkItem { [weak self] in
            guard let self, case .recording(let mode, let handsFree) = self.state else { return }
            self.hud.show(.listening(command: mode == .command, handsFree: handsFree))
            if self.config.playSounds { NSSound(named: "Tink")?.play() }
        }
        showHUDWork = showWork
        DispatchQueue.main.asyncAfter(deadline: .now() + (handsFree ? 0 : tapThreshold), execute: showWork)

        let limit = DispatchWorkItem { [weak self] in
            if case .recording = self?.state { self?.stopAndProcess() }
        }
        maxDurationWork = limit
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(config.maxRecordingSeconds), execute: limit)
    }

    private func cancelRecording() {
        showHUDWork?.cancel()
        maxDurationWork?.cancel()
        recorder.cancel()
        state = .idle
        hud.show(.hidden)
    }

    private func stopAndProcess() {
        guard case .recording(let mode, _) = state, let context else { return }
        showHUDWork?.cancel()
        maxDurationWork?.cancel()
        let recording = recorder.stop()
        if config.playSounds { NSSound(named: "Pop")?.play() }

        guard recording.duration > 0.4, recording.peakLevel > 0.003 else {
            state = .idle
            hud.show(.message("No speech detected"), autoHideAfter: 1.2)
            return
        }

        state = .processing
        generation += 1
        let myGeneration = generation
        let started = Date()
        hud.show(.working("Transcribing…"))

        Task { @MainActor in
            do {
                let prompt = config.dictionary.isEmpty ? nil : "Glossary: \(config.dictionary.joined(separator: ", "))."
                let raw = try await speech.transcribe(wav: recording.wavData, prompt: prompt)
                guard myGeneration == generation else { return }
                guard !raw.isEmpty else {
                    finish(message: "No speech detected")
                    return
                }
                switch mode {
                case .dictation:
                    try await insertDictation(raw: raw, context: context, generation: myGeneration,
                                              audioSeconds: recording.duration, started: started)
                case .command:
                    try await runCommand(instruction: raw, context: context, generation: myGeneration,
                                         audioSeconds: recording.duration, started: started)
                }
            } catch {
                guard myGeneration == generation else { return }
                fail(error.localizedDescription)
            }
        }
    }

    @MainActor
    private func insertDictation(raw: String, context: AppContext, generation myGeneration: Int,
                                 audioSeconds: Double, started: Date) async throws {
        var text = raw
        var warning: String?
        if cleaner.provider != .none {
            hud.show(.working("Polishing…"))
            do {
                text = try await cleaner.cleanDictation(raw, context: context)
            } catch {
                warning = "Cleanup failed, inserted raw text"
                lastError = error.localizedDescription
            }
        }
        guard myGeneration == generation else { return }
        text = Cleaner.postProcess(text, config: config)
        guard !text.isEmpty else {
            finish(message: "No speech detected")
            return
        }
        insert(text, restore: config.restoreClipboard ? TextInserter.snapshotClipboard() : nil)
        history.add(context: context, mode: Mode.dictation.rawValue, raw: raw, text: text,
                    audioSeconds: audioSeconds, latencySeconds: Date().timeIntervalSince(started))
        finish(message: warning)
    }

    @MainActor
    private func runCommand(instruction: String, context: AppContext, generation myGeneration: Int,
                            audioSeconds: Double, started: Date) async throws {
        guard cleaner.provider != .none else {
            finish(message: "Command mode needs a cleanup model")
            return
        }
        hud.show(.working("Working…"))
        let original = TextInserter.snapshotClipboard()
        let selection = await TextInserter.copySelection()
        let result = try await cleaner.runCommand(instruction, selection: selection, context: context)
        guard myGeneration == generation else {
            TextInserter.restoreClipboard(original)
            return
        }
        guard !result.isEmpty else {
            TextInserter.restoreClipboard(original)
            finish(message: "Nothing to insert")
            return
        }
        insert(result, restore: config.restoreClipboard ? original : nil)
        history.add(context: context, mode: Mode.command.rawValue, raw: instruction, text: result,
                    audioSeconds: audioSeconds, latencySeconds: Date().timeIntervalSince(started))
        finish(message: nil)
    }

    private func insert(_ text: String, restore: TextInserter.ClipboardSnapshot?) {
        if TextInserter.hasFocusedElement() {
            TextInserter.paste(text, restore: restore)
        } else {
            // Nowhere to type: leave it on the clipboard instead of losing it.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            hud.show(.message("No text field focused. Copied to clipboard"), autoHideAfter: 2)
        }
    }

    func pasteLast() {
        guard let last = history.recent(limit: 1).first else { return }
        TextInserter.paste(last.text, restore: config.restoreClipboard ? TextInserter.snapshotClipboard() : nil)
    }

    private func finish(message: String?) {
        state = .idle
        if let message {
            hud.show(.message(message), autoHideAfter: 1.8)
        } else if case .message = hud.model.state {
            // Keep the "copied to clipboard" notice visible.
        } else {
            hud.show(.hidden)
        }
    }

    private func fail(_ message: String) {
        lastError = message
        state = .idle
        hud.show(.message(message), autoHideAfter: 3)
        NSLog("LocalFlow: %@", message)
    }
}
