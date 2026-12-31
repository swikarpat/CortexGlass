# AI/ML Overlay Architecture & Technology Stack

An ultra-low-latency, privacy-hardened macOS background daemon and headless Heads-Up Display (HUD) engineered for seamless on-device computer vision, hardware-compositor window virtualization, and contextual Large Language Model (LLM) inference.

---

## Technical Overview

The architecture bridges low-level macOS system APIs (`ScreenCaptureKit`, `Carbon HIToolbox`, `Quartz WindowServer`) with on-device Apple Neural Engine (ANE) machine learning models and multimodal generative AI. It is designed to capture, synthesize, and display real-time technical telemetry without triggering DOM focus violations, browser events, or window-capture hooks.

---

### 1. On-Device Computer Vision & Neural OCR
* **Framework:** Apple `Vision` (`VNRecognizeTextRequest`, `VNImageRequestHandler`).
* **Execution Target:** Apple Silicon Neural Engine (ANE) and unified memory architecture (UMA).
* **Inference Pipeline:** Utilizes deep convolutional and recurrent neural networks trained for scene-text localization and transcription. The pipeline operates entirely offline with zero network latency, transcribing multi-column displays, source code syntax, indentation structures, and mathematical constraints in sub-100ms inference windows.
* **Overlap Stitching Heuristics:** Implements custom algorithmic deduplication over multi-frame sequential captures, analyzing text suffix-prefix line intersections to produce a single contiguous problem document during user scroll events.

### 2. Zero-Copy Display Buffer Streaming
* **Framework:** `ScreenCaptureKit` (`SCShareableContent`, `SCContentFilter`, `SCScreenshotManager`).
* **Stream Composition:** Interfaces directly with GPU display pipelines to ingest full 60fps frame buffers at native retina pixel density without screen flashing or user-visible permission dialogues after initial TCC binding.
* **Dynamic Window Exclusion:** Applies real-time filter masks by querying current process identifiers (`ProcessInfo.processInfo.processIdentifier`). The compositor removes the overlay window entirely from the captured surface, allowing OCR engines to read the underlying desktop contents even when completely occluded.

### 3. Compositor-Level Hardware Stealth
* **Subsystems:** Cocoa AppKit (`NSPanel`), CoreGraphics (`CGWindowSharingType`).
* **Display Server Isolation:** Sets `sharingType = .none` on the underlying `NSWindow` layer. macOS WindowServer excludes the panel's pixel buffer from all capture APIs, rendering it completely invisible to WebRTC browser streams (`navigator.mediaDevices.getDisplayMedia`), Zoom, Microsoft Teams, Google Meet, and native screen recorders.
* **Non-Activating Event Routing:** Instantiates as an `NSPanel` configured with `.nonactivatingPanel` and `ignoresMouseEvents = true`. Pointer clicks, scroll events, and mouse drags pass directly through the visual layer into the active target application without dispatching `window.onblur`, `document.mouseleave`, or `focusout` browser telemetry.

### 4. Low-Level Event Interception & Keystroke Suppression
* **Framework:** Carbon APIs (`HIToolbox`, `RegisterEventHotKey`).
* **Event Tap Mechanism:** Registers global hardware hotkeys directly with macOS event dispatcher targets (`GetApplicationEventTarget`). Hotkeys are intercepted at the kernel/event-broker layer before propagating to frontmost applications.
* **Accidental Chord Swallowing Shield:** Employs an active suppression matrix over unused alphanumeric keys tied to the modifier mask. This absorbs stray key events at the OS level, preventing dead-key symbol leaks (`®`, `´`, `π`, `å`) into external code editors while preserving native word-navigation keystrokes (`Option + Left/Right`).

### 5. Sandboxed Neural Interface Runtime
* **Engine:** `WebKit` (`WKWebView`, `WKUserScript`, `WKWebViewConfiguration`).
* **Headless DOM Automation:** Evaluates non-intrusive JavaScript injection payloads to scrub web chrome (removing sidebars, application navigation drawers, and decorative headers) while binding directly to the LLM's active `contenteditable` nodes.
* **Anti-Fingerprinting Protections:** Employs client scripts to sanitize browser environment flags (e.g., undefining `navigator.webdriver`) to ensure uninterrupted web-socket streaming and dynamic model interaction within hardened runtime containers.

### 6. Continuous Session Audio Tap & Whisper Metal (`1.9.6`)
* **Framework:** `ScreenCaptureKit` system audio stream (`capturesAudio = true`, `excludesCurrentProcessAudio = true`).
* **Continuous 1-Hour Listening & 10s Pre-Roll Buffer:** Maintains a 10-second rolling pre-roll buffer (160,000 floats) during idle listening so opening words are never lost. Pressing `Option + S` once starts continuous listening for the full round backed by a 30-second background chunk timer (`DispatchSourceTimer`), RMS silence gating (`< 0.005` skipped — 0% CPU during solo assessments), serialized `whisperQueue` execution, and unique `/tmp/cortex_audio_<UUID>.wav` cleanup.
* **Rolling Transcript & Multi-Turn Follow-Up Framing:** Every `Option + Return` drains only the short tail since the last chunk, combines `pendingTurnTranscript + tailText` as *latest speech*, promotes prior turns into `earlierSessionTranscript` (`40,000` chars ≈ 60 min for `Opt + 1` / `Opt + 3`; `2,500` chars ≈ 3 min tail for `Opt + 2` Coding), keeps listening silently (`• 🎙️ Live`), and tracks per-mode multi-turn history (last 5 Q&A pairs per mode).
* **Inference Target:** Homebrew `whisper.cpp 1.9.6` (`ggml 1.3.0`, Metal 4 GPU on Apple M5 Pro) preferring `~/.config/overlay/whisper/ggml-large-v3-turbo-q5_0.bin` (`574 MB`, `-l en`, tech-vocabulary `--prompt` with echo guard), falling back to `small.en` / `ggml-base.en.bin`.

