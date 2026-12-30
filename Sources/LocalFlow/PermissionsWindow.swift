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
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Set up LocalFlow").font(.title2.weight(.semibold))
                    Text("LocalFlow needs a few permissions. Audio stays on your Mac unless you choose an external service.")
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
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "LocalFlow Permissions"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: PermissionsView(model: model) { [weak self] in self?.close() })
            window.setContentSize(window.contentView!.fittingSize)
            window.center()
            self.window = window
        }
        model.refresh()
        model.startPolling()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        model.stopPolling()
        window?.close()
    }
}
