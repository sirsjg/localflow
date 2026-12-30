import Cocoa
import SwiftUI

struct MeetingPromptView: View {
    let icon: NSImage
    let title: String
    let subtitle: String
    let primary: String
    let secondary: String
    let onPrimary: () -> Void
    let onSecondary: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button(secondary, action: onSecondary)
                Button(primary, action: onPrimary)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.regular)
            .fixedSize()
        }
        .padding(14)
        .frame(width: 340)
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Clickable without taking focus away from the call.
private final class PromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A card that slides up from the bottom-right corner, like a call notification.
@MainActor
final class MeetingPrompt {
    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?
    private let margin: CGFloat = 20

    func show(icon: NSImage, title: String, subtitle: String, primary: String, secondary: String,
              autoDismissAfter seconds: TimeInterval = 25, onPrimary: @escaping () -> Void) {
        dismiss(animated: false)
        let view = MeetingPromptView(
            icon: icon, title: title, subtitle: subtitle, primary: primary, secondary: secondary,
            onPrimary: { [weak self] in
                self?.dismiss()
                onPrimary()
            },
            onSecondary: { [weak self] in self?.dismiss() })
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize

        let panel = PromptPanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting

        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let target = NSRect(x: visible.maxX - size.width - margin, y: visible.minY + margin,
                            width: size.width, height: size.height)
        panel.setFrame(target.offsetBy(dx: 0, dy: -(size.height + margin)), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
        self.panel = panel

        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func dismiss(animated: Bool = true) {
        dismissWork?.cancel()
        guard let panel else { return }
        self.panel = nil
        guard animated else {
            panel.orderOut(nil)
            return
        }
        let frame = panel.frame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().setFrame(frame.offsetBy(dx: 0, dy: -(frame.height + margin)), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }
}