### 7. Anti-Thrashing Screen OCR & Algorithmic Anchoring
* **Trigger Isolation:** Autonomous screen diffing loops and character-delta triggers are disabled to eliminate UI thrashing and premature refreshes while the candidate types in website.
* **Controlled OCR Snapshots:** Screen OCR (`captureScreenText()`) is exclusively invoked:
  1. As a context snapshot when stopping an active session recording (`Option + Return: Stop & Solve`), OR
  2. As a direct single-shot screen capture when `Option + Return` is pressed without an active recording.
* **Algorithmic Anchoring Mandate:** Generative synthesis strictly preserves the candidate's existing algorithmic strategy, data structures, and naming conventions in website, preventing disruptive paradigm shifts.

### 8. Explicit Mode Routing & Live Prompt Synthesis
* **Deterministic 3-Mode Engine:** Mode selection is strictly manual via Carbon hotkeys (`Option + A` Auto Mode and `Option + 7 / 8` corner snaps are permanently removed and suppressed). The active mode's border color automatically tints the **`SPATIAL HUD`** title, top mode badge, idle `Active:` pill, and active mode row:
  - **Option + 1 (Behavioral, Projects & Concepts — Rose):** First-person conversational answers grounded selectively in `ContextVault.md` for behavioral/project questions (never fabricated), or clear practical engineering answers for CS/AI/DB theory.
  - **Option + 2 (Coding / DSA — Sky Blue):** Python 3 default, human-writable code, minimal targeted patches, Big-O complexity, and 3-bullet *Thought Out Loud* (ignores `ContextVault.md`).
  - **Option + 3 (System Design — Violet):** `Scope & Assumptions`, `<= 62`-char ASCII architecture + conversational *problem → solution* `STEP-BY-STEP FLOW`, and 5 trade-offs (2-word max headings).
* **Streamlined Control Hotkeys:**
  - `Option + S`: Start continuous 1-hour listening & capture page 1 (repeat while scrolling to stitch up to 4 JPEG pages without interrupting audio)
  - `Option + Return`: Solve with latest speech + rolling context + stitched pages while keeping listening live (`• 🎙️ Live` in footer)
  - `Option + Q`: Clean Quit Application (`exit(0)`)
  - `Option + Z`: Stealth HUD Visibility Toggle (`Alpha 0.0 <-> current opacity`)
  - `Option + -` / `=`: Adjust HUD Opacity in 20% steps (`20%`–`100%`)
  - `Option + [` / `]`: Scale HUD Window (`0.90x` / `1.10x`)
  - `Option + Down` / `Up`: Remote Scroll Down / Up inside HUD
  - `Option + Left` / `Right` (or `H/J/K/L/U/D`): Zero-focus HUD nudge; `Option + 5 / 6`: Snap Left / Right Edge
  - `Option + R`: Reset session (stops continuous listening, purges 1-hr transcript, audio, pages & history)
  - *Full Dead-Key Suppression:* Absorbs all unused `Option + Key` chords (including `Opt + A`, `4`, `7`, `8`, `O`) at the OS level to prevent character leaks (`å`, `¢`, `¶`, `•`, `ø`) while preserving native cursor navigation.

---

## Architecture Modules

* **`SpatialHUD.swift` (Unified Multimodal Interview & Assessment Engine)**: Single native daemon combining continuous 1-hour system audio listening (`10s` pre-roll, `whisper.cpp 1.9.6` + `large-v3-turbo-q5_0` Metal 4), multi-page `Option + S` capture & stitching (up to 4 resized JPEGs + Vision OCR), `Option + Return` SSE streaming via the hot-reloadable 8-model Gemini cascade (`~/.config/overlay/models.txt` + in-HUD `⟳ Update Models` button calling `scripts/update_models.py`), deterministic 3-mode switching (`Option + 1 / 2 / 3`) with mode-matched header/title/pill colors, Daylight full right-half zero-focus UI, and clean quit (`Option + Q`).
* **`gateway/`**: Enterprise observability data plane (FastAPI, `structlog` JSON + PII redaction, OpenTelemetry tracing, Prometheus metrics & alert rules, Grafana dashboard, `MOCK_GEMINI` fault simulator).
* **`controlplane/`**: Identity, RBAC, PostgreSQL/SQLAlchemy/Alembic migrations, Redis Lua token-bucket quotas, and SHA-256 hash-chained audit ledger.




