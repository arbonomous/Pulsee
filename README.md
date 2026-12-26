# Pulsee

**Pulsee** is a lightweight, 100% local-first native macOS menu bar application (Swift 5.10 / SwiftUI, macOS 13.0+ with graceful upgrades on macOS 14.0+ and 14.2+) that acts as a private, bot-free meeting notepad and daily activity assistant.

It listens to calls/voice notes, observes active window context on change, and synthesizes everything into a clean **Did / Doing / Need to Do** log—with **no Ollama, no Python runtime, no cloud APIs, and no external database server**.

## Adaptive Hardware Profiles

`HardwareProfiler` detects CPU architecture (`arm64` vs `x86_64`), core count, physical RAM, macOS version, available disk space, battery/Low Power Mode, and thermal state at launch and auto-selects a safe tier (overridable in **Settings → Hardware**):

| Tier | Auto-Selected For | Speech-to-Text (`whisper.cpp`) | Local LLM (`llama.cpp`, `Q4_K_M`) | Memory Policy | Intervals |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Lite** | 8 GB Apple Silicon or Intel (`x86_64`) | `ggml-tiny.en.bin` (alt: `ggml-base.en.bin`) | `Qwen2.5-1.5B-Instruct-Q4_K_M.gguf` (~986 MB) | Unload LLM immediately after each pass | 10s screen / 180s rollup |
| **Balanced** *(default)* | 16–24 GB Apple Silicon | `ggml-distil-small.en.bin` (~336 MB) | `qwen2.5-3b-instruct-q4_k_m.gguf` (~2.10 GB) | Idle unload (10m) + memory-pressure unload | 7s screen / 120s rollup |
| **Pro** | 32 GB+ Apple Silicon | `ggml-distil-medium.en.bin` (alt: `ggml-small.en.bin`) | `Qwen2.5-7B-Instruct-Q4_K_M.gguf` (~4.68 GB) | Idle unload (10m) + memory-pressure unload | 5s screen / 90s rollup |

- **Power & Thermal Awareness:** Background OCR and rollups automatically **throttle** on battery + Low Power Mode (or serious thermal state) and **pause** when free disk space drops below **5 GB** (or critical thermal pressure).
- **No Bundled Weights:** Models are downloaded on demand into `~/Library/Application Support/Pulsee/Models/` via a resumable HTTPS streaming downloader with **SHA-256 verification** (pinned LFS digests for Qwen GGUF and `ggml-small.en.bin`; Hub-attested `X-Linked-Etag` SHA-256 verification for other Whisper models).

## Architecture

```text
Pulsee/
├── Bridges/
│   ├── Package.swift                 # Isolates whisper & llama XCFrameworks (prevents ggml.h collisions)
│   ├── PulseeWhisperBridge/
│   │   └── WhisperCBridge.swift      # C bridge wrapping whisper.xcframework (b5907)
│   └── PulseeLlamaBridge/
│       └── LlamaCBridge.swift        # C bridge wrapping llama.xcframework (b13721)
├── Pulsee/
│   ├── App/
│   │   ├── PulseeApp.swift           # MenuBarExtra, Main Window, Quick Scratchpad, Settings
│   │   ├── MainWindowView.swift      # Live/Notes, Timeline (Activity Cards), Tasks (Did/Doing/Need to Do)
│   │   ├── SettingsView.swift        # Hardware, Models, Permissions, Privacy & Exclusions
│   │   ├── PulseeCoordinator.swift   # Wires capture, AI actors, storage, rollup, and UI state
│   │   └── Models.swift              # Shared Sendable/Codable models & AppDirectories
│   ├── System/
│   │   ├── HardwareProfiler.swift    # RAM, arch, OS, disk, battery/Low Power Mode, thermal detection
│   │   └── PermissionManager.swift   # Live status checks & System Settings deep links
│   ├── Capture/
│   │   ├── AudioResampler.swift      # RT ring buffer, 16 kHz Float32 mono resampler, 5–10s VAD chunker
│   │   ├── SystemAudioCapture.swift  # Core Audio Process Tap (14.2+) / ScreenCaptureKit fallback ("Them")
│   │   ├── MicAudioCapture.swift     # AVAudioEngine mic tap + AirPods/USB switch recovery ("Me")
│   │   ├── ScreenObserver.swift      # Multi-display active window watcher + SCScreenshotManager/SCStream
│   │   └── TextExtractor.swift       # Accessibility API -> Apple Vision OCR fallback + pixel-diff
│   ├── AI/
│   │   ├── WhisperEngine.swift       # Actor wrapping PulseeWhisperBridge (Metal / Accelerate fallback)
│   │   ├── LocalLLMEngine.swift      # Actor wrapping PulseeLlamaBridge (strict Lite unload)
│   │   └── ModelManager.swift        # Resumable tier downloader & SHA-256 verifier
│   ├── Storage/
│   │   ├── DatabaseManager.swift     # SQLite WAL + FTS5 full-text search + triggers + migrations
│   │   └── RollupEngine.swift        # Periodic Activity Card & Did/Doing/Need to Do synthesis
│   └── Resources/
│       ├── Info.plist                # Privacy usage descriptions & LSMinimumSystemVersion 13.0
│       └── Pulsee.entitlements       # Non-sandboxed (AX/SCK/Process Tap), audio-input, network.client
├── Scripts/
│   └── package-app.sh                # Builds, embeds frameworks, sets rpath, and signs Pulsee.app
├── Tests/PulseeTests/
│   └── PulseeTests.swift             # Unit tests (hardware, FTS5, audio, JSON parser, exclusions)
├── Package.swift
└── project.yml                       # XcodeGen spec for universal arm64 + x86_64 Xcode project
```

