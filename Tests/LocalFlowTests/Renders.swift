import XCTest
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
@testable import LocalFlow

/// Draws the README's screenshots and demo animation from the app's own views:
///   LOCALFLOW_RENDER_DIR=docs/images swift test --filter Renders
/// Skipped in a normal test run.
@MainActor
final class Renders: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["LOCALFLOW_RENDER_DIR"] else {
            throw XCTSkip("Set LOCALFLOW_RENDER_DIR to draw the README images")
        }
        directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        NSApp.applicationIconImage = NSImage(contentsOfFile: "Resources/AppIcon.png")
    }

    private func image<V: View>(_ view: V, size: CGSize? = nil) -> CGImage {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.setContentSize(size ?? host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage!
    }

    private func write(_ image: CGImage, _ name: String) throws {
        let url = directory.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    func testSetupWindow() async throws {
        let model = PermissionsModel()
        model.dictationKey = "rightOption"
        model.commandKey = "rightCommand"
        // Shows the model rows as they are on this Mac.
        let models = ModelSetup()
        models.usesOllama = true
        models.refresh()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try write(image(PermissionsView(model: model, models: models) {}), "setup.png")
    }

    func testSettingsWindow() throws {
        let view = SettingsView(saved: Config(), draft: Config(), onSave: { _ in }, onEditFile: {})
        try write(image(view, size: CGSize(width: 520, height: 640)), "settings.png")
    }

    func testDictationDemo() throws {
        let spoken = "um, so let's meet at three, no wait, four pm tomorrow. new line. does that work for you".split(separator: " ")
        let typed = "Let's meet at 4 PM tomorrow.\n\nDoes that work for you?"
        var frames: [(CGImage, Double)] = []
        let hud = HUDModel()
        func frame(_ caption: String, text: String = "", held: Bool = false, seconds: Double) {
            let scene = DemoScene(hud: hud, caption: caption, text: text, keyHeld: held)
            frames.append((image(scene, size: CGSize(width: 640, height: 360)), seconds))
        }

        frame("Hold Right ⌥ and talk", seconds: 1.2)
        hud.state = .listening(command: false, handsFree: false)
        for (i, _) in spoken.enumerated() {
            // A repeatable, voice-like wobble for the level meter.
            hud.levels = (0..<18).map { bar in
                let phase = Double(i * 7 + bar * 3)
                return Float(0.012 + 0.035 * abs(sin(phase * 0.9)) * abs(cos(phase * 0.37)))
            }
            frame("“" + spoken[...i].joined(separator: " ") + "”", held: true, seconds: 0.22)
        }
        let said = "“" + spoken.joined(separator: " ") + "”"
        hud.state = .working("Transcribing…")
        frame(said, seconds: 0.7)
        hud.state = .working("Polishing…")
        frame(said, seconds: 0.9)
        hud.state = .hidden
        frame("Fillers gone, the correction applied, formatted for the app", text: typed, seconds: 3.5)

        let url = directory.appendingPathComponent("dictation.gif")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil)!
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (image, seconds) in frames {
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: seconds]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}

/// A stand-in for "some app with a text field", with the real HUD underneath.
private struct DemoScene: View {
    @ObservedObject var hud: HUDModel
    let caption: String
    let text: String
    let keyHeld: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 11, height: 11) }
                    Spacer()
                    Text("Message to Sam").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    Color.clear.frame(width: 47, height: 1)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                Divider()
                HStack(alignment: .top, spacing: 1) {
                    Text(text).font(.system(size: 17)).foregroundStyle(.black)
                    Rectangle().fill(Color.accentColor).frame(width: 2, height: 21)
                    Spacer(minLength: 0)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(width: 520, height: 170)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            .padding(.top, 28)

            Text(caption)
                .font(.system(size: 14))
                .foregroundStyle(Color(white: 0.3))
                .multilineTextAlignment(.center)
                .frame(width: 540, height: 52)
                .padding(.top, 8)

            Spacer(minLength: 0)
            HStack(spacing: 14) {
                Text("right ⌥")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(keyHeld ? Color.white : Color(white: 0.35))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 7).fill(keyHeld ? Color.accentColor : Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.black.opacity(0.12)))
                    .shadow(color: .black.opacity(keyHeld ? 0 : 0.12), radius: 1, y: 1)
                HUDView(model: hud)
                    .frame(width: 300, height: 44)
                    .opacity(hud.state == .hidden ? 0 : 1)
                Color.clear.frame(width: 62, height: 1)
            }
            .padding(.bottom, 20)
        }
        .frame(width: 640, height: 360)
        .background(LinearGradient(colors: [Color(red: 0.90, green: 0.93, blue: 0.98), Color(red: 0.82, green: 0.86, blue: 0.95)],
                                   startPoint: .top, endPoint: .bottom))
    }
}
