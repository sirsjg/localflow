import Cocoa
import AVFoundation
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = DictationController()
    private let hotkeys = HotkeyMonitor()
    private var statusItem: NSStatusItem!
    private var speechStatus = "Starting speech model…"
    private var configError: String?
    private var tapRetryTimer: Timer?
    private var meeting: MeetingSession?
    private var meetingWindow: MeetingWindowController?
    private let detector = MeetingDetector()
    private let prompt = MeetingPrompt()
    private let permissions = PermissionsWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        controller.onStateChange = { [weak self] in self?.updateIcon() }
        hotkeys.onEvent = { [weak self] in self?.controller.handle($0) }
        hotkeys.shouldCaptureEscape = { [weak self] in self?.controller.isBusy ?? false }

        detector.onStart = { [weak self] in self?.meetingDetected($0) }
        detector.onEnd = { [weak self] in self?.meetingEnded($0) }

        loadConfig()
        startHotkeys()
        // Ask about the optional screen-audio permission once; keep asking for the required ones.
        let askedScreen = UserDefaults.standard.bool(forKey: "askedScreenRecording")
        if !permissions.model.requiredGranted || (!permissions.model.screenRecording && !askedScreen) {
            UserDefaults.standard.set(true, forKey: "askedScreenRecording")
            permissions.show()
        }
        startSpeech()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard meeting?.isActive == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A meeting is still being recorded or summarized"
        alert.informativeText = "The transcript so far is already saved. Quit anyway?"
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.speech.stop()
    }

    // MARK: Setup

    private func loadConfig() {
        do {
            let config = try Config.load()
            configError = nil
            controller.apply(config: config)
            controller.cleaner.warmUp()
            hotkeys.dictationKey = HotkeyMonitor.key(named: config.dictationKey)
            hotkeys.commandKey = HotkeyMonitor.key(named: config.commandKey)
            if config.meetingDetection { detector.start() } else { detector.stop() }
        } catch {
            configError = "Config error: \(error.localizedDescription)"
        }
    }

    /// The event tap can only be created once Accessibility is granted, so keep trying.
    private func startHotkeys() {
        if hotkeys.start() { return }
        tapRetryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                if self.hotkeys.start() {
                    timer.invalidate()
                    self.updateIcon()
                }
            }
        }
    }

    private func startSpeech() {
        speechStatus = "Starting speech model…"
        updateIcon()
        let config = controller.config
        Task { @MainActor in
            do {
                try await controller.speech.start(config: config)
                speechStatus = "ready"
            } catch {
                speechStatus = error.localizedDescription
            }
            updateIcon()
        }
    }

    private func updateIcon() {
        let symbol: String
        if meeting?.phase == .recording, controller.state == .idle {
            statusItem.button?.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "LocalFlow (recording meeting)")
            return
        }
        switch controller.state {
        case .recording: symbol = "waveform.circle.fill"
        case .processing: symbol = "ellipsis.circle"
        case .idle: symbol = (speechStatus == "ready" && hotkeys.isRunning) ? "waveform" : "waveform.slash"
        }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "LocalFlow")
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let config = controller.config

        func info(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        if let configError { info("⚠️ \(configError)") }
        permissions.model.refresh()
        if !permissions.model.requiredGranted {
            menu.addItem(withTitle: "⚠️ Permissions needed…", action: #selector(showPermissions), keyEquivalent: "").target = self
        }
        if speechStatus == "ready" {
            info("Hold \(HotkeyMonitor.displayName(config.dictationKey)) to dictate · double-tap for hands-free")
            info("Hold \(HotkeyMonitor.displayName(config.commandKey)) for command mode")
        } else {
            info(speechStatus)
        }
        info("Speech: \(controller.speech.label)")
        info("Cleanup: \(controller.cleaner.provider.label)")
        if let error = controller.lastError { info("Last error: \(error.prefix(80))") }
        let week = controller.history.stats(days: 7)
        if week.words > 0 {
            let wpm = week.seconds > 0 ? Int(Double(week.words) / (week.seconds / 60)) : 0
            info("This week: \(week.words) words · \(wpm) wpm")
        }

        menu.addItem(.separator())
        if let meeting, meeting.phase == .recording {
            menu.addItem(withTitle: "Stop Meeting & Summarize", action: #selector(stopMeeting), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Show Meeting Window", action: #selector(showMeeting), keyEquivalent: "").target = self
        } else if meeting?.isActive == true {
            menu.addItem(withTitle: "Show Meeting Window (summarizing…)", action: #selector(showMeeting), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: "Start Meeting Notes", action: #selector(startMeeting), keyEquivalent: "m").target = self
            if meeting != nil {
                menu.addItem(withTitle: "Show Last Meeting", action: #selector(showMeeting), keyEquivalent: "").target = self
            }
        }
        menu.addItem(withTitle: "Open Meetings Folder", action: #selector(openMeetingsFolder), keyEquivalent: "").target = self
        let detect = NSMenuItem(title: "Offer Notes When a Call Starts", action: #selector(toggleMeetingDetection), keyEquivalent: "")
        detect.target = self
        detect.state = config.meetingDetection ? .on : .off
        menu.addItem(detect)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Paste Last Transcript", action: #selector(pasteLast), keyEquivalent: "").target = self
        let recentItem = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
        let recent = NSMenu()
        for entry in controller.history.recent(limit: 15) {
            let title = entry.text.replacingOccurrences(of: "\n", with: " ")
            let item = NSMenuItem(title: String(title.prefix(70)) + (title.count > 70 ? "…" : ""),
                                  action: #selector(copyEntry(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.text
            item.toolTip = "\(entry.appName) · \(entry.mode)\n\nHeard: \(entry.raw)"
            recent.addItem(item)
        }
        if recent.items.isEmpty { recent.addItem(withTitle: "Nothing yet", action: nil, keyEquivalent: "") }
        recentItem.submenu = recent
        menu.addItem(recentItem)

        menu.addItem(.separator())
        let keysItem = NSMenuItem(title: "API Keys", action: nil, keyEquivalent: "")
        let keys = NSMenu()
        for key in Keychain.Key.allCases {
            let item = NSMenuItem(title: "\(Self.keyNames[key]!)…", action: #selector(setAPIKey(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = Keychain.get(key) != nil ? .on : .off
            keys.addItem(item)
        }
        keysItem.submenu = keys
        menu.addItem(keysItem)
        menu.addItem(withTitle: "Edit Config…", action: #selector(editConfig), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Reload Config", action: #selector(reloadConfig), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "Open Data Folder", action: #selector(openDataFolder), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Permissions…", action: #selector(showPermissions), keyEquivalent: "").target = self
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit LocalFlow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    // MARK: Meeting detection

    private func meetingDetected(_ detected: DetectedMeeting) {
        guard meeting?.isActive != true else { return }
        prompt.show(icon: detected.icon, title: "\(detected.name) call started",
                    subtitle: "Take notes with LocalFlow?", primary: "Take Notes", secondary: "Not Now") { [weak self] in
            self?.beginMeeting(activateWindow: false)
        }
    }

    private func meetingEnded(_ detected: DetectedMeeting) {
        guard let meeting, meeting.phase == .recording else { return }
        prompt.show(icon: detected.icon, title: "\(detected.name) call ended",
                    subtitle: "Stop recording and summarize?", primary: "Stop & Summarize", secondary: "Keep Recording",
                    autoDismissAfter: 60) { [weak self] in
            self?.stopMeeting()
        }
    }

    @objc private func toggleMeetingDetection() {
        controller.config.meetingDetection.toggle()
        let enabled = controller.config.meetingDetection
        if enabled { detector.start() } else { detector.stop() }
        // Persist the switch without rewriting the rest of the user's config file.
        if var json = (try? Data(contentsOf: Config.fileURL)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
            json["meetingDetection"] = enabled
            if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                try? data.write(to: Config.fileURL)
            }
        }
    }

    @objc private func startMeeting() {
        beginMeeting(activateWindow: true)
    }

    private func beginMeeting(activateWindow: Bool) {
        prompt.dismiss()
        guard speechStatus == "ready" else {
            controller.hud.show(.message("Speech model isn't ready yet"), autoHideAfter: 2)
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            permissions.show()
            return
        }
        let session = MeetingSession(speech: controller.speech, cleaner: controller.cleaner, config: controller.config)
        meeting = session
        let window = MeetingWindowController(session: session) { [weak self] in self?.stopMeeting() }
        meetingWindow = window
        window.show(activate: activateWindow)
        Task { @MainActor in
            await session.start()
            updateIcon()
        }
    }

    @objc private func stopMeeting() {
        guard let meeting else { return }
        prompt.dismiss()
        meetingWindow?.show()
        Task { @MainActor in
            await meeting.stop()
            updateIcon()
        }
        updateIcon()
    }

    @objc private func showMeeting() {
        meetingWindow?.show()
    }

    @objc private func openMeetingsFolder() {
        NSWorkspace.shared.open(MeetingSession.folder(controller.config))
    }

    @objc private func pasteLast() {
        // Let the menu close and focus return to the previous app first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.controller.pasteLast() }
    }

    @objc private func copyEntry(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static let keyNames: [Keychain.Key: String] = [
        .anthropic: "Anthropic", .openai: "OpenAI-Compatible Cleanup", .speech: "OpenAI-Compatible Speech",
    ]
    private static let keyHelp: [Keychain.Key: String] = [
        .anthropic: "Used to clean up dictation and summarize meetings with Claude.",
        .openai: "Sent to the service at openaiBaseURL in your config, for cleanup and summaries.",
        .speech: "Sent to the service at speechBaseURL in your config. Only needed when it differs from the cleanup service.",
    ]

    @objc private func setAPIKey(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? Keychain.Key else { return }
        let alert = NSAlert()
        alert.messageText = "\(Self.keyNames[key]!) API key"
        alert.informativeText = "\(Self.keyHelp[key]!) Stored in your login keychain. Leave empty to remove it."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = Keychain.get(key) != nil ? "A key is saved" : "Paste the key"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Keychain.set(key, field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        controller.cleaner.warmUp()
    }

    @objc private func editConfig() {
        _ = try? Config.load()  // writes the default file if missing
        NSWorkspace.shared.open([Config.fileURL], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func reloadConfig() {
        let before = controller.config
        loadConfig()
        let after = controller.config
        if before.speechSettings != after.speechSettings || speechStatus != "ready" { startSpeech() }
    }

    @objc private func openDataFolder() {
        NSWorkspace.shared.open(Config.supportDir)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            controller.lastError = "Launch at login: \(error.localizedDescription)"
        }
    }

    @objc private func showPermissions() {
        permissions.show()
    }
}
