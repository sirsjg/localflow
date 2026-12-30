import Cocoa
import CoreAudio

struct DetectedMeeting {
    /// The known app's bundle ID (helpers such as com.google.Chrome.helper map to their app).
    let bundleID: String
    let name: String

    var icon: NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil) ?? NSImage()
    }
}

/// Notices calls starting and ending by watching which apps are using the microphone.
@MainActor
final class MeetingDetector {
    var onStart: ((DetectedMeeting) -> Void)?
    var onEnd: ((DetectedMeeting) -> Void)?
    /// Bundle ID -> display name. Browsers are refined from their window titles (e.g. Google Meet).
    var apps: [String: String] = MeetingDetector.defaultApps

    static let defaultApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "com.tinyspeck.slackmacgap": "Slack huddle",
        "com.cisco.webexmeetingsapp": "Webex",
        "Cisco-Systems.Spark": "Webex",
        "com.apple.FaceTime": "FaceTime",
        "com.hnc.Discord": "Discord",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "com.google.Chrome": "browser",
        "com.apple.Safari": "browser",
        "company.thebrowser.Browser": "browser",
        "com.microsoft.edgemac": "browser",
        "com.brave.Browser": "browser",
        "org.mozilla.firefox": "browser",
    ]

    /// Mic use shorter than this (a quick device check) isn't a call.
    private let startDelay: TimeInterval = 4
    /// Muting or a brief device switch can release the mic; wait before calling it ended.
    private let endGrace: TimeInterval = 20

    private var timer: Timer?
    private var firstSeen: [String: Date] = [:]
    private var lastSeen: [String: Date] = [:]
    private var announced: [String: DetectedMeeting] = [:]

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        firstSeen = [:]
        lastSeen = [:]
        announced = [:]
    }

    private func tick() {
        let now = Date()
        let active = Set(Self.microphoneUsers().compactMap(knownApp(for:)))
        for app in active {
            lastSeen[app] = now
            let since = firstSeen[app] ?? now
            firstSeen[app] = since
            if announced[app] == nil, now.timeIntervalSince(since) >= startDelay {
                let meeting = DetectedMeeting(bundleID: app, name: displayName(for: app))
                announced[app] = meeting
                onStart?(meeting)
            }
        }
        for (app, seen) in lastSeen where !active.contains(app) && now.timeIntervalSince(seen) > endGrace {
            lastSeen[app] = nil
            firstSeen[app] = nil
            if let meeting = announced.removeValue(forKey: app) { onEnd?(meeting) }
        }
    }

    private func knownApp(for bundleID: String) -> String? {
        if apps[bundleID] != nil { return bundleID }
        return apps.keys.first { bundleID.hasPrefix($0 + ".") }
    }

    private func displayName(for bundleID: String) -> String {
        let name = apps[bundleID] ?? bundleID
        guard name == "browser" else { return name }
        // Window titles are visible once Screen & System Audio Recording is granted.
        let titles = Self.windowTitles(bundleID: bundleID).joined(separator: "\n")
        if titles.contains("Meet -") || titles.contains("Google Meet") { return "Google Meet" }
        if titles.contains("Teams") { return "Microsoft Teams" }
        if titles.contains("Zoom") { return "Zoom" }
        if titles.contains("Webex") { return "Webex" }
        if titles.localizedCaseInsensitiveContains("huddle") { return "Slack huddle" }
        return "Browser call"
    }

    private static func windowTitles(bundleID: String) -> [String] {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return windows.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid) else { return nil }
            return window[kCGWindowName as String] as? String
        }
    }

    /// Bundle IDs of processes currently capturing audio input, excluding LocalFlow itself.
    nonisolated static func microphoneUsers() -> [String] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return [] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        return processes.compactMap { process in
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                            mScope: kAudioObjectPropertyScopeGlobal,
                                                            mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(process, &runningAddress, 0, nil, &runningSize, &running) == noErr,
                  running != 0 else { return nil }

            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                        mScope: kAudioObjectPropertyScopeGlobal,
                                                        mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid)
            if pid == ownPID { return nil }

            var bundleID: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundleAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                           mScope: kAudioObjectPropertyScopeGlobal,
                                                           mElement: kAudioObjectPropertyElementMain)
            if AudioObjectGetPropertyData(process, &bundleAddress, 0, nil, &bundleSize, &bundleID) == noErr,
               let id = bundleID?.takeRetainedValue() as String?, !id.isEmpty {
                return id
            }
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        }
    }
}
