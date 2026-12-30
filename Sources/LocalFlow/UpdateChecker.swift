import Cocoa

/// Checks the Homebrew tap for a newer release and, when Homebrew manages this copy of the
/// app, upgrades it in place.
@MainActor
final class UpdateChecker {
    static let cask = "sirsjg/localflow/localflow"
    static let caskURL = URL(string: "https://raw.githubusercontent.com/sirsjg/homebrew-localflow/main/Casks/localflow.rb")!
    static let releasesURL = URL(string: "https://github.com/sirsjg/localflow/releases/latest")!

    static var logURL: URL { WhisperServer.logURL.deletingLastPathComponent().appendingPathComponent("update.log") }

    let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    private(set) var latest: String?
    private(set) var isUpdating = false
    var onChange: (() -> Void)?
    private var timer: Timer?

    /// The newer version, if there is one.
    var available: String? { latest.flatMap { Self.isNewer($0, than: current) ? $0 : nil } }

    /// Homebrew's path, when this copy of the app was installed by the cask.
    var brew: String? {
        ["/opt/homebrew", "/usr/local"].first {
            FileManager.default.fileExists(atPath: "\($0)/Caskroom/localflow")
                && FileManager.default.isExecutableFile(atPath: "\($0)/bin/brew")
        }.map { "\($0)/bin/brew" }
    }

    /// Checks now and then every six hours.
    func start() {
        Task { await check() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.check() }
        }
    }

    /// Returns false when the tap couldn't be reached.
    @discardableResult
    func check() async -> Bool {
        var request = URLRequest(url: Self.caskURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("LocalFlow-update-check", forHTTPHeaderField: "user-agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let version = Self.parseCaskVersion(String(decoding: data, as: UTF8.self))
        else { return false }
        latest = version
        onChange?()
        return true
    }

    /// Upgrades through Homebrew and reopens the app, or opens the release page for a copy
    /// that Homebrew doesn't manage.
    func install() {
        guard let brew else {
            NSWorkspace.shared.open(Self.releasesURL)
            return
        }
        guard !isUpdating else { return }
        // Homebrew only swaps the bundle, so the script then ends this app and opens the new one.
        let script = """
        { "$BREW" update && "$BREW" upgrade --cask \(Self.cask) || exit 1
          kill -TERM "$APP_PID" 2>/dev/null
          i=0; while kill -0 "$APP_PID" 2>/dev/null && [ "$i" -lt 50 ]; do i=$((i + 1)); sleep 0.2; done
          open -b "$BUNDLE_ID"; } >>"$LOG" 2>&1
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = [
            "BREW": brew, "LOG": Self.logURL.path, "HOME": NSHomeDirectory(),
            "APP_PID": String(ProcessInfo.processInfo.processIdentifier),
            "BUNDLE_ID": Bundle.main.bundleIdentifier ?? "dev.localflow.LocalFlow",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "PATH": "\((brew as NSString).deletingLastPathComponent):/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        process.terminationHandler = { [weak self] _ in
            // Only reached when the upgrade failed; a successful one ends this app.
            Task { @MainActor in
                self?.isUpdating = false
                self?.onChange?()
            }
        }
        do {
            try process.run()
            isUpdating = true
        } catch {
            NSWorkspace.shared.open(Self.releasesURL)
        }
        onChange?()
    }

    nonisolated static func parseCaskVersion(_ source: String) -> String? {
        for line in source.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: "\"", omittingEmptySubsequences: false)
            if parts.count >= 3, parts[0].trimmingCharacters(in: .whitespaces) == "version" { return String(parts[1]) }
        }
        return nil
    }

    /// Stable x.y.z versions only; anything else is never "newer".
    nonisolated static func isNewer(_ latest: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int]? {
            let numbers = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return numbers.count == 3 && !numbers.contains(nil) ? numbers.compactMap { $0 } : nil
        }
        guard let a = parts(latest), let b = parts(current) else { return false }
        return a.lexicographicallyPrecedes(b) ? false : a != b
    }
}
