import Cocoa
import SwiftUI

struct MeetingView: View {
    @ObservedObject var session: MeetingSession
    var onStop: () -> Void
    @State private var tab = 0
    @State private var renaming: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if case .failed(let message) = session.phase {
                Text(message).foregroundStyle(.red).textSelection(.enabled)
                if session.needsPermission {
                    HStack {
                        Button("Open Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                        Button("Relaunch LocalFlow", action: relaunchApp)
                    }
                }
            }
            if let notice = session.notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
            if session.summary != nil {
                Picker("", selection: $tab) {
                    Text("Summary").tag(0)
                    Text("Transcript").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if session.summary != nil && tab == 0 {
                summaryView
            } else {
                transcriptView
            }
            if let catchUp = session.catchUpText, session.phase == .recording {
                GroupBox("What you missed") {
                    Text(catchUp).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            footer
        }
        .padding(16)
        .frame(minWidth: 460, minHeight: 420)
    }

    private var header: some View {
        HStack {
            TextField("Meeting title", text: $session.title)
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
            Spacer()
            switch session.phase {
            case .starting:
                ProgressView().controlSize(.small)
            case .recording:
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: 8, height: 8)
                        Text(MeetingSession.timestamp(Date().timeIntervalSince(session.startedAt))).monospacedDigit()
                    }
                }
            case .finishing:
                Label("Finishing the transcript…", systemImage: "waveform").font(.caption)
            case .summarizing:
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Summarizing…").font(.caption) }
            case .done:
                Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            case .failed:
                EmptyView()
            }
        }
    }

    private var transcriptView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if session.segments.isEmpty, session.phase == .recording {
                        Text("Listening… the transcript appears a few seconds after each pause.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.segments) { segment in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(MeetingSession.timestamp(segment.start))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            speakerLabel(segment)
                            Text(segment.text).textSelection(.enabled)
                        }
                        .id(segment.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: session.segments.count) {
                if let last = session.segments.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    /// The other side's labels open a field to name that speaker.
    @ViewBuilder
    private func speakerLabel(_ segment: TranscriptSegment) -> some View {
        let text = Text(session.name(for: segment))
            .font(.caption.weight(.bold))
            .foregroundStyle(color(for: segment))
            .frame(minWidth: 40, alignment: .leading)
        // Speakers are told apart when the meeting stops, so names wait until then.
        if segment.speaker == .me || session.phase == .recording || session.phase == .starting || session.phase == .finishing {
            text
        } else {
            Button { renaming = segment.id } label: { text }
                .buttonStyle(.plain)
                .help("Name \(segment.label)")
                .popover(isPresented: Binding(get: { renaming == segment.id }, set: { if !$0 { renaming = nil } })) {
                    NameField(label: segment.label, name: session.names[segment.label] ?? "") { name in
                        session.rename(segment.label, to: name)
                        renaming = nil
                    }
                }
        }
    }

    private func color(for segment: TranscriptSegment) -> Color {
        guard segment.speaker == .them else { return .accentColor }
        guard let n = segment.person.flatMap(Int.init) else { return .secondary }
        let palette: [Color] = [.purple, .orange, .teal, .pink, .green, .brown]
        return palette[(n - 1) % palette.count]
    }

    private var summaryView: some View {
        ScrollView {
            Text(markdown(session.namedSummary ?? ""))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private var footer: some View {
        HStack {
            if session.phase == .recording {
                Button {
                    Task { await session.catchUp() }
                } label: {
                    if session.isCatchingUp { ProgressView().controlSize(.small) } else { Text("What did I miss?") }
                }
                Spacer()
                if session.pendingChunks > 1 {
                    Text("\(session.pendingChunks) chunks queued").font(.caption).foregroundStyle(.secondary)
                }
                Button("Stop & Summarize", action: onStop)
                    .keyboardShortcut(.defaultAction)
                    .tint(.red)
            } else if session.phase == .done {
                Button("Open Notes") { NSWorkspace.shared.open(session.fileURL) }
                Button("Copy Summary") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.markdown, forType: .string)
                }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.fileURL]) }
            } else {
                Spacer()
            }
        }
    }
}

/// Saves on Return, and when the popover closes by clicking away.
private struct NameField: View {
    let label: String
    @State var name: String
    let onSave: (String) -> Void

    var body: some View {
        TextField(label, text: $name)
            .onSubmit { onSave(name) }
            .onDisappear { onSave(name) }
            .frame(width: 180)
            .padding(10)
    }
}

final class MeetingWindowController {
    let window: NSWindow

    init(session: MeetingSession, onStop: @escaping () -> Void) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Meeting Notes"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MeetingView(session: session, onStop: onStop))
        window.center()
        window.setFrameAutosaveName("LocalFlowMeeting")
    }

    /// `activate: false` shows the window without taking focus from the call.
    func show(activate: Bool = true) {
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }
}
