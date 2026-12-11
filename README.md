# InterviewCue

A small native macOS menu bar app that listens to an interviewer over system audio and streams spoken, first-person talking points in a floating window. It runs on top of local CLI agents (`agy`, `codex`, `claude`) or local `Ollama` models you already have set up on your Mac — no third-party Swift packages, no paid wrapper, and no separate cloud account.

---

## What it does

- **Menu bar app with a floating HUD**: Runs as an accessory app (`LSUIElement`) so it stays out of the Dock. The floating panel is draggable, remembers its window position, stays above full-screen apps, and uses `.nonactivatingPanel` so reading notes doesn't steal focus from your meeting. Closing the window hides it without quitting the app.
- **Hide from screen capture (optional)**: Uses Apple's `NSWindow.sharingType = .none` (enabled by default) and can be toggled from the overlay top bar, menu bar, or Settings.
- **Scrolling card feed**: When an interviewer jumps in with a follow-up or interrupts mid-answer, the new question queues up (or merges if it arrives before the first token) instead of wiping out the answer you were reading. Scrolling up pauses auto-follow until you jump back to the bottom.
- **Live system audio + pause detection**: Captures meeting audio directly via `ScreenCaptureKit` (excluding InterviewCue's own audio, no virtual audio driver needed), with optional microphone or mixed system+mic capture via `AVAudioEngine`. Apple's `Speech` framework transcribes in real time with a 45–57 second rolling task handoff to work around Apple's 60-second recognition limit, filler-word filtering, and an adjustable pause trigger (`0.4s`–`5.0s`, default `1.4s`).
- **Matches the interviewer's language**: Answers are written as short, first-person spoken paragraphs (roughly 30–45 seconds to say out loud) in whatever language the interviewer used — English, Mandarin, Cantonese, or Japanese. Includes four one-click follow-up buttons: shorten to 30 seconds, add a personal example, go deeper on details, or switch between Chinese and English.
- **Preloaded context & live model detection**: Enter the target company, role, interview round, job description, and your background (or import `.pdf`, `.md`, `.txt`, `.rtf`, `.json` files, or point to a local folder via `--add-dir`). Model selection probes the actual models available on your machine across all four backends (`agy models`, Claude Code's `stream-json` `initialize` response + `~/.claude/settings.json`, Codex's `app-server` / `~/.codex/models_cache.json` + `config.toml`, and Ollama's `/api/tags`).
- **Bilingual UI (Chinese / English)**: Follows your macOS system language by default and switches live between Chinese and English from the Settings header or menu bar without restarting.
- **One-click Screen Recording recovery**: If macOS blocks system audio after a local rebuild, both the warning banner and menu bar offer a shortcut to reset the stale TCC entry and relaunch.

---

## Compatibility

### OS & hardware

| Target | Status | Notes |
| --- | --- | --- |
| **macOS 14.0 (Sonoma) or later** | Supported | Relies on `ScreenCaptureKit` audio capture and modern SwiftUI / AppKit APIs |
| **Apple Silicon (`arm64`)** | Tested | Built and tested on Apple Silicon with Swift 6.4.2 |
| **Intel Mac (`x86_64`)** | Untested | Should compile from source with `swift build`, but not tested on Intel hardware |
| **macOS 13 or older / Windows / Linux** | Not supported | Built directly on native macOS frameworks |

### Build toolchain

- Requires **Swift 6.0+** and **Xcode Command Line Tools** (`xcode-select --install`).
- Full Xcode is **not** required. The codebase deliberately avoids `SwiftUIMacros` (`@State`, `@Observable`, etc.) so pure Command Line Tools builds work cleanly.

### Agent backends

| Backend | How it connects | Default model | Verification | Requirements |
| --- | --- | --- | --- | --- |
| **Antigravity CLI (`agy`)** | Persistent `stream-json` daemon + `--add-dir` + dynamic model fallback | `gemini-4-hydrogen-low` | Fully tested (unit tests, 16-question bilingual stress run, GUI) | `agy` installed and signed in |
| **Ollama** | Local HTTP stream (`http://127.0.0.1:11434/api/chat`, `keep_alive: 30m`) | `qwen2.5:7b` | Verified warm streaming (<1s first token on Apple Silicon) | `ollama serve` running with model pulled |
| **Claude Code (`claude`)** | `claude -p --output-format stream-json` + `--resume` | `haiku` | Stream parser covered by unit tests | `claude` installed and signed in |
| **Codex CLI (`codex`)** | `codex exec --skip-git-repo-check --json` | `gpt-5-codex-mini` | Stream parser covered by unit tests | `codex` installed and signed in |

Because GUI `.app` bundles on macOS inherit a minimal `PATH`, InterviewCue automatically checks `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, and `~/.npm-global/bin`. You can also set a custom binary path in Settings.

### Meeting apps, speech locales & UI language

- **Meeting apps**: System audio capture works with Zoom, Tencent Meeting, Lark/Feishu, Google Meet, Microsoft Teams, or any browser call that plays through macOS system output.
- **Speech recognition**: Supports switching between `zh-CN`, `en-US`, `zh-HK`, and `ja-JP` via Apple `SFSpeechRecognizer`, preferring on-device recognition when the system supports it.
- **UI language**: Full Chinese and English UI (`Follow System`, `中文`, `English`), switchable live from Settings or the menu bar. Generated answers independently mirror whatever language the interviewer speaks.
- **Code signing**: `scripts/bundle_app.sh` defaults to ad-hoc signing (`codesign --sign -`). If you have `CODESIGN_IDENTITY` set, or a keychain certificate named `"InterviewCue Local Dev"` or `"Apple Development"`, the script will sign with that instead.

---

## Known limitations

1. **macOS 14+ only**: Everything is built directly on `AppKit`, `ScreenCaptureKit`, `Speech`, `AVFoundation`, `PDFKit`, and `Carbon`. There is no cross-platform version.
2. **Screen-capture hiding is not bulletproof**: The hide-from-capture option only uses Apple's documented `NSWindow.sharingType = .none`. That keeps the window out of standard macOS Window Server captures (QuickTime, OBS, regular Zoom / Meet / Teams / Tencent Meeting screen shares), but it will not hide the window from external cameras, hardware capture cards, or low-level/kernel proctoring software. Turning the toggle off makes the window capturable again.
3. **Ad-hoc builds lose Screen Recording permission on rebuild**: There is no Apple Developer notarization here, so default builds are ad-hoc signed. Every time you run `bash scripts/bundle_app.sh`, the binary gets a new `cdhash`. macOS TCC keeps the old hash in *Screen & System Audio Recording*, which causes a frustrating state where the toggle in System Settings looks ON while macOS keeps rejecting the app. When that happens, click the in-app **清理旧授权并重启** (reset stale permission & relaunch) button — or run `/usr/bin/tccutil reset ScreenCapture com.local.interviewcue` — and grant permission once more. Signing with a stable local certificate via `CODESIGN_IDENTITY` avoids this.
4. **Latency depends on the backend you choose**: Cloud-backed CLIs (`agy`, `claude`, `codex`) still hit remote inference servers. In live stress runs, warm `agy` sessions averaged around 5–10 seconds to first token (and cold warm-up takes longer). If you want sub-second first tokens or full offline operation, switch to a small `Ollama` model on Apple Silicon (`qwen2.5:7b` or `gemma3:4b`) and trade off some answer depth.
5. **Apple `SFSpeechRecognizer` caveats**: You pick one active recognition locale at a time (`zh-CN`, `en-US`, `zh-HK`, or `ja-JP`), so heavy code-switching or strong accents can reduce accuracy. Locales without downloaded offline speech packs require internet access and macOS Dictation enabled. The 45–57s rollover avoids Apple's 60-second hard cutoff, though a long unbroken monologue can still hit a brief seam during handoff. System audio capture also has no speaker diarization — music, browser videos, or other voices playing on your Mac will be transcribed too.
6. **Source-only release**: No prebuilt `.app` binaries are committed to this repo; build locally with `bash scripts/bundle_app.sh`.

---

## Getting started

```bash
# 1. Clone the repo
git clone https://github.com/Doooo4love/InterviewCue.git
cd InterviewCue

# 2. Build (debug)
swift build

# 3. Run unit tests (stream parsing, live model parsers, bilingual UI, prompt rules, env sanitization, interjection queueing, persistence)
swift test

# 4. (Optional) Probe real detected models across agy / claude / codex / ollama
swift run InterviewCue --probe-models

# 5. Build and bundle dist/InterviewCue.app (release)
bash scripts/bundle_app.sh

# 6. (Optional) Headless bilingual smoke test against local agy
./dist/InterviewCue.app/Contents/MacOS/InterviewCue --smoke-test-agy

# 7. (Optional) Full agent stress test
./dist/InterviewCue.app/Contents/MacOS/InterviewCue --stress-test-agent

# 8. Launch the app
open dist/InterviewCue.app
```

To sign with a stable certificate so you don't have to re-approve Screen Recording after rebuilds:

```bash
CODESIGN_IDENTITY="InterviewCue Local Dev" bash scripts/bundle_app.sh
```

---

## macOS permissions

When you start listening for the first time, grant the permissions you need under **System Settings -> Privacy & Security**:

1. **Screen & System Audio Recording**: Required for *System Audio* or *System Audio + Microphone* mode. InterviewCue only reads the audio stream and never records or saves screen video.
2. **Speech Recognition**: Required to transcribe audio into text.
3. **Microphone**: Required only if you use *Microphone* or *System Audio + Microphone* mode.

---

## Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌥ Space` | Show / hide the floating overlay |
| `⌘ ⇧ Return` | Send current live transcript (or input box) to the agent immediately |
| `⌘ ⇧ L` | Start / stop listening |
| `⌘ Q` | Quit InterviewCue |

The menu bar icon also gives quick access to the screen-capture protection toggle, Settings (`⌘,`), warming/resetting the local agent (`⌘R`), and resetting stale Screen Recording permissions.

---

## Privacy, disclaimer & license

- **Local storage**: Your resume notes, job descriptions, settings, and Q&A history are stored locally in `~/Library/Application Support/InterviewCue/` (`profile.json` and `history.json`). InterviewCue has no telemetry and no backend server of its own; prompts are only sent to whichever CLI or local model you choose (100% offline with Ollama).
- **Disclaimer**: This project is built for interview preparation, mock interviews, spoken-phrasing practice, and post-interview review. Please follow your target company's rules, interview platform policies, and local laws — you are responsible for how you use it.
- **Background research**: A comparison of existing open-source macOS interview tools (written in Chinese) is available in [DOCS_OSS_COMPARISON.md](DOCS_OSS_COMPARISON.md).
- **License**: Released under the [MIT License](LICENSE).
