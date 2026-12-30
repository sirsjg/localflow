import Cocoa
import SwiftUI
import ServiceManagement

/// The settings most people change. Everything else (dictionary, snippets, styles) is in the config file.
struct SettingsView: View {
    /// The settings in use, to compare the edits against.
    let saved: Config
    @State var draft: Config
    var onSave: (Config) -> Void
    var onEditFile: () -> Void

    /// Keys typed into the fields; empty means "leave the saved key alone".
    @State private var newKeys: [Keychain.Key: String] = [:]
    @State private var savedKeys = Set(Keychain.Key.allCases.filter { Keychain.get($0) != nil })
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var current: Config?

    private var baseline: Config { current ?? saved }
    private var hasChanges: Bool {
        !draft.changes(from: baseline).isEmpty || newKeys.values.contains { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Hotkeys") {
                    Picker("Dictation key", selection: $draft.dictationKey) {
                        ForEach(HotkeyMonitor.keyNames.filter { $0 != draft.commandKey }, id: \.self) {
                            Text(HotkeyMonitor.displayName($0)).tag($0)
                        }
                    }
                    Picker("Command key", selection: $draft.commandKey) {
                        ForEach(HotkeyMonitor.keyNames.filter { $0 != draft.dictationKey }, id: \.self) {
                            Text(HotkeyMonitor.displayName($0)).tag($0)
                        }
                        Text("Off").tag("none")
                    }
                    Toggle("Double-tap the dictation key for hands-free", isOn: $draft.handsFreeDoubleTap)
                }

                Section("Speech recognition") {
                    Picker("Service", selection: $draft.speechProvider) {
                        Text("On this Mac (whisper.cpp)").tag("local")
                        Text("OpenAI-compatible service").tag("openai")
                    }
                    if draft.speechProvider == "openai" {
                        TextField("Base URL", text: $draft.speechBaseURL)
                        TextField("Model", text: $draft.speechModel, prompt: Text("Required"))
                        keyField(.speech, "API key", note: draft.speechBaseURL == draft.openaiBaseURL
                                 ? "Optional: the cleanup key is used when this is empty." : nil)
                    }
                    TextField("Language", text: $draft.language, prompt: Text("en, de, … or auto"))
                }

                Section("Cleanup and summaries") {
                    Picker("Service", selection: $draft.cleanupProvider) {
                        Text("Automatic").tag("auto")
                        Text("Claude").tag("anthropic")
                        Text("OpenAI-compatible service").tag("openai")
                        Text("Ollama, on this Mac").tag("ollama")
                        Text("Off (raw transcript)").tag("none")
                    }
                    if draft.cleanupProvider == "auto" {
                        Text("Uses Claude when it has a key, then the OpenAI-compatible service when it has a key and a model, otherwise Ollama.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if ["auto", "anthropic"].contains(draft.cleanupProvider) {
                        keyField(.anthropic, "Anthropic API key")
                        TextField("Claude model", text: $draft.anthropicModel)
                    }
                    if ["auto", "openai"].contains(draft.cleanupProvider) {
                        TextField("OpenAI-compatible base URL", text: $draft.openaiBaseURL)
                        TextField("OpenAI-compatible model", text: $draft.openaiModel,
                                  prompt: Text(draft.cleanupProvider == "openai" ? "Required" : "Optional"))
                        keyField(.openai, "OpenAI-compatible API key")
                    }
                    if ["auto", "ollama"].contains(draft.cleanupProvider) {
                        TextField("Ollama model", text: $draft.ollamaModel)
                    }
                }

                Section("Meetings") {
                    Toggle("Offer to take notes when a call starts", isOn: $draft.meetingDetection)
                    Toggle("Cancel echo from speakers", isOn: $draft.meetingEchoCancellation)
                    TextField("Notes folder", text: $draft.meetingsFolder)
                }

                Section("General") {
                    Toggle("Play sounds", isOn: $draft.playSounds)
                    Toggle("Put the clipboard back after pasting", isOn: $draft.restoreClipboard)
                    Toggle("Launch at login", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) {
                            // Takes effect at once; put the switch back if macOS refuses.
                            do {
                                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            } catch {
                                launchAtLogin = SMAppService.mainApp.status == .enabled
                            }
                        }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Edit Config File…", action: onEditFile)
                    .help("Dictionary, replacements, snippets and per-app styles")
                Spacer()
                Button("Revert") {
                    draft = baseline
                    newKeys = [:]
                }
                .disabled(!hasChanges)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasChanges)
            }
            .padding(12)
        }
        .frame(width: 520, height: 640)
    }

    /// A key is shown as saved or not, never read back into the field.
    private func keyField(_ key: Keychain.Key, _ title: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SecureField(title, text: Binding(get: { newKeys[key] ?? "" }, set: { newKeys[key] = $0 }),
                            prompt: Text(savedKeys.contains(key) ? "Saved in your keychain" : "Not set"))
                if savedKeys.contains(key) {
                    Button("Remove") {
                        Keychain.set(key, nil)
                        savedKeys.remove(key)
                        newKeys[key] = nil
                        onSave(baseline)
                    }
                }
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func save() {
        for (key, value) in newKeys {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            Keychain.set(key, value)
            savedKeys.insert(key)
        }
        newKeys = [:]
        current = draft
        onSave(draft)
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    /// Opens the window on the settings in use. `onSave` gets the edited settings.
    func show(config: Config, onSave: @escaping (Config) -> Void, onEditFile: @escaping () -> Void) {
        if window == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "LocalFlow Settings"
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        // A fresh view each time, so it starts from the settings as they are now.
        let view = SettingsView(saved: config, draft: config, onSave: onSave, onEditFile: onEditFile)
        window?.contentView = NSHostingView(rootView: view)
        window?.setContentSize(NSSize(width: 520, height: 640))
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
