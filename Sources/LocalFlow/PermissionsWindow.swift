import Cocoa
import SwiftUI
import AVFoundation

/// Restarts the app; macOS applies Screen & System Audio Recording only to a fresh process.
func relaunchApp() {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["-c", "sleep 1; open \"$0\"", Bundle.main.bundlePath]
    try? task.run()
    NSApp.terminate(nil)
}

@MainActor
final class PermissionsModel: ObservableObject {
    @Published private(set) var microphone = false
    @Published private(set) var accessibility = false
    @Published private(set) var screenRecording = false
    @Published private(set) var screenRequested = false
    /// The hotkeys shown in the setup window, as config names ("rightOption", ...).
    @Published var dictationKey = ""
    @Published var commandKey = ""
    /// Called with the config key ("dictationKey" or "commandKey") and the name the user picked.
    var onHotkeyChange: ((String, String) -> Void)?
    private var timer: Timer?

    var requiredGranted: Bool { microphone && accessibility }
    var allGranted: Bool { requiredGranted && screenRecording }

    init() { refresh() }

    func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        accessibility = AXIsProcessTrusted()
        screenRecording = CGPreflightScreenCaptureAccess()
    }

    func grantMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in self.refresh() }
            }
        } else {
            openSettings("Privacy_Microphone")
        }
    }

    func grantAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openSettings("Privacy_Accessibility") }
    }

    func grantScreenRecording() {
        // The request adds LocalFlow to the list in System Settings (and prompts the first time).
        CGRequestScreenCaptureAccess()
        screenRequested = true
        openSettings("Privacy_ScreenCapture")
    }

    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

struct PermissionsView: View {
    @ObservedObject var model: PermissionsModel
    @ObservedObject var models: ModelSetup
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Set up LocalFlow").font(.title2.weight(.semibold))
                    Text("Grant a few permissions and pick your hotkeys. Audio stays on your Mac unless you choose an external service.")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 0) {
                row(icon: "mic.fill", title: "Microphone", detail: "Hear you when you dictate and in meetings",
                    granted: model.microphone, action: model.grantMicrophone)
                Divider()
                row(icon: "keyboard", title: "Accessibility", detail: "Hotkeys, and typing text into other apps",
                    granted: model.accessibility, action: model.grantAccessibility)
                Divider()
                row(icon: "rectangle.dashed.badge.record", title: "Screen & System Audio Recording",
                    detail: "Hear the other side of calls for meeting notes. Only audio is recorded.",
                    granted: model.screenRecording, optional: true, action: model.grantScreenRecording)
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))

            VStack(spacing: 0) {
                hotkeyRow(icon: "mic.circle", title: "Dictation key",
                          detail: "Hold to dictate. Double-tap for hands-free.",
                          configKey: "dictationKey", selection: model.dictationKey, taken: model.commandKey)
                Divider()
                hotkeyRow(icon: "wand.and.stars", title: "Command key",
                          detail: "Hold and say what to change.",
                          configKey: "commandKey", selection: model.commandKey, taken: model.dictationKey, canTurnOff: true)
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))

            if models.speech != .notNeeded || models.cleanup != .notNeeded {
                VStack(spacing: 0) {
                    if models.speech != .notNeeded {
                        modelRow(icon: "waveform", title: "Speech model", detail: "Turns your voice into text on your Mac",
                                 state: models.speech, action: models.downloadSpeech)
                    }
                    if models.speech != .notNeeded && models.cleanup != .notNeeded { Divider() }
                    if models.cleanup != .notNeeded {
                        modelRow(icon: "text.badge.checkmark", title: "Cleanup model",
                                 detail: "Polishes dictation and summarizes meetings on your Mac",
                                 state: models.cleanup, action: models.downloadCleanup)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            }

            if let error = models.error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            if model.dictationKey == "fn" || model.commandKey == "fn" {
                Label("For fn, set System Settings → Keyboard → “Press 🌐 key to” → Do Nothing.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if !model.screenRecording && model.screenRequested {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "info.circle")
                    Text("After turning on Screen & System Audio Recording, relaunch LocalFlow for it to take effect.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Relaunch", action: relaunchApp)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            HStack {
                if !model.requiredGranted {
                    Text("Dictation works once Microphone and Accessibility are on.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.requiredGranted ? "Done" : "Later", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    private func modelRow(icon: String, title: String, detail: String, state: ModelState,
                          action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .frame(width: 28)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                if case .blocked(let problem) = state {
                    Text(problem).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            switch state {
            case .ready:
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout.weight(.medium))
            case .missing(let size):
                Text(size).font(.caption).foregroundStyle(.secondary)
                Button("Download", action: action)
            case .downloading(let fraction):
                if let fraction {
                    ProgressView(value: fraction).frame(width: 90)
                    Text("\(Int(fraction * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Downloading…").font(.caption).foregroundStyle(.secondary)
                }
            case .blocked, .notNeeded:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    /// A key can't be both hotkeys, so each menu leaves out the key the other one uses.
    private func hotkeyRow(icon: String, title: String, detail: String, configKey: String,
                           selection: String, taken: String, canTurnOff: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .frame(width: 28)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Picker(title, selection: Binding(get: { selection }, set: { model.onHotkeyChange?(configKey, $0) })) {
                ForEach(HotkeyMonitor.keyNames.filter { $0 != taken }, id: \.self) { name in
                    Text(HotkeyMonitor.displayName(name)).tag(name)
                }
                if canTurnOff { Text("Off").tag("none") }
            }
            .labelsHidden()
            .frame(width: 110)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func row(icon: String, title: String, detail: String, granted: Bool, optional: Bool = false,
                     action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .frame(width: 28)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.body.weight(.medium))
                    if optional { Text("Optional").font(.caption).foregroundStyle(.secondary) }
                }
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("On", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout.weight(.medium))
            } else {
                Button("Turn On…", action: action)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

@MainActor
final class PermissionsWindowController {
    let model = PermissionsModel()
    let models = ModelSetup()
    private var window: NSWindow?
    private var modelTimer: Timer?

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "LocalFlow Setup"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: PermissionsView(model: model, models: models) { [weak self] in self?.close() })
            window.setContentSize(window.contentView!.fittingSize)
            window.center()
            self.window = window
        }
        model.refresh()
        model.startPolling()
        models.refresh()
        modelTimer?.invalidate()
        modelTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.models.refresh() }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        model.stopPolling()
        modelTimer?.invalidate()
        modelTimer = nil
        window?.close()
    }
}