### Why `Bridges/` Exists
Both upstream XCFrameworks (`whisper.xcframework` b5907 and `llama.xcframework` b13721) export `ggml.h`, `ggml-backend.h`, and `gguf.h` in their module maps. Importing both directly in the same Swift target causes Clang header redefinition errors. Isolating each behind a dedicated Swift module in `Bridges/` (`PulseeWhisperBridge` and `PulseeLlamaBridge`) prevents any collision while keeping both universal (`arm64` + `x86_64`) frameworks linked cleanly.

## Building on macOS

### Prerequisites
- macOS 13.0+ (macOS 14.2+ recommended for Core Audio Process Taps and `SCScreenshotManager`)
- Xcode 15.3+ (Swift 5.10+)
- Optional: [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Option A: Signed `.app` Bundle via SwiftPM
```bash
./Scripts/package-app.sh
open build/Pulsee.app
```
> **Important:** `package-app.sh` ad-hoc signs (`codesign --force --deep --entitlements ... --sign -`) by default. On macOS 14.2+, unsigned binaries receive zero-filled silence from Core Audio Process Taps.

### Option B: Generate Xcode Project (Universal `arm64 + x86_64`)
```bash
xcodegen generate
open Pulsee.xcodeproj
```

### Run Unit Tests
```bash
swift test
```

> **Note on macOS 13.0–13.2:** Upstream prebuilt `whisper.xcframework` and `llama.xcframework` declare `MinimumOSVersion = 13.3` in their `Info.plist`. Linking with deployment target `13.0` works with a benign linker version warning; for strict macOS 13.0–13.2 distribution, rebuild the XCFrameworks locally with `MACOS_MIN_OS_VERSION=13.0`.

## macOS Permissions Guide

| Permission | Why Pulsee Needs It | Notes |
| :--- | :--- | :--- |
| **Microphone** | Captures `"Me"` track via `AVAudioEngine`. | Voice processing is intentionally disabled so it never conflicts with Process Taps. |
| **Screen & System Audio Recording** | Captures `"Them"` audio and optional OCR fallback. | On macOS 14.2+, Core Audio Process Taps capture audio without screen recording overhead when in **Audio Only** mode. |
| **Accessibility** | Reads active window titles and text without taking screenshots. | Skips `AXSecureTextField` (password fields) automatically. |

## Privacy Guarantees
- **100% On-Device Inference:** No external API keys, no telemetry, no meeting bots.
- **Zero Saved Screenshots:** Every `CGImage` captured for Vision OCR fallback lives only in memory for the duration of `VNRecognizeTextRequest` and is discarded immediately.
- **Default Exclusion List:** Pre-configured to skip `1Password`, `Keychain Access`, `Bitwarden`, `Apple Passwords`, and `Private Browsing` / `Incognito` / `InPrivate` windows (fully editable in **Settings → Privacy & Exclusions**).
- **Local SQLite Database:** Stored at `~/Library/Application Support/Pulsee/pulsee.db` with FTS5 full-text search and one-click clear in Settings.
