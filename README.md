# Transcriber

Native macOS menu bar application for Russian speech-to-text. Version **2.1** — see [docs/CHANGELOG.md](docs/CHANGELOG.md).

Press **⌘+⌥+R** anywhere to record your voice. Press it again to transcribe — the result lands in the clipboard. The ✕ button on the floating pill cancels the recording without sending anything anywhere.

![Preview](preview.png)

## Features

- **Three ASR engines** — [Whisper large-v3](https://huggingface.co/mlx-community/whisper-large-v3-mlx) (local, MLX), [GigaAM-v3](https://huggingface.co/ai-sage/GigaAM-v3) (local, best Russian), GPT-4o Transcribe (OpenAI cloud, needs API key)
- **Lazy model loading with progress** — only the model for the selected engine is loaded; settings show per-model badges and a progress bar, the menu bar shows "Загрузка модели… N%". Cloud mode loads nothing and is ready instantly
- **Token counter for cloud mode** — tokens spent per recording and in total, shown in the menu bar and Settings
- **True cancel** — the ✕ button discards the recording; no audio is sent to local models or the cloud
- **Filler-word cleanup** — configurable list of words/phrases removed from the result
- **Global hotkey ⌘+⌥+R** — start/finish recording from any app, implemented via Carbon API (no Input Monitoring permission needed)
- **Compact pill indicator** — floating recording indicator designed in Figma, with real-time audio level visualization (11 independent frequency bars)
- **Menu bar icon** — SVG sound wave icon, adapts automatically to light/dark mode via macOS template images
- **Embedded Python backend** — FastAPI server bundled inside the .app, starts automatically on launch
- **Microphone selection** — choose any input device from Settings (identified by stable device UID, survives reboots)
- **macOS 13+ support** — built with Swift Package Manager, no Xcode project required

## Architecture

```
Transcriber/
├── swift/                          # Swift frontend (macOS app)
│   ├── Package.swift               # SPM package definition
│   └── Transcriber/
│       ├── Info.plist
│       └── Sources/
│           ├── App/                 # AppDelegate, AppState, MenuBarManager
│           ├── Services/            # AudioRecorder, HotkeyManager, TextInserter, TranscriptionService
│           └── UI/                  # RecordingPanelController, SettingsView
├── backend/                        # Python backend
│   ├── server.py                   # FastAPI server (port 19876)
│   ├── transcriber.py              # Whisper / GigaAM / OpenAI transcription
│   ├── models_manager.py           # Lazy model loading with progress + ffmpeg patch
│   ├── postprocessor.py            # Filler-word cleanup
│   └── requirements.txt
├── scripts/
│   ├── setup_backend.sh            # Create Python venv + install dependencies
│   └── build_app.sh                # Full build: Swift + Python + .app bundle
├── docs/                           # CHANGELOG, PRD, build guide, plans
├── tests/                          # Backend + Swift contract tests
├── app-logo.icon/                  # macOS 26+ icon bundle (purple wave design)
└── svg.svg                         # Menu bar icon SVG
```

The app consists of two parts: a native Swift menu bar app (frontend) and an embedded Python FastAPI server (backend). On launch, the Swift app starts the Python backend and asks it (via `POST /models/prepare`) to load only the model needed for the selected ASR engine; loading progress is polled via `GET /health`. When the user presses ⌘+⌥+R, audio is recorded as a 16kHz mono WAV file, sent to the backend via HTTP multipart upload, and the transcribed text is copied to the clipboard.

## Build & Install

### Prerequisites

- macOS 13+
- Python 3.10+
- Swift 5.9+ (included with Xcode or Command Line Tools)
- ~2 GB disk space (for the model and Python environment)

### Setup

```bash
# 1. Clone the repository
git clone https://github.com/thegordeev/Transcriber.git
cd Transcriber

# 2. Set up Python backend (creates venv, installs dependencies, downloads model)
bash scripts/setup_backend.sh

# 3. Build the .app bundle
bash scripts/build_app.sh

# 4. Install to Applications
cp -R build/Transcriber.app /Applications/

# 5. Launch
open /Applications/Transcriber.app
```

### Permissions

On first launch, macOS will ask for:

- **Microphone** — required for recording voice
- **Accessibility** — required for auto-paste (⌘+V simulation). Grant in System Settings → Privacy & Security → Accessibility

If Accessibility is not granted, recognized text will be copied to the clipboard but not auto-pasted. You can paste manually with ⌘+V.

## Usage

1. Launch Transcriber — it appears as a sound wave icon in the menu bar
2. For local engines, wait for the model to load (progress shown in the menu bar and Settings); the cloud engine (GPT-4o Transcribe) is ready instantly
3. Press **⌘+⌥+R** to start recording and speak
4. Press **⌘+⌥+R** again to finish and transcribe (or it auto-stops after the configured timeout)
5. To discard the recording without transcribing (and without spending tokens), click the **✕** button on the floating pill
6. The pill shows "Обработка..." while transcribing, then "Скопировано" (with the token count in cloud mode)
7. Paste the recognized text with ⌘+V

## Design

The recording indicator pill and app icon were designed in [Figma](https://www.figma.com/design/XLyuCBqrW9hxePpJNbFX1G/---). The pill has 6 states:

| State | Description |
|-------|-------------|
| Minimum sound | All 11 bars at 2px height (dots) |
| Recording | Timer + animated bars reacting to voice |
| Maximum sound | All bars at full 16px height |
| Processing | Gray pill with "Обработка..." text |
| Done | Purple pill with "Готово!" / "Текст готов!" + checkmark |
| Error | Orange pill with error message + "!" indicator |

## Known Issues

### Built-in MacBook microphone records silence

The most critical issue. When using the built-in MacBook microphone, the recording captures silence (peak=0, rms=0). External microphones (USB, Bluetooth, iPhone Continuity) work correctly.

Possible causes:
- The `installTap` format may not match the hardware input format on some devices
- macOS 26 may have stricter TCC enforcement for ad-hoc signed apps
- The audio tap might need explicit sample rate negotiation with the built-in audio unit

Workaround: use any external microphone.

### App icon may show default grid in Launchpad

The app includes both `.icon` (macOS 26+ format) and `.icns` (legacy format) icons. Due to aggressive icon caching by macOS, the icon may not appear immediately after installation. Running `lsregister -f /Applications/Transcriber.app` and restarting Dock usually fixes this.

### Audio bars spacing

The spacing between the audio level bars and the stop button in the recording pill may not perfectly match the Figma design. The bars should have equal padding on both sides (between timer and bars, and between bars and stop button).

## Tech Stack

- **Swift 5.9** — native macOS app, SwiftUI for recording panel
- **Python 3.10+** — backend with FastAPI and GigaAM-v3
- **GigaAM-v3** — Russian ASR model by SberDevices (ai-sage/HuggingFace)
- **Carbon API** — global hotkey registration (RegisterEventHotKey)
- **AVAudioEngine** — microphone recording with manual WAV writing
- **SPM** — Swift Package Manager (no Xcode project)

## Workarounds for macOS 26

Several workarounds were implemented for macOS 26 (Tahoe) beta compatibility:

- **AVAudioFile crash** — `AVAudioFile(forWriting:)` triggers heap corruption via `AudioFileFormatRegistry` XPC initialization. Replaced with manual WAV writing via `FileHandle` + 44-byte WAV header.
- **SwiftUI rootView crash** — replacing `hostingView.rootView` during SwiftUI update cycle causes `AGGraphSetOutputValue` use-after-free. Fixed by using `@Published` properties for reactive updates.
- **GigaAM ffmpeg dependency** — the model's `load_audio()` hardcodes ffmpeg. Monkey-patched with a `soundfile`-based implementation in `models_manager.py`.

## License

MIT
