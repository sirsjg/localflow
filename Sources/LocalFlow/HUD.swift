import Cocoa
import SwiftUI

enum HUDState: Equatable {
    case hidden
    case listening(command: Bool, handsFree: Bool)
    case working(String)
    case message(String)
}

final class HUDModel: ObservableObject {
    @Published var state: HUDState = .hidden
    @Published var levels: [Float] = Array(repeating: 0, count: 18)
    var stopHint = ""
}

struct HUDView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        HStack(spacing: 10) {
            switch model.state {
            case .hidden:
                EmptyView()
            case .listening(let command, let handsFree):
                Circle().fill(command ? Color.purple : Color.red).frame(width: 8, height: 8)
                Waveform(levels: model.levels)
                if command { Text("Command").font(.system(size: 12, weight: .semibold)) }
                if handsFree { Text(model.stopHint).font(.system(size: 11)).opacity(0.7) }
            case .working(let text):
                ProgressView().controlSize(.small).tint(.white)
                Text(text).font(.system(size: 12, weight: .medium))
            case .message(let text):
                Text(text).font(.system(size: 12, weight: .medium)).lineLimit(2)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15)))
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Waveform: View {
    let levels: [Float]
    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.white)
                    .frame(width: 3, height: 4 + CGFloat(min(1, levels[i] * 12)) * 20)
            }
        }
        .frame(height: 24)
        .animation(.linear(duration: 0.08), value: levels)
    }
}

/// Floating, click-through pill near the bottom of the screen with the mouse.
final class HUDController {
    let model = HUDModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 56),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: HUDView(model: model))
    }

    func show(_ state: HUDState, autoHideAfter seconds: Double? = nil) {
        hideWork?.cancel()
        model.state = state
        if state == .hidden {
            panel.orderOut(nil)
            return
        }
        position()
        panel.orderFrontRegardless()
        if let seconds {
            let work = DispatchWorkItem { [weak self] in self?.show(.hidden) }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    func push(level: Float) {
        model.levels.removeFirst()
        model.levels.append(level)
    }

    func resetLevels() {
        model.levels = Array(repeating: 0, count: model.levels.count)
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 48))
    }
}
