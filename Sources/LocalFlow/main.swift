import Cocoa

// `LocalFlow --test <file.wav> [bundle-id] [command]` runs the transcription and cleanup
// pipeline on a 16 kHz WAV file without the UI, for debugging prompts and models.
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--test" {
    let args = CommandLine.arguments
    Task {
        do {
            let config = try Config.load()
            let server = Transcriber()
            try await server.start(config: config)
            let cleaner = Cleaner()
            cleaner.config = config
            let bundleID = args.count > 3 ? args[3] : nil
            let style = config.style(forBundleID: bundleID)
            let context = AppContext(appName: bundleID ?? "TextEdit", bundleID: bundleID,
                                     styleName: style.name, styleInstructions: style.instructions)
            var t = Date()
            let raw = try await server.transcribe(wav: Data(contentsOf: URL(fileURLWithPath: args[2])), prompt: nil)
            print("RAW (\(String(format: "%.2f", Date().timeIntervalSince(t)))s): \(raw)")
            t = Date()
            let output = args.count > 4
                ? try await cleaner.runCommand(raw, selection: args[4], context: context)
                : Cleaner.postProcess(try await cleaner.cleanDictation(raw, context: context), config: config)
            print("OUT [\(cleaner.provider.label), style \(style.name)] (\(String(format: "%.2f", Date().timeIntervalSince(t)))s):\n\(output)")
            server.stop()
            exit(0)
        } catch {
            print("ERROR: \(error.localizedDescription)")
            exit(1)
        }
    }
    RunLoop.main.run()
}

// `LocalFlow --test-meeting <me.wav> <them.wav>` runs two 16 kHz tracks through the meeting
// pipeline (chunking, transcription, summary) and prints where the notes were saved.
if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--test-meeting" {
    let args = CommandLine.arguments
    Task { @MainActor in
        do {
            let config = try Config.load()
            let server = Transcriber()
            try await server.start(config: config)
            let cleaner = Cleaner()
            cleaner.config = config
            let session = MeetingSession(speech: server, cleaner: cleaner, config: config)
            session.startWithoutCapture()
            for (speaker, path) in [(Speaker.me, args[2]), (Speaker.them, args[3])] {
                let data = try Data(contentsOf: URL(fileURLWithPath: path)).dropFirst(44)
                let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Float($0) / 32768 }
                let chunker = SpeechChunker(sampleRate: 16000)
                var chunks: [([Float], TimeInterval)] = []
                chunker.onChunk = { chunks.append(($0, $1)) }
                stride(from: 0, to: samples.count, by: 1600).forEach {
                    chunker.append(Array(samples[$0..<min($0 + 1600, samples.count)]))
                }
                chunker.flush()
                print("\(speaker.rawValue): \(chunks.count) chunks at \(chunks.map { MeetingSession.timestamp($0.1) })")
                chunks.forEach { session.feed(speaker: speaker, samples: $0.0, start: $0.1) }
            }
            let t = Date()
            await session.stop()
            print("Done in \(String(format: "%.1f", Date().timeIntervalSince(t)))s [\(cleaner.provider.label)]: \(session.fileURL.path)")
            print("Speakers: \(Array(NSOrderedSet(array: session.segments.map(\.label))))")
            if let notice = session.notice { print("NOTICE: \(notice)") }
            server.stop()
            exit(0)
        } catch {
            print("ERROR: \(error.localizedDescription)")
            exit(1)
        }
    }
    RunLoop.main.run()
}

// `LocalFlow --mic-users` lists apps capturing audio input right now.
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--mic-users" {
    print(MeetingDetector.microphoneUsers())
    exit(0)
}

// `LocalFlow --test-prompt [bundle-id]` shows the "call started" card for a few seconds.
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-prompt" {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let bundleID = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "us.zoom.xos"
        let meeting = DetectedMeeting(bundleID: bundleID, name: MeetingDetector.defaultApps[bundleID] ?? "Zoom")
        let prompt = MeetingPrompt()
        prompt.show(icon: meeting.icon, title: "\(meeting.name) call started", subtitle: "Take notes with LocalFlow?",
                    primary: "Take Notes", secondary: "Not Now") { print("Take Notes clicked") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { exit(0) }
        app.run()
    }
}

// `LocalFlow --test-setup` shows the setup window without the rest of the app; picks are printed.
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-setup" {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let setup = PermissionsWindowController()
        setup.model.dictationKey = "rightOption"
        setup.model.commandKey = "rightCommand"
        setup.model.onHotkeyChange = { key, name in
            print("\(key) = \(name)")
            if key == "dictationKey" { setup.model.dictationKey = name } else { setup.model.commandKey = name }
        }
        setup.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(0) }
        app.run()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
