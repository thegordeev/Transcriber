# Transcriber

Native macOS menu bar application for Russian speech-to-text using [GigaAM-v3](https://huggingface.co/ai-sage/GigaAM-RNNT/tree/e2e_rnnt) — a state-of-the-art Russian ASR model by SberDevices.

Press **⌘+⌥+R** anywhere to record your voice. The app transcribes speech and automatically pastes the result into the active text field.

![Preview](preview.png)

## Features

- **GigaAM-v3 Russian ASR** — multiple model variants (E2E RNNT, E2E CTC, RNNT, CTC), switchable from the menu bar
- **Global hotkey ⌘+⌥+R** — start/stop recording from any app, implemented via Carbon API (no Input Monitoring permission needed)
- **Auto-paste** — recognized text is placed in the clipboard and pasted via ⌘+V simulation (requires Accessibility permission)
- **Compact pill indicator** — floating recording indicator designed in Figma, with real-time audio level visualization (11 independent frequency bars)
- **Multiple indicator states** — recording (timer + audio bars), processing (spinner), done (checkmark), error (exclamation mark with orange background)
- **Menu bar icon** — SVG sound wave icon, adapts automatically to light/dark mode via macOS template images
- **Embedded Python backend** — FastAPI server bundled inside the .app, starts automatically on launch
- **Microphone selection** — choose any input device from Settings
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
│   ├── transcriber.py              # GigaAM model wrapper
│   ├── models_manager.py           # Model loading + ffmpeg patch
│   └── requirements.txt
├── scripts/
│   ├── setup_backend.sh            # Create Python venv + install dependencies
│   └── build_app.sh                # Full build: Swift + Python + .app bundle
├── app-logo.icon/                  # macOS 26+ icon bundle (purple wave design)
└── svg.svg                         # Menu bar icon SVG
```

The app consists of two parts: a native Swift menu bar app (frontend) and an embedded Python FastAPI server (backend). On launch, the Swift app starts the Python backend, which loads the GigaAM-v3 model. When the user presses ⌘+⌥+R, audio is recorded as a 16kHz mono WAV file, sent to the backend via HTTP multipart upload, and the transcribed text is pasted into the active app.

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
2. Wait for the model to load (~7 seconds on first launch)
3. Place your cursor in any text field
4. Press **⌘+⌥+R** to start recording
5. Speak in Russian
6. Press **⌘+⌥+R** again to stop (or it auto-stops after the configured timeout)
7. The pill indicator shows "Обработка..." while transcribing
8. Recognized text is automatically pasted at the cursor position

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
