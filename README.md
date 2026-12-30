<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="LocalFlow icon">
</p>

<h1 align="center">LocalFlow</h1>

<p align="center">
  Voice dictation and meeting notes for macOS, in the style of Wispr Flow.<br>
  By default everything runs on your Mac; you can point speech recognition or text cleanup at an
  external service instead.
</p>

<p align="center">
  <img src="docs/images/dictation.gif" width="640" alt="Dictating a message: the spoken words are cleaned up and typed into the app">
</p>

- **Dictation:** hold a key, talk, let go. Polished text appears wherever your cursor is.
- **Command mode:** select text and say what to change ("make this friendlier"), or ask for new text.
- **Meeting notes:** records both sides of a call and shows a live transcript. When you stop, it
  writes a summary with decisions and action items.

Speech-to-text uses [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (`large-v3-turbo` on
Metal, with Silero voice activity detection). Text cleanup and summaries use a local
[Ollama](https://ollama.com) model by default. Either step can use an external service instead:
Claude or any OpenAI-compatible API for cleanup, any OpenAI-compatible transcription API for speech.
See [Use an external service](#use-an-external-service).

## Install

```sh
brew install --cask sirsjg/localflow/localflow
```

This installs the signed, notarized app in Applications, along with whisper.cpp. It needs macOS 14
or later on Apple silicon. Open LocalFlow; it runs in the menu bar (waveform icon) and has no Dock
icon.

On first launch a setup window walks you through the rest:

<p align="center">
  <img src="docs/images/setup.png" width="540" alt="The setup window: permissions, speech and cleanup models, hotkeys">
</p>

- **Permissions**, described below.
- **Speech model**: one click downloads it (about 1.6 GB).
- **Cleanup model**: runs in [Ollama](https://ollama.com). Install Ollama, then one click downloads
  the model (a few GB). Skip this if you use Claude or another service for cleanup.
- **Hotkeys**: pick the keys you hold to dictate and to give commands.

### Update

LocalFlow checks for a new version every few hours and shows **Update to LocalFlow x.y.z…** at the
top of its menu. Choosing it runs `brew upgrade` and reopens the app. Menu → **Check for Updates…**
checks on demand. To update by hand:

```sh
brew update && brew upgrade --cask sirsjg/localflow/localflow
```

### Build from source

You need Xcode (or the Command Line Tools for building without tests) and
[Homebrew](https://brew.sh).

```sh
git clone https://github.com/sirsjg/localflow.git
cd localflow
./install.sh
```

`install.sh` runs three steps, which you can also run one at a time:

```sh
./setup.sh     # installs whisper.cpp, downloads the speech models, pulls the Ollama model
./scripts/create-signing-cert.sh   # once: a local signing certificate so permissions survive rebuilds
./build.sh     # builds LocalFlow.app and installs it to ~/Applications
```

Skip a download with `./install.sh --skip-speech` or `--skip-cleanup`. To update a source build,
`git pull` and run `./build.sh`; it doesn't update through Homebrew.

### Grant permissions

On first launch, LocalFlow opens a setup window that shows each permission's status, with a
**Turn On…** button for each. The same window lets you pick the dictation and command hotkeys.
Reopen it anytime from Menu → **Setup…**.

| Permission | Needed for |
|---|---|
| **Accessibility** | The dictation hotkey, and typing text into other apps |
| **Microphone** | Dictation and your side of meetings |
| **Screen & System Audio Recording** | The other side of meetings (asked the first time you start one) |

The hotkey starts working within a few seconds of granting Accessibility. Screen & System Audio
Recording only takes effect after LocalFlow relaunches; the setup window has a **Relaunch** button.

If LocalFlow isn't listed in a section, add it with the **+** button.

### Use an external service

Choose services, models and API keys in Menu → **Settings…**. Keys are stored in your login
keychain, never in the config file. The menu shows which speech and cleanup services are in use.
The same settings can be written in the config file, as shown below.

**Claude for cleanup.** Add an Anthropic key. With `cleanupProvider` at its default `auto`,
LocalFlow then uses `claude-opus-5-5` (change it with `anthropicModel`). This gives better cleanup
and summaries than the local model, at a small cost per use.

**An OpenAI-compatible service for cleanup.** This covers OpenAI, Groq, OpenRouter and local
servers such as LM Studio and llama.cpp. Add its API key (a local server needs none) and set:

```json
"cleanupProvider": "openai",
"openaiBaseURL": "https://api.openai.com/v1",
"openaiModel": "<a chat model your service offers>"
```

**An OpenAI-compatible service for speech.** Audio is sent to `speechBaseURL` +
`/audio/transcriptions`, for dictation and for meetings.

```json
"speechProvider": "openai",
"speechBaseURL": "https://api.groq.com/openai/v1",
"speechModel": "whisper-large-v3-turbo"
```

The model names above are examples; use ones from your service's model list. If speech and cleanup
use the same base URL they share the cleanup key. Otherwise give the speech service its own key.

With an external service, your audio or transcripts leave your Mac and that service's terms apply.
Speaker identification in meetings always runs on your Mac.

## Use

| Action | How |
|---|---|
| Dictate | Hold **Right ⌥**, speak, release |
| Hands-free dictation | Double-tap **Right ⌥**; tap again to finish |
| Command mode | Select text, hold **Right ⌘**, say what to do. With nothing selected it writes new text at the cursor |
| Cancel | **Esc** while recording or processing |
| Meeting notes | Menu → **Start Meeting Notes**, then **Stop & Summarize** in the meeting window |
| Paste last / history | Menu → **Paste Last Transcript**, **Recent** |

Dictation removes filler words and applies self-corrections ("at 3, no wait, 4" becomes "at 4").
Spoken formatting such as "new line", "new paragraph", "bullet point" and "question mark" works.
Tone adapts to the app you're in: casual in Slack and Messages, formal in Mail, literal in code
editors and terminals.

Text is inserted by pasting, and your previous clipboard is restored afterwards. If no text field
is focused, the text is left on the clipboard.

### Meeting notes

Your microphone is labelled **Me** and everything your Mac plays (Zoom, Meet, Teams, Slack huddles)
is labelled **Them**. No bot joins the call.

When you stop, LocalFlow tells the voices on the other side apart, on your Mac (macOS 15 or later):
**Them** becomes **Person 1**, **Person 2** and so on. Then click a speaker in the transcript to name
them. A name for a Person appears in the transcript, the summary and the saved notes; a name for
**Them** only reaches the transcript, because "them" is also an ordinary word in the summary.
The speaker models (about 22 MB) download the first time you start a meeting. Each chunk of the
transcript (6 to 20 seconds, cut at pauses) gets one speaker, so quick back-and-forth inside a chunk
goes to whoever spoke most.

When a call app starts using your microphone, a card slides up in the bottom-right corner offering
to **Take Notes**. When the call ends, a second card offers **Stop & Summarize**. This works with
Zoom, Microsoft Teams, Google Meet and other browser calls, Slack huddles, Webex, FaceTime, Discord
and WhatsApp. Turn it off in Settings.

- The live transcript runs a few seconds behind the conversation.
- **What did I miss?** recaps the last 5 minutes and flags anything someone asked you.
- **Stop & Summarize** writes a title, summary, key points, decisions, action items and open
  questions, followed by the full transcript.
- Notes are saved as Markdown in `~/Documents/LocalFlow Meetings/`. The file is updated as the
  meeting goes, so a crash doesn't lose the transcript.
- Echo cancellation keeps call audio from your speakers out of the **Me** track. Headphones still
  give the cleanest result.

You're responsible for telling people they're being recorded where the law requires it.

## Configure

Menu → **Settings…** covers hotkeys, services, meetings, sounds and launch at login. The rest lives
in `~/Library/Application Support/LocalFlow/config.json`: open it with Menu → **Advanced** →
**Edit Config File…**, and choose **Reload Config File** after saving.

| Key | Purpose |
|---|---|
| `dictionary` | Names and jargon to spell correctly, e.g. `["Kubernetes", "PBA"]` |
| `replacements` | Fixed corrections, e.g. `{"wisper flow": "Wispr Flow"}` |
| `snippets` | `[{"trigger": "my calendar link", "expansion": "https://cal.com/..."}]` |
| `appStyles`, `styles` | Tone per app: bundle ID → `casual`, `formal`, `code`, `default`, or your own style |
| `dictationKey`, `commandKey` | `rightOption`, `leftOption`, `rightCommand`, `leftCommand`, `rightControl`, `rightShift`, `fn`. Also set from the setup window. `commandKey` can be `none` |
| `speechProvider` | `local` (whisper.cpp on your Mac) or `openai` (an OpenAI-compatible API) |
| `speechBaseURL`, `speechModel` | The external speech service and its model |
| `cleanupProvider` | `auto`, `anthropic`, `openai`, `ollama`, `none`. `auto` uses Claude if it has a key, then the OpenAI-compatible service if it has a key and a model, else Ollama |
| `openaiBaseURL`, `openaiModel` | The OpenAI-compatible cleanup service and its model |
| `anthropicModel` | Default `claude-opus-5-5`; `claude-haiku-5-5` responds faster |
| `ollamaModel`, `ollamaURL` | Default `qwen3:4b-instruct` at `http://127.0.0.1:11434` |
| `whisperServerPath`, `whisperModel` | The local speech server and model file. Homebrew's usual locations are found automatically |
| `language` | `en`, another language code, or `auto` |
| `meetingsFolder` | Where meeting notes are saved |
| `meetingEchoCancellation` | `true` by default |
| `meetingDetection` | Offer to take notes when a call starts; `true` by default |

If you use `fn` as a hotkey, set System Settings → Keyboard → "Press 🌐 key to" → **Do Nothing**.

## Files

| Path | Contents |
|---|---|
| `~/Library/Application Support/LocalFlow/config.json` | Settings |
| `~/Library/Application Support/LocalFlow/history.sqlite` | Dictation history |
| `~/Library/Application Support/LocalFlow/models/` | whisper and VAD models |
| `~/Documents/LocalFlow Meetings/` | Meeting notes |
| `~/Library/Application Support/FluidAudio/Models/` | Speaker models |
| `~/Library/Logs/LocalFlow/whisper-server.log` | Speech server log |

## Development

```sh
swift build -c release    # build only
swift test                # unit tests (needs Xcode, not just the Command Line Tools)
./build.sh                # build, bundle, sign and install to ~/Applications
```

Test the pipelines without the UI, using 16 kHz mono WAV files:

```sh
.build/release/LocalFlow --test clip.wav com.tinyspeck.slackmacgap            # dictation, Slack style
.build/release/LocalFlow --test clip.wav com.apple.mail "selected text here"  # command mode
.build/release/LocalFlow --test-meeting me.wav them.wav                       # meeting notes
.build/release/LocalFlow --mic-users                                          # apps using the mic now
.build/release/LocalFlow --test-prompt us.zoom.xos                            # show the call card
.build/release/LocalFlow --test-setup                                         # show the setup window
LOCALFLOW_RENDER_DIR=docs/images swift test --filter Renders                  # redraw the README images
```

| File | Responsibility |
|---|---|
| `HotkeyMonitor.swift` | Global modifier-key hotkeys (CGEvent tap) |
| `AudioRecorder.swift` | Dictation recording and WAV encoding |
| `Transcriber.swift` | Speech-to-text: the local server or an OpenAI-compatible API |
| `WhisperServer.swift` | Runs `whisper-server` and sends it audio |
| `Cleaner.swift` | Cleanup, command mode and meeting prompts for Claude, OpenAI-compatible services and Ollama |
| `DictationController.swift` | Record → transcribe → clean up → insert |
| `TextInserter.swift` | Paste with clipboard restore, read the selection |
| `MeetingCapture.swift` | Microphone and system-audio capture, split at pauses |
| `MeetingSession.swift`, `MeetingWindow.swift` | Live transcript, catch-up, summary, saving |
| `SpeakerDiarizer.swift` | Tells the other side's voices apart ([FluidAudio](https://github.com/FluidInference/FluidAudio)) |
| `MeetingDetector.swift`, `MeetingPrompt.swift` | Detect calls from microphone use; the slide-up card |
| `HUD.swift` | The floating recording indicator |
| `PermissionsWindow.swift`, `ModelSetup.swift` | The setup window: permissions, model downloads, hotkeys |
| `SettingsWindow.swift` | The settings window |
| `UpdateChecker.swift` | Finds new versions in the Homebrew tap and upgrades through Homebrew |
| `History.swift`, `Keychain.swift`, `Config.swift` | Storage, API keys and settings |
| `HTTP.swift` | Request helpers shared by the services |

The app icon is generated by `swift scripts/make-icon.swift`, which writes `Resources/AppIcon.icns`.
The README's animation and screenshots are drawn from the app's own views, not recorded.

Releases are built, signed and notarized by CI when a version tag is pushed; see
[docs/releases.md](docs/releases.md).

### Code signing and permissions

macOS ties permissions to the app's signature. Homebrew installs are signed with a Developer ID, so
permissions carry over between versions. For source builds, `scripts/create-signing-cert.sh` creates a
self-signed certificate named "LocalFlow Self-Signed" in your login keychain, and `build.sh` signs
with it automatically, so permissions survive rebuilds. It doesn't change any trust settings.
Without it, `build.sh` signs ad hoc and every rebuild resets permissions. To use a different
identity, set `LOCALFLOW_SIGN_ID`.

If permissions get stuck, reset them and grant them again from the setup window:

```sh
tccutil reset Accessibility dev.localflow.LocalFlow
tccutil reset ScreenCapture dev.localflow.LocalFlow
```

## Uninstall

```sh
brew uninstall --cask sirsjg/localflow/localflow    # or: rm -rf ~/Applications/LocalFlow.app
rm -rf "$HOME/Library/Application Support/LocalFlow" ~/Library/Logs/LocalFlow
while security delete-generic-password -s LocalFlow >/dev/null 2>&1; do :; done   # saved API keys
tccutil reset All dev.localflow.LocalFlow
security delete-certificate -c "LocalFlow Self-Signed"   # if you created the signing certificate
```

Meeting notes in `~/Documents/LocalFlow Meetings/` are kept.

## License

[MIT](LICENSE). LocalFlow depends on [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT)
and [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0). It is not affiliated
with Wispr Flow.
