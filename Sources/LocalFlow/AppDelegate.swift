import Cocoa
import AVFoundation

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
    private let settings = SettingsWindowController()
    private let updates = UpdateChecker()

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
        permissions.model.onHotkeyChange = { [weak self] in self?.setHotkey(configKey: $0, to: $1) }

        permissions.models.onSpeechReady = { [weak self] in self?.startSpeech() }

        loadConfig()
        startHotkeys()
        // Ask about the optional screen-audio permission once; keep asking for what dictation needs.
        let askedScreen = UserDefaults.standard.bool(forKey: "askedScreenRecording")
        var needsSetup = !permissions.model.requiredGranted || (!permissions.model.screenRecording && !askedScreen)
        if case .missing = permissions.models.speech { needsSetup = true }
        if needsSetup {
            UserDefaults.standard.set(true, forKey: "askedScreenRecording")
            permissions.show()
        }
        updates.start()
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
            apply(try Config.load())
            configError = nil
        } catch {
            configError = "Config error: \(error.localizedDescription)"
            if speechStatus != "ready" { startSpeech() }
        }
    }

    /// Puts settings into effect. The speech engine restarts only when its own settings changed.
    private func apply(_ config: Config) {
        let restartSpeech = config.speechSettings != controller.config.speechSettings || speechStatus != "ready"
        controller.apply(config: config)
        controller.cleaner.warmUp()
        hotkeys.dictationKey = HotkeyMonitor.key(named: config.dictationKey)
        hotkeys.commandKey = HotkeyMonitor.key(named: config.commandKey)
        permissions.model.dictationKey = config.dictationKey
        permissions.model.commandKey = config.commandKey
        permissions.models.config = config
        if case .ollama = controller.cleaner.provider { permissions.models.usesOllama = true } else { permissions.models.usesOllama = false }
        permissions.models.refresh()
        if config.meetingDetection { detector.start() } else { detector.stop() }
        if restartSpeech { startSpeech() }
    }

    /// Applies a hotkey picked in the setup window and saves it to the config file.
    private func setHotkey(configKey: String, to name: String) {
        var config = controller.config
        if configKey == "dictationKey" { config.dictationKey = name } else { config.commandKey = name }
        Config.patchFile([configKey: name])
        apply(config)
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

        func image(_ symbol: String) -> NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        func info(_ title: String, symbol: String? = nil) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.image = symbol.flatMap(image)
            menu.addItem(item)
        }
        @discardableResult
        func action(_ title: String, _ selector: Selector, symbol: String, key: String = "", in target: NSMenu? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.target = self
            item.image = image(symbol)
            (target ?? menu).addItem(item)
            return item
        }
        let warning = "exclamationmark.triangle.fill"

        if let configError { info(configError, symbol: warning) }
        permissions.model.refresh()
        if !permissions.model.requiredGranted {
            action("Permissions Needed…", #selector(showPermissions), symbol: warning)
        }
        if let version = updates.available {
            action(updates.isUpdating ? "Updating to LocalFlow \(version)…" : "Update to LocalFlow \(version)…",
                   #selector(installUpdate), symbol: "arrow.down.circle.fill")
        }
        if speechStatus == "ready" {
            info("Hold \(HotkeyMonitor.displayName(config.dictationKey)) to dictate · double-tap for hands-free")
            if HotkeyMonitor.key(named: config.commandKey) != nil {
                info("Hold \(HotkeyMonitor.displayName(config.commandKey)) for command mode")
            }
        } else if speechStatus.hasPrefix("Starting") {
            info(speechStatus)
        } else {
            // Something is missing; the setup window says what and can usually fix it.
            action(String(speechStatus.prefix(90)), #selector(showPermissions), symbol: warning)
        }
        info("Speech: \(controller.speech.label)")
        info("Cleanup: \(controller.cleaner.provider.label)")
        if let error = controller.lastError { info("Last error: \(error.prefix(80))", symbol: warning) }
        let week = controller.history.stats(days: 7)
        if week.words > 0 {
            let wpm = week.seconds > 0 ? Int(Double(week.words) / (week.seconds / 60)) : 0
            info("This week: \(week.words) words · \(wpm) wpm")
        }

        menu.addItem(.separator())
        if let meeting, meeting.phase == .recording {
            action("Stop Meeting & Summarize", #selector(stopMeeting), symbol: "stop.circle")
            action("Show Meeting Window", #selector(showMeeting), symbol: "macwindow")
        } else if meeting?.isActive == true {
            action("Show Meeting Window (summarizing…)", #selector(showMeeting), symbol: "macwindow")
        } else {
            action("Start Meeting Notes", #selector(startMeeting), symbol: "record.circle", key: "m")
            if meeting != nil {
                action("Show Last Meeting", #selector(showMeeting), symbol: "macwindow")
            }
        }
        action("Open Meetings Folder", #selector(openMeetingsFolder), symbol: "folder")

        menu.addItem(.separator())
        action("Paste Last Transcript", #selector(pasteLast), symbol: "doc.on.clipboard")
        let recentItem = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
        recentItem.image = image("clock")
        let recent = NSMenu()
        for entry in controller.history.recent(limit: 15) {
            let title = entry.text.replacingOccurrences(of: "\n", with: " ")
            let item = NSMenuItem(title: String(title.prefix(70)) + (title.count > 70 ? "…" : ""),
                                  action: #selector(copyEntry(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.text
            item.toolTip = "Click to copy.\n\(entry.appName) · \(entry.mode)\n\nHeard: \(entry.raw)"
            recent.addItem(item)
        }
        if recent.items.isEmpty { recent.addItem(withTitle: "Nothing yet", action: nil, keyEquivalent: "") }
        recentItem.submenu = recent
        menu.addItem(recentItem)

        menu.addItem(.separator())
        action("Settings…", #selector(showSettings), symbol: "gearshape", key: ",")
        action("Setup…", #selector(showPermissions), symbol: "checklist")
        action("Check for Updates…", #selector(checkForUpdates), symbol: "arrow.triangle.2.circlepath")
        let advancedItem = NSMenuItem(title: "Advanced", action: nil, keyEquivalent: "")
        advancedItem.image = image("wrench.and.screwdriver")
        let advanced = NSMenu()
        action("Edit Config File…", #selector(editConfig), symbol: "doc.text", in: advanced)
        action("Reload Config File", #selector(reloadConfig), symbol: "arrow.clockwise", key: "r", in: advanced)
        action("Open Data Folder", #selector(openDataFolder), symbol: "folder", in: advanced)
        advancedItem.submenu = advanced
        menu.addItem(advancedItem)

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

    @objc private func showSettings() {
        settings.show(config: controller.config, onSave: { [weak self] config in
            guard let self else { return }
            Config.patchFile(config.changes(from: self.controller.config))
            self.apply(config)
        }, onEditFile: { [weak self] in self?.editConfig() })
    }

    @objc private func checkForUpdates() {
        Task { @MainActor in
            let reached = await updates.check()
            let alert = NSAlert()
            if let version = updates.available {
                alert.messageText = "LocalFlow \(version) is available"
                alert.informativeText = "You have \(updates.current). " + (updates.brew != nil
                    ? "LocalFlow will update through Homebrew and reopen."
                    : "This copy wasn't installed with Homebrew, so the download page will open.")
                alert.addButton(withTitle: "Update")
                alert.addButton(withTitle: "Later")
            } else if reached {
                alert.messageText = "LocalFlow is up to date"
                alert.informativeText = "You have version \(updates.current)."
            } else {
                alert.messageText = "Couldn't check for updates"
                alert.informativeText = "The update server couldn't be reached. You have version \(updates.current)."
            }
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn, updates.available != nil { installUpdate() }
        }
    }

    @objc private func installUpdate() {
        guard meeting?.isActive != true else {
            controller.hud.show(.message("Finish the meeting before updating"), autoHideAfter: 2.5)
            return
        }
        updates.install()
    }

    @objc private func editConfig() {
        _ = try? Config.load()  // writes the default file if missing
        NSWorkspace.shared.open([Config.fileURL], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func reloadConfig() {
        loadConfig()
    }

    @objc private func openDataFolder() {
        NSWorkspace.shared.open(Config.supportDir)
    }

    @objc private func showPermissions() {
        permissions.show()
    }
}
