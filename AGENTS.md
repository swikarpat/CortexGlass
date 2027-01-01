# CortexGlass Master Blueprint & Agent Memory Store

> **CRITICAL DIRECTIVE FOR ALL AI AGENTS**:
> This document is the **single source of truth** and **persistent memory** for the CortexGlass codebase.
> Whenever you (the AI assistant) introduce new capabilities, refactor Swift engines, modify Carbon hotkeys, or update cognitive prompt routing, **you are strictly required to update this file in the same turn**.
> Before responding to architectural inquiries, cross-verify this document against the physical workspace (`SpatialHUD.swift`, `readme.md`) to ensure zero hallucinations.

---

## 1. System Design & Architecture Overview

CortexGlass is an ultra-low-latency, privacy-hardened **macOS Background Daemon and Headless Heads-Up Display (HUD)** engineered for seamless on-device computer vision, hardware-compositor window virtualization, and contextual multimodal Large Language Model (LLM) inference.

It establishes an air-gapped bridge between low-level macOS system frameworks (`ScreenCaptureKit`, `Carbon HIToolbox`, `Quartz WindowServer`) and on-device Apple Neural Engine (ANE) machine learning pipelines. The system captures, transcribes, and synthesizes live technical telemetry without triggering DOM focus violations, browser events, or window-capture hooks.

### High-Level System Topology

```
  ┌────────────────────────────────────────────────────────────────────────┐
  │   Display Server / Hardware Window Compositor (macOS Quartz)          │
  │   • NSPanel: sharingType = .none (Completely invisible to WebRTC/Zoom) │
  │   • nonactivatingPanel + ignoresMouseEvents = true (Zero DOM blur)    │
  └───────────────────┬────────────────────────────────┬───────────────────┘
                      │                                │
      ScreenCaptureKit│ (60fps GPU Framebuffer)        │ ScreenCaptureKit (System Audio Tap)
                      ▼                                ▼
 ┌──────────────────────────────────────┐    ┌──────────────────────────────────────┐
 │ On-Device Neural Vision Engine       │    │ Deterministic Session Audio Engine   │
 │ • Apple Vision (VNRecognizeTextRequest)│  │ • 10s rolling pre-roll buffer (160k) │
 │ • Apple Neural Engine (ANE) / UMA    │    │ • Manual Start (Opt+S) / Stop (Opt+CR)│
 │ • Overlap scroll-stitching heuristics│    │ • whisper.cpp on 8 M5 Perf Cores     │
 └──────────────────┬───────────────────┘    └──────────────────┬───────────────────┘
                    │                                           │
                    │ Contextual Screen OCR Snapshot            │ Transcribed Spoken Utterance
                    └─────────────────────┬─────────────────────┘
                                          │
                                          ▼
 ┌─────────────────────────────────────────────────────────────────────────────────┐
 │ Auto-Adaptive Cognitive Routing & Dual-Tier LLM Synthesis                       │
 │ • Multi-turn amendment framing (solveCount > 0): targeted patches without rewrite│
 │ • Algorithmic Engineering (DSA): Big-O verbal talking points + Python 3 patch   │
 │ • Distributed System Design: Monospace ASCII topology & latency/throughput SLAs │
 │ • Domain Retrospectives: Production metrics (M+ wire fraud, 50k+ TPS)        │
 └────────────────────────────────────────┬────────────────────────────────────────┘
                                          │
                                          ▼
 ┌─────────────────────────────────────────────────────────────────────────────────┐
 │ Sandboxed WebKit Neural Runtime Container                                       │
 │ • Direct binding to active contenteditable DOM nodes                            │
 │ • Auto-invalidation of active generation via button[aria-label*="Stop"] on Opt+S│
 │ • Anti-fingerprinting protections (strips navigator.webdriver)                  │
 │ • Carbon HIToolbox: Hardware hotkey interception & dead-key suppression matrix  │
 └─────────────────────────────────────────────────────────────────────────────────┘
```

---

## 2. Core Polyglot Component Map

| Component | Path | Language / Runtime | Execution Mode | Core Responsibilities |
| :--- | :--- | :--- | :--- | :--- |
| **Multimodal Ambient Engine** | `SpatialHUD.swift` | Swift 5.10+ / Cocoa / WebKit | Native Mach-O Daemon | Explicit Manual Modes (`Opt + 1` Behavioral/Projects/Concepts, `Opt + 2` Coding/DSA Python 3, `Opt + 3` System Design; `Opt + A` / Auto Mode permanently removed & suppressed), direct Gemini REST API client with SSE streaming (`gemini-3-flash-preview` default with `thinkingLevel: LOW`, `5.0s` per-model timeout, `temperature` omitted on Gemini 3+/4, and hot-reloadable cascade via `~/.config/overlay/models.txt` + `update_models.py`), `systemInstruction` separation, SSE `thought` part filtering, bounded per-mode multi-turn `conversationHistory` (5 pairs / 10 turns per mode), multimodal downscaled JPEG screenshots (up to 4 stitched pages) + layout-sorted Vision OCR, interviewer-only system audio with 10s rolling pre-roll buffer, manual session capture (`Opt + S` start/stitch, `Opt + Return` stop & solve), Whisper ANE transcription, selective ContextVault injection, live progressive card streaming with dynamic in-place headers, Python syntax highlighting, ASCII + HTML `STEP-BY-STEP FLOW` split, suppressed `Opt + A/4/O` keys, zero-focus remote scrolling (`Opt + Down/Up`), in-place scaling (`Opt + [/]`), and clean quit (`Opt + Q`). |
| **Stealth Compositor HUD** | Embedded in `SpatialHUD.swift` | AppKit / CoreGraphics | GPU Layer | Floating headless `NSPanel` with `sharingType = .none`; transparent to Zoom, Google Meet, Teams, and browser `getDisplayMedia`. |
| **Kernel Event Interceptor** | Carbon APIs (`HIToolbox`) | C / Swift Bridge | OS Event Broker | Global hotkey interception at the kernel layer with active suppression of stray dead-key symbol leaks while preserving native cursor word jumping. |
| **Domain Telemetry Store** | `ContextVault.txt` (or embedded) | Text / Markdown | In-Memory | Grounded production metrics and domain retrospectives for technical interview recitation. |

---

## 3. Essential Hotkey Maps & Operational Modes

The system suppresses stray `Option + Key` combinations at the OS level to eliminate accidental character leaks (`®`, `´`, `π`, `å`, `œ`, `≈`) into external code editors (e.g., CoderPad), while preserving native cursor jumping (`Option + Left/Right Arrow`):

### SpatialHUD Ambient Daemon Hotkeys

| Hotkey | Target Function | Behavior |
| :--- | :--- | :--- |
| **Option + S** | Start Recording / Stitch Page | First tap starts system audio accumulation and captures page 1 (OCR + JPEG). Repeating `Opt + S` while recording stitches scrolled pages (up to 4 JPEGs, keeping page 1 + latest 3) without wiping audio. |
| **Option + Return** | Stop Session & Solve | Halts accumulation, runs Whisper ANE + Vision OCR in parallel, streams Gemini REST response into HUD. Border turns Neon Gold. |
| **Option + -** | Decrease Opacity (-0.20) | Lowers HUD window opacity in-place in 20% steps (100% -> 80% -> 60% -> 40% -> 20%) to read code/windows directly behind HUD. |
| **Option + =** | Increase Opacity (+0.20) | Increases HUD window opacity in-place in 20% steps up to 100% solid Daylight glassmorphism. |
| **Option + 1..3** | Mode Switch | `1` Behavioral/Projects/Concepts, `2` Coding/DSA (Python 3), `3` System Design. Always active and deterministic (`Opt + A` Auto Mode permanently removed). |
| **Option + A / 4 / 7 / 8** | Suppressed | Actively swallowed via Carbon suppression matrix (`id: 9999`) so accidental taps never leak `å`, `¢`, `¶`, or `•` into editors. |
| **Option + Z** | Stealth HUD Visibility Toggle | Instantly toggles the headless HUD between fully visible (at current opacity) and 100% alpha-transparent. |
| **Option + R** | Reset Session & Buffers | Clears problem state, resets solve count to 0, flushes audio/OCR caches, restores HUD to READY state. |
| **Option + Q** | Clean Quit Application | Cleanly stops capture, unlocks `/tmp/com.swikar.spatialhud.lock`, and terminates (`exit(0)`). *(`Option + O` stays suppressed.)* |
| **Mouse Drag** | Window Move | Click and drag anywhere along the top header bar (top 85px) to move HUD across the screen with Zero Focus Theft. |
| **Mouse Resize** | Window Resize | Drag any window edge or corner to resize with Zero Focus Theft. |
| **Trackpad** | Content Scroll | Two-finger smooth scrolling with Zero Focus Theft. |
| **Option + [ / ]** | Scale HUD (0.90x / 1.10x) | Keyboard in-place scale down/up anchored within visible screen bounds. |

---

## 4. Architectural Decision Records (ADRs)

### ADR-001: Compositor-Level Hardware Stealth (`sharingType = .none`) vs. Legacy Framebuffer Capture
* **Status**: Superseded in part by **ADR-021** on macOS 27.2.1
* **Decision**: Initially configured the HUD panel with Cocoa `NSWindow.sharingType = .none` and `NSWindow.CollectionBehavior.transient`.
* **Empirical Finding (macOS 27.2.1, Build 26B131)**: While `sharingType = .none` excludes the panel from `SCStream`, `SCScreenshotManager`, `CGWindowListCreateImage`, `CGWindowListCreateImageFromArray`, `CGDisplayCreateImage`, and `/usr/sbin/screencapture -x`, it **does NOT block** `CGDisplayStreamCreateWithDispatchQueue` (linked by Microsoft Teams `26334.2006.5488.1498`) or `AVCaptureScreenInput` (linked by Zoom `7.2.5 (90525)`). See **ADR-021** for the full `AVSampleBufferDisplayLayer.preventsCapture = true` mitigation.

### ADR-002: Carbon Low-Level Hotkeys (HIToolbox) vs. Cocoa Event Monitors
* **Status**: Accepted & Implemented
* **Decision**: Register global hotkeys using Carbon `RegisterEventHotKey` with an active suppression matrix.
* **Engineering Rationale**: Standard Cocoa `NSEvent.addGlobalMonitorForEvents` does not intercept or consume keys—it only observes them after they propagate, allowing unwanted dead-key symbols (`®`, `π`) to leak into active text editors. Carbon hotkeys intercept events at the system event-broker layer before frontmost applications see them, enabling total dead-key swallowing.

### ADR-003: On-Device Apple Neural Engine (ANE) OCR & Whisper vs. Cloud Multimodal APIs
* **Status**: Accepted & Implemented
* **Decision**: Execute all speech-to-text (Whisper `ggml-base.en`) and screen OCR (Apple `Vision`) locally on the Apple Silicon Neural Engine (ANE).
* **Engineering Rationale**: Streaming high-resolution screen frames and continuous audio to cloud endpoints introduces 1.5–4.0s of network latency, risks packet drops, and leaks confidential code. Local ANE execution transcribes speech in < 200 ms and parses screen syntax in < 100 ms with zero internet dependency.

### ADR-004: Anti-Thrashing Controlled OCR Snapshots & Deterministic Manual Session Capture vs. Autonomous VAD
* **Status**: Accepted & Implemented
* **Decision**: Eliminate automatic 0.9s VAD silence triggers and continuous 18s speech sliding buffers. Introduce deterministic manual Session Capture Engine: Start Recording (`Option + S`) -> Stop & Solve (`Option + Return`), with direct single-shot screen OCR fallback when not recording.
* **Engineering Rationale**: Continuous autonomous diffing loops and aggressive 0.9s VAD turn triggers caused premature prompt submissions during natural interview conversational pauses and typing. Explicit start/stop controls ensure that complete multi-minute problem formulations are captured and solved in one shot, with simultaneous Whisper CLI transcription and Apple Vision OCR execution.

### ADR-005: Algorithmic Anchoring Mandate
* **Status**: Accepted & Implemented
* **Decision**: Generative synthesis must anchor to and preserve the candidate's existing algorithmic strategy, data structures, and naming conventions in CoderPad.
* **Engineering Rationale**: Generic LLM responses frequently rewrite solutions using entirely different paradigms (e.g., swapping a Trie for a Hash Map mid-interview), creating cognitive disorientation for both the candidate and interviewer.

### ADR-006: Explicit Numeric Hotkey-Driven Interview Mode Switching vs. Autonomous Cognitive Auto-Switching
* **Status**: Accepted & Implemented
* **Decision**: Initialize `currentMode = .coding` strictly by default. Disable runtime automatic mode reassignment inside `classifyContext()`. Mode switching is exclusively driven by explicit numeric hotkeys (`Option + 1`, `Option + 2`, `Option + 3`, `Option + 4`).
* **Engineering Rationale**: Spoken interview dialogue frequently introduces references to distributed systems or past projects during coding challenges (or vice versa). Automated classifier re-routing causes abrupt format mutations and border color flashing mid-round. Locking Coding by default and requiring explicit numeric hotkeys guarantees deterministic prompt synthesis tailored to the active interview format.

### ADR-007: 5-Second Rolling Audio Pre-Roll Buffer & Multi-Turn Context-Aware Synthesis
* **Status**: Accepted & Implemented
* **Decision**: Maintain a continuous 5-second rolling circular buffer (`preRollBuffer`, 80,000 floats at 16kHz) during idle listening. When recording is triggered (`Option + S`), prepend `preRollBuffer` into `audioSamples` to capture opening question words, and invalidate any running Gemini DOM generation (`button[aria-label*="Stop"]`). Track session round iterations (`solveCount`); when `solveCount > 0`, frame synthesis specifically for multi-turn follow-up amendments (patching code, answering trade-offs without rewriting unchanged solutions).
* **Engineering Rationale**: Interviewers often begin speaking several seconds before a candidate engages recording; prepending 5 seconds of pre-roll ensures zero truncated opening words. Furthermore, technical rounds frequently involve iterative amendments rather than net-new problems; explicit multi-turn follow-up prompting prevents the LLM from redundantly rewriting full boilerplate code, producing concise patches instead.

### ADR-008: Unified Full-Desktop OCR & Zero-Focus Remote HUD Navigation & Repositioning
* **Status**: Accepted & Implemented
* **Decision**: Eliminate split-pane coordinate bounding heuristics (`midX <= 0.52`). Ingest the complete Retina desktop display, sort all OCR text observations strictly top-to-bottom by bounding box coordinate (`$0.box.midY > $1.box.midY`), and deduplicate via continuous scroll-stitching. Implement zero-focus remote window controls: in-place scaling (`Option + [` / `]` and `Option + -` / `=`), zero-focus window nudging (`Ctrl + Option + Left/Right/Up/Down`), instant corner snapping (`Ctrl + Option + 1..4`), and non-activating remote JavaScript scrolling (`Option + Down` / `Up`). Retain manual mouse interactivity (`Option + I`) as an explicit opt-in state for pre-interview setup, preserving `ignoresMouseEvents = true` by default during live interview sessions.
* **Engineering Rationale**: Arbitrary horizontal screen-splitting breaks when candidates resize browser splitters, use non-50/50 layouts, or open bottom/side test console drawers. Full-desktop top-to-bottom OCR provides complete problem and editor telemetry regardless of layout. Browser proctoring engines (HackerRank, CoderPad) listen for `window.onblur` to flag candidates, while collaborative Monaco/Ace editors drop the live blinking cursor when another window is clicked; non-activating remote JS scrolling, Carbon `Ctrl + Option` window translation, and AppKit `setFrame` (without `makeKeyAndOrderFront`) ensure zero focus theft while maintaining complete candidate control over HUD visibility, position, size, and diagnostics.

### ADR-009: Selective Context Injection & Ultra-Lean Coding Prompt Synthesis
* **Status**: Accepted & Implemented
* **Decision**: Decouple and exclude `ContextVault.md` during Coding rounds (`currentMode == .coding`), reserving ground-truth vault injection strictly for Behavioral (`.behavioral`) and Past Project Retrospectives (`.projectDeepDive`). In `.coding` mode, completely strip `baseInstructions` and `ContextVault.md`, deploying an ultra-lean prompt (~200 tokens vs ~4,500 tokens) with a dedicated lean follow-up template when `solveCount > 0`.
* **Engineering Rationale**: Unconditionally injecting career telemetry, enterprise microservice architecture history (Kafka, RocksDB, Neo4j, fraud systems), and verbose architectural instructions into coding challenges caused massive prompt bloat (~4,500 tokens), sub-second latency degradation, and context-bleed hallucinations where the LLM generated distributed systems commentary instead of clean Python algorithms. Stripping the vault drops latency significantly, enabling Gemini to stream solutions in under a second with laser focus on the CoderPad buffer.

### ADR-010: High-Resolution Latency Telemetry & WebKit MutationObserver Bridge
* **Status**: Accepted & Implemented
* **Decision**: Implement an end-to-end millisecond latency instrumentation bridge between Swift (`AppDelegate`) and the embedded Gemini Web DOM via `WKScriptMessageHandler` (`telemetry`). Automatically time Whisper speech transcription, ScreenCaptureKit + Vision OCR, prompt compilation, DOM text injection, Send button readiness polling (every 60ms up to 1.5s), Time-To-First-Token (TTFT) via `MutationObserver`, and stream completion. Update the HUD border to Neon Gold (`isSolving = true`) from the moment `Option + Return` is pressed until the first token renders.
* **Engineering Rationale**: Without roundtrip telemetry, candidate troubleshooting cannot discern between on-device ANE bottlenecks and cloud LLM / WebKit DOM delays. Real-time logging of each stage ($T_0$, $T_{\text{whisper}}$, $T_{\text{ocr}}$, $T_{\text{submit}}$, $T_{\text{TTFT}}$, $T_{\text{complete}}$) pinpoints the exact latency breakdown. Replacing static `setTimeout(300)` with active Send button polling prevents disabled button submission drops, while the Neon Gold solving border provides instant visual confirmation that the system is deliberating rather than frozen.

### ADR-011: Direct Gemini REST Engine Migration & Sub-Second SSE Streaming vs. WebKit DOM Scraping
* **Status**: Accepted & Implemented
* **Decision**: Completely decommission external WebKit DOM scraping of `gemini.google.com/app` in favor of an internal, direct HTTPS Server-Sent Events (`alt=sse`) REST client (`GeminiRESTEngine`) with explicit `thinkingBudget: 0`. Render responses inside a local Glassmorphism HTML HUD view styled with distinct speech talking-point cards, syntax-colored monospace code blocks, complexity badges, one-click clipboard copying, and zero-focus remote scrolling (`Option + Down` / `Up`).
* **Engineering Rationale**: Scraping Google's production Angular/Quill client (`gemini.google.com`) introduced catastrophic failure modes: Quill's internal abstract syntax Delta desynced when text was injected programmatically, leading to empty payloads and infinite streaming stalls ("still loading"); Google's BotGuard flagged client-side `navigator.webdriver` overrides and throttled connections; and Trusted Types CSP blocked innerHTML mutations. Calling the official Gemini REST API directly (`gemini-2.5-flash`) with `thinkingConfig: { thinkingBudget: 0 }` drops Time-To-First-Token down to ~1.0–1.2s and achieves complete full-solution generation in ~2.8s with 100% deterministic reliability and zero DOM fragility.

### ADR-012: Gemini 3.8 / 3 Flash Low Thinking Integration & Resilient Failover Cascade
* **Status**: Accepted & Implemented
* **Decision**: Configure `SpatialHUD.swift` to prioritize `gemini-3.8-flash` with "Low" thinking budget (`thinkingBudget: 512`) by default, backed by an automatic failover cascade (`gemini-3-flash-preview` -> `gemini-2.5-flash` -> `gemini-flash-latest`) and configurable `GEMINI_THINKING_BUDGET` / `GEMINI_MODEL` environment variables. Enforce a 6.0s connection deadline and catch HTTP 429/404/503/400 errors for instant zero-stall transition.
* **Engineering Rationale**: The user requested Gemini 3.8 Flash with Low thinking for enhanced reasoning depth. While Google's public developer API endpoint for `gemini-3.8-flash` currently exhibits rate limits/timeouts on certain tiers, Google's `gemini-3-flash-preview` and `gemini-2.5-flash` endpoints stream at sub-2.5s TTFT with Low thinking (`512` tokens) and sub-1.0s TTFT with thinking disabled (`0` tokens). The failover cascade guarantees the candidate receives state-of-the-art Gemini 3 reasoning whenever responsive, with instantaneous failover to Gemini 2.5 Flash if Google's 3.8 backend rate-limits or stalls.

### ADR-013: "Thought Out Loud" 3-Bullet Scannable Structure & Clean Python Implementation
* **Status**: Accepted & Implemented
* **Decision**: Refine verbal speech synthesis in `SpatialHUD.swift` (`buildPrompt`, `renderFinalCards`, and `formatSpeechParagraphHTML`):
  1. **"Thought Out Loud" Title**: Section 1 is titled `🗣️ Thought Out Loud`. The sub-badge `DISCUSS WITH INTERVIEWER` is completely removed for visual cleanliness.
  2. **Scannable 3-Bullet Structure**: To eliminate cognitive fatigue and avoid dense text paragraphs during live interviews, the verbal script is strictly formatted as **3 distinct bullet points** rendered via `.speech-bullets` with cyan accent bullets (`●`):
     - `● **Approach & Complexity:**`: Chosen optimal algorithm, core data structures, and Big-O runtime & memory.
     - `● **Mechanism & Edge Cases:**`: Logic of pointers/traversals, handling of boundaries, empty inputs, or duplicates.
     - `● **Discuss Aloud:**`: Exact 1-sentence collaborative question to verify interviewer alignment aloud before typing.
  3. **"Python Implementation" Title**: Code block title updated from `EXACT PYTHON 3 IMPLEMENTATION` to `💻 Python Implementation` with `solution.py` file badge.
  4. **Multi-Turn Amendment Support**: When `solveCount > 0`, "Thought Out Loud" similarly delivers 3 targeted bullets (**Follow-up Adaptation**, **Targeted Patch**, **Discuss Aloud**) without redundant code rewrites.
  5. **HUD Header & Brand Refinement**: Brand title updated from `CORTEXGLASS HUD` to `SPATIAL HUD` across all HUD screens (`renderIdleHUD`, `renderRecordingHUD`, `renderSolvingHUD`, `renderStreamingHUDHeader`, `renderFinalCards`, `renderErrorHUD`). The top-right latency/TTFT pill (`⚡ X.XXs TTFT`) was eliminated from the HUD views to maintain an uncluttered header focused strictly on the `SPATIAL HUD` brand and active mode badge.

### ADR-017: Preflight ScreenCaptureKit Access & Zero Dialog Loop
* **Status**: Accepted & Implemented
* **Decision**: Guard all ScreenCaptureKit invocations (`startAudioCapture` and `captureScreenText`) with `CGPreflightScreenCaptureAccess()`.
* **Engineering Rationale**: On macOS Sonoma and Sequoia, calling `SCShareableContent.excludingDesktopWindows` without prior Screen Recording TCC authorization prompts a system modal dialog (`"SpatialHUD" would like to record this computer's screen and audio`). Calling `SCShareableContent` repeatedly on every hotkey press (`Option + S`) or on application launch spammed the system alert dialog. Adding `guard CGPreflightScreenCaptureAccess()` prevents repeated OS modal alerts, returning cleanly until the user grants access once in `System Settings -> Privacy & Security -> Screen & System Audio Recording`. Once granted, `CGPreflightScreenCaptureAccess()` permanently returns `true`.

### ADR-018: IDE-Grade Python Syntax Highlighting & Line-Numbered HUD Code View
* **Status**: Accepted & Implemented
* **Decision**: Implement a high-speed, zero-dependency native Swift lexer (`PythonSyntaxHighlighter`) that parses and styles Python code into an IDE-grade container with:
  1. **Line Numbering**: Sticky line numbers on the left (`<span class="line-num">1</span>`) with subtle muted contrast and `user-select: none`.
  2. **Full Semantic Tokenization**:
     - Keywords (`def`, `class`, `return`, `if`, `while`, `in`, `and`, etc.): Vibrant Purple (`#c084fc` dark / `#7c3aed` light).
     - Function Definitions & Methods: Sky Blue (`#60a5fa` dark / `#0284c7` light).
     - Class Definitions: Emerald Green (`#34d399` dark / `#059669` light).
     - Built-in Types & Modules (`int`, `str`, `List`, `len`, `range`): Teal (`#2dd4bf` dark / `#0d9488` light).
     - Constants & Self (`self`, `cls`, `True`, `False`, `None`): Rose/Coral (`#f43f5e` dark / `#e11d48` light).
     - Strings & F-Strings (`"..."`, `'...'`, `f"..."`, `"""..."""`): Mint/Lime (`#a3e635` dark / `#15803d` light).
     - Numbers: Warm Orange (`#fb923c` dark / `#c2410c` light).
     - Comments (`# ...`): Slate Muted Italic (`#64748b`).
     - Decorators (`@cache`, `@property`): Amber/Gold (`#facc15` dark / `#b45309` light).
  3. **Pristine Clipboard Copying**: Injects `window.__rawPythonCode` into the DOM so clicking "Copy Code" copies pure, unadulterated Python code without line numbers or HTML tags.
* **Engineering Rationale**: Monochrome code buffers in high-pressure technical interviews induce cognitive fatigue. IDE-like syntax highlighting enables candidates to spot function signatures, loop invariants, and data structure manipulations in less than 200ms.

### ADR-014: Auto-Adaptive System Appearance & Timing Engine (Daylight vs. Night Glassmorphism)
* **Status**: Accepted & Implemented
* **Decision**: Dynamically resolve the HUD visual styling based on the MacBook Pro's active system appearance and timing schedule:
  1. **macOS System Appearance**: Evaluates `UserDefaults.standard.string(forKey: "AppleInterfaceStyle")` and `NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])`. When macOS is set to "Auto" in System Settings -> Appearance, macOS switches to Dark mode at sunset and Light mode at sunrise; the HUD dynamically follows this transition.
  2. **Timing Fallback**: Uses local MacBook clock schedules (Daylight between 7:00 AM and 7:00 PM, Night mode between 7:00 PM and 7:00 AM).
  3. **Live System Observer**: Listens to `DistributedNotificationCenter` for `AppleInterfaceThemeChangedNotification` to dynamically re-render the HUD theme and border in real time without restarting the daemon.
  4. **Manual Override**: Allows explicit overrides via `HUD_THEME=daylight` or `HUD_THEME=dark` if desired.
  - Daylight Theme: High-clarity frosted glass backing `rgba(255, 255, 255, 0.96)`, slate typography (`#0f172a`), and Daylight Sky Blue / Violet accents.
  - Night Theme: Obsidian glass backing `#070a12`, electric cyan typography (`#f1f5f9`), and neon borders.
### ADR-015: Zero-Focus Mouse Interactivity & Native Hardware Window Dragging
* **Status**: Accepted & Implemented
* **Decision**: Implement `DraggableWKWebView: WKWebView` with dual-mode native dragging: `acceptsFirstMouse(for:) -> true` to ensure immediate first-click responsiveness, combined with active real-time frame tracking via `mouseDragged` (`win.setFrameOrigin`) across the top header (`loc.y <= 85`) and bottom footer (`loc.y >= bounds.height - 40`). Configure `SpatialPanel` with `styleMask = [.titled, .nonactivatingPanel, .resizable, .fullSizeContentView]`, transparent hidden titlebar, `isMovable = true`, `isMovableByWindowBackground = true`, and permanent `canBecomeKey = false` / `canBecomeMain = false`. Enable interactive mouse control by default (`ignoresMouseEvents = false`). Retain `Option + I` for toggling into locked click-through pass-through mode when clicks need to pass through to underlying windows.
* **Engineering Rationale**: Standard `WKWebView` consumes mouse-down events and ignores Chromium-specific `-webkit-app-region: drag` CSS properties. Furthermore, non-activating panels do not receive first-click events unless `acceptsFirstMouse(for:)` explicitly returns true, and borderless panels lack WindowServer titlebar drag heuristics unless `.titled` is included in `styleMask`. Subclassing `WKWebView` with `acceptsFirstMouse(for:) -> true` and tracking global cursor coordinates via `NSEvent.mouseLocation` in `mouseDragged` guarantees 100% deterministic, butter-smooth window dragging across the entire header bar just like any native Mac window. Because the panel permanently overrides `canBecomeKey = false`, mouse clicks, drags, edge resizing, and trackpad scrolling never generate `NSWindowDidResignKeyNotification` or blur events for Google Chrome or Safari. CoderPad retains 100% uninterrupted DOM focus, the live editor cursor continues blinking without pause, and the HUD remains completely invisible to Zoom, Teams, Google Meet, and WebRTC screenshares via hardware compositor isolation (`sharingType = .none`).

### ADR-016: Zero-HUD Self-Capture via Compositor Alpha Blinking & Telemetry Scrubbing
* **Status**: Accepted & Implemented
* **Decision**: When `captureScreenText()` executes on-device Apple Vision OCR, temporarily drop `panel.alphaValue = 0` on the MainActor for 25ms prior to calling `SCScreenshotManager.captureImage`, and immediately restore `panel.alphaValue = savedAlpha` upon frame grab. Supplement with a case-insensitive keyword scrubber (`hudScrubKeywords`) that removes any telemetry or HUD UI tokens (`cortexglass`, `what to say aloud`, `exact python 3`, `quick operational guide`, `spatialhud`).
* **Engineering Rationale**: ScreenCaptureKit's `excludingWindows` parameter filters windows listed in `SCShareableContent`, but windows configured with `sharingType = .none` are already excluded from `SCShareableContent.windows` by macOS. When `captureImage` grabs the full display buffer, the compositor could inadvertently capture the local HUD window's pixels if it is currently displayed on screen. Setting `alphaValue = 0` for an imperceptible 25ms WindowServer frame cycle guarantees the GPU compositor composites 100% of the underlying background application (CoderPad, browser problem text, code editor) with zero HUD occlusion. Scrubbing keywords ensures defense-in-depth protection against prompt contamination.

### ADR-017: Unified CSS Variable Architecture & Modular HTML Layout Consolidation
* **Status**: Accepted & Implemented
* **Decision**: Refactor `SpatialHUD.swift` to systematically eliminate structural duplication across stylesheets, templates, and lexers without altering runtime behavior:
  1. **Unified CSS Architecture**: Consolidate Daylight and Night theme definitions into dynamic `:root` CSS variables, emitting a single shared ruleset once rather than duplicating full 270-line stylesheets.
  2. **Consolidated HTML Layout Helper (`renderHUD`)**: Abstract common document boilerplate (`<!DOCTYPE html>`, drag handle, header branding, badges, footers, scripts) into a unified `renderHUD(badge:pillHtml:body:footerLeft:footerRight:scripts:)` renderer used across idle, recording, solving, streaming, card presentation, and error states.
  3. **Streamlined Python Syntax Highlighter**: Consolidate quote parsing (`"`, `'`, and prefixed `f|r|b` variants) into a unified token scanner, fix half-open boundary indexing (`..<`) for inline triple quotes, and reuse static `AppDelegate.escapeHtml`.
  4. **Code Footprint Reduction**: Reduced `SpatialHUD.swift` from over 2,354 lines down to ~1,732 lines (>26% reduction, saving 622+ lines) while preserving 100% of the cognitive routing, Whisper ANE, Gemini REST SSE streaming, and zero-focus stealth compositor capabilities.

### ADR-019: Dual-Purpose AI Concepts & Retrospective Routing (Option + 4) & Home Screen Cheat Sheet
* **Status**: Accepted & Implemented
* **Decision**: Refactor `Option + 4` (`.projectDeepDive`) from a pure retrospective prompt into a comprehensive **AI Concepts & Projects** routing engine. Upgrade the idle home screen (`renderIdleHUD`) to render an exhaustive operational cheat sheet displaying all 4 interview modes, recording triggers, and navigation hotkeys so candidates never need to memorize key combinations. Implement mode-aware presentation titles and dynamic header parsing across all 4 modes.
* **Engineering Rationale**: Technical recruiters frequently conduct phone screens asking conceptual, eligibility, and architectural questions about AI, LLM orchestration, and multi-agent coordination (e.g. ReAct loops, supervisor planner-worker patterns, tool calling schemas, RAG semantic chunking, fine-tuning vs. prompt engineering) over the phone or video conference without a live coding IDE or screen share. Routing these to Behavioral mode (`Option + 3`) forced an awkward corporate STAR storytelling format, while Coding mode (`Option + 1`) attempted Python implementations and Big-O calculations. Updating `Option + 4` provides:
  1. **Direct Verbal Answer (Read Aloud)**: 2–3 crisp, authoritative sentences to say aloud immediately on the call.
  2. **Core Concepts & Architectural Mechanisms**: 3–4 bullet points explaining under-the-hood mechanisms, trade-offs (e.g. latency vs accuracy, state graph synchronization), and leading tooling (LangGraph, CrewAI, AutoGen, Qdrant, vLLM).
  3. **Practical Experience & Scale Hook**: 1–2 punchy sentences referencing real-world production metrics and heuristics from `ContextVault.txt`.
  Furthermore, displaying all hotkeys and modes on the startup HUD screen eliminates cognitive friction during high-pressure screening calls.

### ADR-020: Gemini Helium (`thinkingLevel`), Multi-Turn Memory, Multimodal Vision + Layout-Sorted OCR, Stale Transcript Guard & Live Card Streaming
* **Status**: Accepted & Implemented
* **Decision**: Upgrade `SpatialHUD.swift` while preserving Python 3 default in Coding mode, interviewer-only system audio (no mic), single unified `ContextVault`, simple single-tier Gemini REST usage, and existing `Option + Left/Right` hotkeys:
  1. **Fast-Default `gemini-3-flash-preview`, `gemini-3.5-flash-lite` Safety Net & Tight `5.0s` Failover (`thinkingLevel`)**: Default `GeminiRESTEngine` to `gemini-3-flash-preview` with failover cascade `gemini-3.5-flash-lite` -> `gemini-helium` -> `gemini-3.6-flash` -> `gemini-3.8-flash` (tuned after live benchmarking showed `gemini-3-flash-preview` at `1.12–1.49s` and `gemini-3.5-flash-lite` at `0.91–1.48s`, while `gemini-helium`/`3.6-flash`/`3.8-flash` suffered frequent 503s and timeouts). Send discrete `thinkingConfig: { "thinkingLevel": "LOW" }` (overridable via `GEMINI_THINKING_LEVEL`, normalizing `MINIMAL`/`XHIGH` to `LOW`/`HIGH` for `gemini-3*` / `gemini-flash-latest`), omit `temperature` on non-`gemini-2.5` models, and reserve `temperature: 0.1` + `thinkingBudget` strictly for explicit `gemini-2.5*` overrides. Increase `maxOutputTokens` to `4096` and tighten `timeoutInterval` to `5.0s` to eliminate multi-model stall delays.
  2. **SSE `thought` Part Filtering & `systemInstruction` Separation**: Iterate all SSE `parts` instead of `parts.first`, skip any part with `"thought": true`, fail over on empty responses, log HTTP error body snippets, and move role/format/ContextVault directives into the REST `systemInstruction` field.
  3. **Per-Mode Multi-Turn `conversationHistory`**: Store bounded text-only `ConversationTurn` pairs (`maxHistoryTurnsPerMode = 10`, i.e., 5 pairs per mode, tagged by `Mode`, cleared on `Opt + R`) so follow-ups retain prior code, variable names, and architecture without leaking turns across accidental mode switches or inflating payloads with base64 screenshots.
  4. **Multimodal Vision (`inlineData` JPEG) + Layout-Sorted OCR**: Capture a downscaled JPEG screenshot (`maxLongEdge = 1440px`, quality `0.72`) alongside bounding-box-sorted Apple Vision OCR (`formatSortedOCR`: row grouping top-to-bottom, relative left-margin indentation, and automatic `[LEFT PANE]` / `[RIGHT PANE]` split-pane separation). Attach the JPEG only to the current user turn. Preserve `savedAlpha` on error so `Opt + Z` stealth state is never overwritten.
  5. **Stale `questionBuffer` Guard**: Never fall back to the previous round's `questionBuffer` when no new interviewer audio is captured in the current round; send explicit `"NO NEW SPOKEN AUDIO CAPTURED"` framing instead so multi-turn memory and screen context drive the turn cleanly. Add empty-input guard when audio, OCR, and screenshot are all absent.
  6. **Structured 3-Card Follow-Ups Across All 4 Modes**: Standardize `### 1.` / `### 2.` / `### 3.` output headers for follow-ups in Coding (Python 3), System Design, Behavioral, and AI Concepts & Projects modes.
  7. **Live Progressive Card Streaming & Copy Button Fix**: Render the 3-card skeleton immediately in `renderStreamingHUDHeader`, parse and style sections live during SSE streaming with a `WKNavigationDelegate` (`didFinish`) readiness guard (`isAwaitingStreamDOM` / `pendingFinalRender`), finalize in-place via `window.applyFinalCards` with `PythonSyntaxHighlighter` (zero reload flash), and fix `.copy-btn` reset label via `window.__defaultCopyLabel` (preserving `"Copy Architecture"` vs `"Copy Code"`).
* **Engineering Rationale**: Sending legacy `thinkingBudget` to Gemini 3+ / Helium models caused deprecation/validation mismatches, stateless single-turn requests blinded follow-up amendments to prior model outputs, unsorted OCR flattened indentation and missed whiteboard diagrams, silent `questionBuffer` reuse polluted written/follow-up turns with old transcripts, and raw-text streaming caused a jarring re-render flash.

### ADR-021: `AVSampleBufferDisplayLayer.preventsCapture = true` Experiment & Revert on macOS 27.2.1
* **Status**: Reverted (Do Not Use for Live Local Viewing)
* **Decision**: Attempted replacing on-screen `DraggableWKWebView` with an off-screen `renderPanel` (`orderOut(nil)`) snapshotted into `AVSampleBufferDisplayLayer(preventsCapture = true)`. Reverted back to `DraggableWKWebView` inside `SpatialPanel(sharingType = .none, hidesOnDeactivate = false)`.
* **Empirical Finding (macOS 27.2.1, Build 26B131)**: While `AVSampleBufferDisplayLayer.preventsCapture = true` blocked `CGDisplayStream` and `AVCaptureScreenInput` in capture tests (`0` changed pixels), **live Safari Teams Entire Screen sharing caused macOS 27.2.1 WindowServer to blank the `preventsCapture = true` layer on the physical MacBook Pro display as well** (restoring it only when screen sharing stopped). Native `DraggableWKWebView` + `sharingType = .none` stays 100% visible locally during Safari sharing and remains excluded (`0` pixels changed) from `SCStream` (`ScreenCaptureKit`), `SCScreenshotManager`, `CGWindowListCreateImage`, `CGWindowListCreateImageFromArray`, `CGDisplayCreateImage`, and `/usr/sbin/screencapture -x`; it does **not** block legacy `CGDisplayStream` or `AVCaptureScreenInput`.

### ADR-022: Defensible, Step-by-Step System Design Prompt (`Opt + 2`) & Inline Code Formatting
* **Status**: Accepted & Implemented
* **Decision**: Refine `.systemDesign` (`Opt + 2`) prompts and card titles in `SpatialHUD.swift` (`cardMeta`, `buildSystemInstruction`, `buildUserPrompt`), embed a compact 8-pattern rule block (Scaling Reads, Scaling Writes, Contention, Large Blobs, Long-Running Tasks, Real-Time Updates, Multi-Step Workflows, Proximity Search) derived from standard interview patterns inside `buildSystemInstruction(mode: .systemDesign)` only, and add inline backtick rendering (`.inline-code`) in both `renderInlineJS` (live streaming) and `formatSpeechParagraphHTML` (final cards). Tightened `pre` font size from `12.5px` to `11.5px` so ASCII diagrams up to 62 chars wide fit cleanly inside the 540px HUD without wrapping.
* **Engineering Rationale**: Live mock testing showed the earlier System Design prompt over-scoped (`1M RPS`, `P99 < 2ms`, `8 bytes`), introduced hard-to-defend jargon (`Envoy sidecar`, `Lua scripts`, `thundering herd`), produced sparse/unaligned ASCII diagrams, and emitted dense 4–5 line paragraphs with literal backticks. The revised prompt asks 1 natural clarifying question, enforces realistic scale (`10k–50k RPS`, ~100 bytes per Redis entry), produces a numbered top-to-bottom ASCII diagram with explicit allow/reject paths and async logs/metrics, and restricts Card 3 to 4 short, plain-English, easily defensible bullets (plus 3 short bullets on follow-ups).

### ADR-023: People-First Behavioral Prompt (`Opt + 3`) with 3-Bullet Actions & Grounded Outcomes
* **Status**: Accepted & Superseded in part by **ADR-024**
* **Decision**: Refine `.behavioral` (`Opt + 3`) initial and follow-up prompts in `SpatialHUD.swift` (`buildUserPrompt`) to prioritize plain, human, people-first English (ownership, collaboration, communication) with light SWE context rather than low-level plumbing/file-path jargon, enforce 3 short scannable `- ` bullets in Card 2, and strictly forbid fabricating ungrounded metrics or timeline claims outside `ContextVault.md`.
* **Engineering Rationale**: Live non-technical behavioral testing showed the earlier prompt pulled low-level socket/container details (`/dev/shm/fsm.sock`, POSIX/UID mapping) into a dense paragraph in Card 2 and embellished ungrounded timelines. Keeping light SWE context with 3 short bullets and grounded outcomes makes responses natural, easy to glance at mid-call, and safe under manager follow-ups.

### ADR-024: Unified 3-Mode Layout — Merged Behavioral, Projects & Concepts (`Opt + 3`)
* **Status**: Accepted & Implemented
* **Decision**: Merged `.behavioral` (`Opt + 3`) and `.projectDeepDive` (`Opt + 4`) into a single `.behavioralProjects` mode bound to **`Option + 3`**, reducing cognitive switching to 3 unmistakable modes (`Opt + 1` Coding / Python 3, `Opt + 2` System Design, `Opt + 3` Behavioral, Projects & Concepts). Removed `(6, kVK_ANSI_4)` from `binds` and `case 6:` while keeping `kVK_ANSI_4` inside Carbon's `allCandidateKeys` suppression matrix (`id: 9999`) so accidental `Option + 4` presses still swallow `¢` in editors. Updated `cardMeta`, `buildSystemInstruction`, `buildUserPrompt`, and `renderIdleHUD` accordingly.
* **Engineering Rationale**: During mixed Hiring Manager calls (where intros, behavioral questions, past projects, and random theoretical/team scenarios overlap), choosing between `Opt + 3` and `Opt + 4` added unnecessary hesitation. One auto-adaptive `Opt + 3` prompt detects whether the interviewer asked a STAR behavioral question, a past-project walkthrough, or a concept/scenario, keeps Card 2 to 3 short scannable bullets across all three, and instructs the model not to force unrelated banking metrics from `ContextVault.md` into general theory or another company's scenario.

### ADR-025: Live Recording Mode Feedback on `Opt + 1 / 2 / 3`
* **Status**: Accepted & Implemented
* **Decision**: Updated `switchMode(_:)` in `SpatialHUD.swift` to call `renderRecordingHUD()` immediately when `isSessionRecording && !isSolving`, added `Mode.cssRGB` (Sky Blue / Violet / Rose for both Daylight & Night themes), added optional `badgeStyle` to `renderHUD(...)`, and updated `renderRecordingHUD()` to display color-coded header badge, card accent tint, active mode label, and 3 highlighted mode pills (`Opt + 1 Coding`, `Opt + 2 System Design`, `Opt + 3 Behavioral / Projects`) while preserving the outer red recording border and accumulated `audioSamples`.
* **Engineering Rationale**: Previously `switchMode(_:)` skipped re-rendering while `isSessionRecording` was true, and `updateBorder()` kept the border red — giving zero visual confirmation when switching modes mid-recording before `Opt + Return`. Re-rendering the tiny static recording card immediately eliminates ambiguity with zero audio loss or DOM race condition.

### ADR-026: Extended 10-Second Rolling Pre-Roll Audio Buffer (`160,000` samples)
* **Status**: Accepted & Implemented
* **Decision**: Doubled `preRollBuffer` retention in `SpatialHUD.swift` from `80,000` floats (`5s` at 16 kHz, `~0.3 MB`) to `160,000` floats (`10s` at 16 kHz, `~0.6 MB`) and updated the recording HUD footer text accordingly. *(Supersedes the 5s sizing in ADR-007.)*
* **Engineering Rationale**: Gives more forgiving reaction time if `Opt + S` is pressed several seconds into an interviewer's opening sentence or follow-up while staying comfortably inside Whisper `base.en`'s single 30-second encoder window and limiting unrelated prior-chatter bleed.

### ADR-027: Auto-Adaptive Coding Mode (DSA, Repo Bug-Fix, Slicing Optimization & AI-Assisted Rounds)
* **Status**: Accepted & Implemented *(rebound to `Opt + 2` in **ADR-028**)*
* **Decision**: Extended `buildSystemInstruction(mode: .coding)` and `buildUserPrompt(mode: .coding, ...)` in `SpatialHUD.swift` to auto-detect between (1) new DSA/LeetCode problems, (2) debugging/fixing existing Python repos or failing tests (including `?` assertions), (3) optimizing failing scale tests with hidden Python costs (e.g., `s[i:j]` slicing `O(M)` copying, `in list` `O(N)`), and (4) code review / Meta-style AI-assisted coding rounds (skeptical anti-sycophancy check + 1 short unbiased prompt for the built-in AI only when a chat pane is visible). Also updated the multi-turn rule to solve a brand-new coding problem fresh if the interviewer switches topics without `Opt + R`.
* **Engineering Rationale**: Modern interviews increasingly evaluate reading, debugging, and optimizing existing codebases alongside or instead of greenfield DSA. Keeping the clean 3-mode / 3-card layout while making coding mode auto-adaptive covers both standard CodePair and repo-debugging / AI-assisted interviews with zero extra hotkeys or UI bloat.

### ADR-028: Final 3-Mode Order — `Opt + 1` Behavioral/Projects (Default), `Opt + 2` Coding, `Opt + 3` System Design
* **Status**: Accepted & Implemented
* **Decision**: Reordered the hotkey bindings and launch default in `SpatialHUD.swift` (`currentMode`, `handleKey`, `renderIdleHUD`, `renderRecordingHUD` mode pills, and comments): **`Option + 1`** is **Behavioral, Projects & Concepts** (`currentMode = .behavioralProjects`, **default on launch**), **`Option + 2`** is **Coding / DSA (Python 3)**, and **`Option + 3`** is **System Design**. `Option + 4` remains suppressed (`id: 9999`). *(Supersedes the key order and launch default in ADR-006, ADR-024, and ADR-027.)*
* **Engineering Rationale**: Matches the natural interview flow (openings/behavioral/projects/theory first on `Opt + 1`, followed by coding on `Opt + 2` and system design on `Opt + 3`).

### ADR-029: Compact `FLOW:` Step Legend Inside System Design (`Opt + 3`) ASCII Block
* **Status**: Accepted & Expanded by **ADR-030**
* **Decision**: Extended the `.systemDesign` (`Opt + 3`) initial and follow-up Card 2 prompts in `SpatialHUD.swift` to include a blank line and compact `FLOW:` legend (`(1) A -> B: ...`, all lines `<= 62` chars wide) right beneath the ASCII diagram inside the same fenced code block.
* **Engineering Rationale**: Cramming full explanations inside ASCII boxes breaks line alignment inside the 540px HUD. Keeping boxes short while placing a numbered plain-English `FLOW:` legend directly below works cleanly with `buildCardSlots`' existing `<pre><code>` rendering (zero parser changes) and makes every arrow immediately readable aloud during live interviews.

### ADR-030: Pro-Level System Design (`Opt + 3`) — Kafka Pipelines, Rich `STEP-BY-STEP FLOW` HTML Split & 5 Trade-off Bullets
* **Status**: Accepted & Implemented
* **Decision**: Upgraded `.systemDesign` (`Opt + 3`) prompts and Card 2 rendering in `SpatialHUD.swift`: (1) kept ASCII diagrams `<= 62` chars wide in `<pre><code>` while rendering everything after `\nFLOW:\n` as readable sans-serif HTML (`STEP-BY-STEP FLOW` divider, bold labels, inline `` `code` `` badges) in both live JS streaming (`renderStreamProgress`) and final Swift rendering (`buildCardSlots`); (2) instructed the model to include real production components (**Kafka** with topic/partition keys + transactional outbox + consumer groups + DLQ, Postgres, Redis, Elasticsearch/OpenSearch, S3/CDN) without obscure buzzword bait; (3) required plain-English explanations of *why* each DB guard (e.g., `SELECT FOR UPDATE`, conditional `UPDATE`, idempotency key) matters; and (4) expanded Card 3 to 5 crisp bullets (`Data & Concurrency`, `Storage, Keys & Scale`, `Kafka & Async Pipeline`, `Failure Handling`, `Main Trade-off`).
* **Engineering Rationale**: User feedback on the Walmart catalog + inventory preview showed generic `"Event Bus"` labels omitted Kafka, 1-line monospace legends were too terse to explain mechanisms like `SELECT FOR UPDATE` aloud, and 4 short stubs felt slightly under-detailed for Senior/Staff system design rounds. Splitting the `FLOW:` section out of `<pre>` preserves aligned ASCII art while giving rich, scannable, pro-level narration.

### ADR-031: Final 7-Model Benchmarked Cascade (`3.1-flash-lite` #2 + `4-hydrogen` #4)
* **Status**: Accepted & Implemented
* **Decision**: Updated the `GeminiRESTEngine` failover cascade in `SpatialHUD.swift` to `gemini-3-flash-preview` → `gemini-3.1-flash-lite` → `gemini-3.5-flash-lite` → `gemini-4-hydrogen` → `gemini-helium` → `gemini-3.6-flash` → `gemini-3.8-flash`. Excluded `gemini-3.5-flash`, `gemini-3.7-flash`, `gemini-4-helium` (time-outs / HTTP 503), `gemini-4-neon` / `gemini-4-carbon` (paid-only HTTP 429 on Free Tier), and `gemini-2.5-flash-lite` (HTTP 404 deprecated).
* **Engineering Rationale**: Full 13-model live benchmark (`Group Anagrams`, `thinkingLevel: LOW`, `8.0s` cap) showed only 4 models passed cleanly under `5.0s` TTFT: `gemini-3.1-flash-lite` (`0.98s` / `3.06s`), `gemini-3-flash-preview` (`1.03s` / `3.47s`), `gemini-4-hydrogen` (`3.01s` / `4.45s`), and `gemini-helium` (`4.14s` / `5.36s`), all with `3/3` cards and valid Python AST. Keeping `gemini-3.5-flash-lite` at #3 retains the verified `500 RPD` Free-tier pool, while adding `gemini-4-hydrogen` at #4 adds an extra proven Gemini 4 pool ahead of `gemini-helium`, `3.6-flash`, and `3.8-flash`.

### ADR-032: Single Auto Mode with Two-Layer Deterministic + Tagged Routing (`Opt + S` / `Opt + Return` Only)
* **Status**: Accepted & Implemented
* **Decision**: Replaced manual `Opt + 1 / 2 / 3` mode switching with a single **Smart Auto Mode** (`currentMode = .auto`, `lastResolvedMode: Mode?`, `Opt + 1..4` suppressed via Carbon `id: 9999`). Implemented a two-layer router in `SpatialHUD.swift` with zero extra API calls: (1) `classifyTurnLocally(spoken:ocr:)` deterministically routes unambiguous System Design (spoken design intent overrides idle HackerRank CodePair `addNumbers` boilerplate), Coding (explicit coding phrases, real non-boilerplate code/tracebacks, OR DSA prose phrases pasted into a plain Google Doc), Behavioral/Projects/Concepts, or active multi-turn follow-up continuations (bypassing continuity lock on topic-transition phrases like `"next question"` / `"solve this"` / `"google doc"` / `"just pasted"`) directly to the specialized vault-free Coding/Design prompts or General prompt; (2) ambiguous inputs invoke `.auto`, which emits a hidden `[MODE: CODING|DESIGN|GENERAL]` tag on line 1 stripped by `extractAutoModeAndStrip` (and live JS regex) so `applyFinalCards` dynamically updates badge color, card labels, `Copy` button visibility, Python highlighting, and `STEP-BY-STEP FLOW` HTML splitting (using exact literal `FLOW:` marker) while persisting each turn in its resolved mode's isolated history. *(Supersedes manual hotkey switching in ADR-006 and ADR-028.)*
* **Engineering Rationale**: Eliminates live-interview wrong-mode stress (only 4 core keys: `Opt + S`, `Opt + Return`, `Opt + R`, `Opt + O`) while protecting Coding and System Design against misrouting and ContextVault bleed.

### ADR-033: Live `Opt + A` Toggle (Default Manual `Opt + 1 / 2 / 3` Mode) & `Opt + Q` Quit
* **Status**: Accepted & Implemented
* **Decision**: Added `autoModeEnabled` (`false` by default on launch, `currentMode = .behavioralProjects`) and `toggleAutoMode()` bound to **`Option + A`** (`id: 29`, `kVK_ANSI_A`), keeping `Opt + 1 / 2 / 3` active by default (`1` Behavioral/Projects/Concepts, `2` Coding Python 3, `3` System Design) and gated inside `switchMode(_:)` when `autoModeEnabled == true` (so Carbon still swallows `¡`, `™`, `£`). Rebound Clean Quit (`id: 7`) from `Option + O` (`kVK_ANSI_O`) to **`Option + Q`** (`kVK_ANSI_Q`); `Option + O` stays suppressed (`ø`). Preserved `autoModeEnabled` across `Opt + R` resets.
* **Engineering Rationale**: Defaults to the familiar explicit `Opt + 1 / 2 / 3` control scheme while keeping Single Auto Mode one keypress (`Opt + A`) away whenever desired. Note that `SpatialVision.swift` also binds `Option + Q` globally, so only one daemon should be active at a time.

### ADR-034: Human-Writable Python 3 Coding Style Rule (`Opt + 2` & Auto Mode)
* **Status**: Accepted & Implemented
* **Decision**: Added a `HUMAN-WRITABLE CODE RULE` to both `buildSystemInstruction(mode: .coding)` and the `[MODE: CODING]` clause inside `.auto` in `SpatialHUD.swift`. Enforces clear variable names, simple `for`/`if`/`else` steps, standard library primitives (`dict`, `set`, `list`, `deque`, `heapq`, `Counter`), and brief `#` comments while forbidding clever one-liners, nested comprehensions, walrus operators (`:=`), unnecessary abstractions, and obscure tricks.
* **Engineering Rationale**: Straightforward, human-looking Python 3 is faster to type, easier to explain aloud, and much less error-prone to debug during live follow-ups than compressed "AI-clever" code, while preserving strong Big-O complexity.

### ADR-035: Two-Word Cap on System Design `STEP-BY-STEP FLOW` & Trade-off Bullet Titles
* **Status**: Accepted & Implemented
* **Decision**: Updated all three System Design prompt templates in `SpatialHUD.swift` (`.systemDesign` initial, `.systemDesign` follow-up, and `.auto` `[MODE: DESIGN]`) to require **MAX 2 words** per heading (forbidding `&`, `/`, or `+` stuffing extra words) for both `FLOW:` step titles (`API Gateway`, `Redis Read`, `Cache Miss`, `Atomic Write`, `Clear Outcome`, `Outbox Publish`, `Async Consumers`) and Card 3 trade-off bullet labels (`Data Guard`, `Storage Scale`, `Async Events`, `Failure Mode`, `Main Trade-off`; follow-up: `What Changes`, `Async Impact`, `Key Benefit`, `Main Risk`).
* **Engineering Rationale**: Shorter 2-word headings make both the `STEP-BY-STEP FLOW` and `CORE CHOICES & TRADE-OFFS` cards dramatically faster to scan with peripheral vision during an interview without slowing spoken delivery.

### ADR-036: Diagram-Aligned Assumptions Instead of Open-Ended Clarifying Questions (`Opt + 3` & Auto Mode)
* **Status**: Accepted & Implemented
* **Decision**: Renamed System Design Card 1 header from `Scope & Clarifications` to `Scope & Assumptions` (`cardHeaders(for:)` + `.systemDesign` initial + `.auto` `[MODE: DESIGN]`). Replaced open-ended clarifying questions with 1–2 explicit first-person `"I'll assume ..."` statements strictly aligned with what is drawn in Card 2's ASCII diagram, closing with a brief check-in to adjust if desired.
* **Engineering Rationale**: Asking open-ended questions (e.g., *"or also live streaming?"*) invites out-of-scope requirements absent from the diagram; stating diagram-aligned assumptions signals senior ownership while keeping initial walkthrough and diagram strictly synchronized (any interviewer override cleanly routes as a follow-up turn).

### ADR-037: Full Right-Half Default Launch Geometry (`visibleFrame`) & 20% Opacity Steps
* **Status**: Accepted & Implemented
* **Decision**: Updated `applicationDidFinishLaunching` in `SpatialHUD.swift` to launch occupying the entire right half of `NSScreen.main?.visibleFrame`: `x = floor(s.midX)`, `width = s.maxX - floor(s.midX)`, `y = s.minY`, `height = s.height` (with explicit `panel.setFrame(rightRect, display: true)`), replacing the previous `540x720` top-right offset rectangle. Lifted `scaleWindow` height cap from `s.height * 0.95` to `s.height`. Updated `Opt + -` / `Opt + =` opacity steps from `±0.10` to `±0.20` (`100% → 80% → 60% → 40% → 20%`) with rounded percentage math so toast labels never drift (e.g., `59%`).
* **Engineering Rationale**: Gives maximum readability for wide ASCII diagrams, `STEP-BY-STEP FLOW` cards, and Python code while leaving the entire left half unobstructed for CodePair / shared screens and staying flush beneath the menu bar and above the Dock.

### ADR-038: Sync `SpatialVision.swift` `GeminiRESTClient` to 7-Model Cascade, `thought` Filtering & 20% Opacity
* **Status**: Accepted & Implemented
* **Decision**: Upgraded `GeminiRESTClient.executeGeminiRequest` in `SpatialVision.swift` from the stale 6-model list (`gemini-2.5-flash` / `3.7-flash` / `3.5-flash`, `temperature: 0.1`, `15.0s` timeout, `429/404`-only failover) to the benchmarked 7-model Free-tier cascade (`gemini-3-flash-preview` → `gemini-3.1-flash-lite` → `gemini-3.5-flash-lite` → `gemini-4-hydrogen` → `gemini-helium` → `gemini-3.6-flash` → `gemini-3.8-flash`, honoring optional `GEMINI_MODEL` override), `thinkingLevel: "LOW"` (omitting `temperature` on Gemini 3+/4), `8.0s` per-model timeout, failover on HTTP `429`/`404`/`503`/`400` and parse/empty errors, and explicit filtering of `part["thought"] == true`. Aligned `Opt + -` / `Opt + =` opacity steps to `±0.20` with rounded percentages.
* **Engineering Rationale**: Restores `1,100 RPD` Free-tier headroom and fast failover to `SpatialVision`, and critically prevents `BiometricTyper` from ever typing Gemini 3/4 reasoning `thought` tokens into an assessment editor.

### ADR-039: Multimodal Downscaled JPEG Vision in `SpatialVision.swift` (`Opt + S` & `Opt + T`)
* **Status**: Accepted & Implemented
* **Decision**: Added `ScreenSnapshot` and `SpatialOCRManager.encodeResizedJPEG(from:maxLongEdge:quality:)` (`1440`px max long edge, `0.72` JPEG quality, matching `SpatialHUD.swift`) reusing the existing `SCScreenshotManager.captureImage` `CGImage`. Attached the JPEG as `inlineData` (`image/jpeg`) alongside stitched Vision OCR text in both `requestSolution` (`Opt + S`) and `requestDiagnosticAssistance` (`Opt + T`).
* **Engineering Rationale**: Vision OCR captures text inside images but flattens 2D tables, loses tree/graph edges and arrows, and drops visual error highlights/indentation cues; attaching the resized JPEG restores full visual comprehension with zero extra screenshots.

### ADR-040: Answer-Only `SpatialVision` HUD, `Opt + C` Multi-Page Capture & Removal of `BiometricTyper`
* **Status**: Accepted & Superseded in hotkey flow by **ADR-041**
* **Decision**: Removed `BiometricTyper` and `IntentionalMistake` from `SpatialVision.swift` entirely (eliminating synthetic HID keystroke injection, double-indent/auto-pair bugs, and Accessibility dependency). Added **`Opt + C`** (`kVK_ANSI_C`, `id: 14`) multi-page capture storing up to 4 resized JPEGs (`1440`px, `0.72` quality; preserving page 1 + latest 3) plus non-flushing stitched OCR (`preserveBuffer: true`). Upgraded the right-half HUD window to match `SpatialHUD.swift`'s launch geometry (`visibleFrame` center → right edge, full height), enforced `canBecomeKey = false` / `canBecomeMain = false` unconditionally (zero browser blur), and added native Swift rendering (`HUDRenderer`) with 3 dark-mode cards (*Approach & Edge Cases*, Python syntax-highlighted human-writable *Solution*, *Complexity*) for both `Opt + S` and `Opt + T` (plus a `Copy` button and READY hotkey legend).
* **Engineering Rationale**: Reading clean, syntax-highlighted code from a zero-focus right-half HUD and typing manually avoids every HackerRank indentation, auto-close, soft-wrap, and typing-speed failure mode while supporting arbitrarily long scrolled prompts.

### ADR-041: Unified 2-Key `Opt + S` / `Opt + Return` Flow with `[MODE: SOLVE|FIX]` Auto-Routing in `SpatialVision.swift`
* **Status**: Accepted & Implemented
* **Decision**: Removed `Opt + C` and `Opt + T` from `SpatialVision.swift` (both actively swallowed by Carbon). Unified all capture onto **`Opt + S`** (`preserveBuffer: true`, up to 4 JPEGs keeping page 1 + latest 3; keeps an existing solution card visible when `solveCount > 0`) and all solving/debugging onto **`Opt + Return`** via `requestSolveOrDiagnose(bundle:previousSolution:solveCount:)`. Gemini emits `[MODE: SOLVE]` or `[MODE: FIX]` on line 1 (with section-header fallback) so failing test consoles and errors automatically render *Bug Diagnosis* / *Corrected Code* / *Edge Cases & Complexity* without any separate hotkey.
* **Engineering Rationale**: Matches `SpatialHUD`'s exact 2-key muscle memory (`Opt + S` capture → `Opt + Return` solve/fix) so candidates never have to memorize extra mode keys under assessment time pressure.

### ADR-042: Always-Daylight Theme for `SpatialVision` Pill & Right-Half HUD
* **Status**: Accepted & Implemented
* **Decision**: Converted both `PillContentView`/`PillState` and `SpatialPanel`/`HUDRenderer` (CSS tokens, Python syntax highlighting, opacity toast, and `Opt + I` active border) in `SpatialVision.swift` from dark mode to `SpatialHUD`'s high-contrast Daylight palette (frosted white `#ffffff`, slate `#0f172a` text, sky `#0284c7`, violet `#7c3aed`, emerald `#047857`, amber `#b45309`, crimson `#b91c1c`).
* **Engineering Rationale**: Optimized for daytime 9am–5pm legibility while preserving full zero-focus-theft protection (`.nonactivatingPanel`, `canBecomeKey = false`, `canBecomeMain = false`).

### ADR-043: Remove `Opt + I`, Always-On Zero-Focus Mouse Drag/Resize (`DraggableWKWebView`) & `LSUIElement` Bundle Fix
* **Status**: Accepted & Implemented
* **Decision**: Removed `Opt + I` (`kVK_ANSI_I`, `id: 4`, now swallowed by Carbon) and `toggleHUDInteractivity()` from `SpatialVision.swift`. Updated `SpatialPanel` to match `SpatialHUD.swift` verbatim (`.titled` with hidden titlebar & hidden traffic-light buttons, `.nonactivatingPanel`, `.resizable`, `.fullSizeContentView`, `hidesOnDeactivate = false`, `ignoresMouseEvents = false`, `isMovable = true`, `canBecomeKey = false`, `canBecomeMain = false`, `sharingType = .none`) and embedded `DraggableWKWebView` (`acceptsFirstMouse = true`, top `70px`/bottom `36px` drag zones) plus a visible daylight drag handle. Added missing `/Applications/SpatialVision.app/Contents/Info.plist` with `LSUIElement = true` (`com.swikar.spatialvision`), ad-hoc re-signed the bundle, and re-registered via `lsregister -f` so no Dock icon appears on launch.
* **Engineering Rationale**: Eliminates the extra `Opt + I` toggle so dragging/resizing works immediately with zero `window.onblur`/`visibilitychange` events. Stealth parity matches `SpatialHUD` exactly (excluded from `SCStream`, WebRTC `getDisplayMedia`, `SCScreenshotManager`, `CGWindowListCreateImage`, and `screencapture -x`; per **ADR-021**, macOS 27.2.1 does not block legacy `CGDisplayStream` / `AVCaptureScreenInput` in native Teams/Zoom desktop apps).

### ADR-044: Merge `SpatialVision` Multi-Page Capture into `SpatialHUD.swift` (Python 3 Default)
* **Status**: Accepted & Implemented
* **Decision**: Upgraded `GeminiRESTEngine.streamCompletion` in `SpatialHUD.swift` from single `imageData: Data?` to `imageDatas: [Data]` (up to 4 resized JPEGs per turn, keeping page 1 + latest 3). Added `mergeCapturedOCR` / `appendCapturedSnapshot` so pressing **`Opt + S`** again while already recording stitches additional scrolled pages (non-flushing OCR + deduped JPEG) **without wiping audio**, displaying the live page count inside `renderRecordingHUD()`. Kept `Opt + 2` / `[MODE: CODING]` strictly **Python 3 by default** (without assuming any other specific language; switches only when another language is explicitly shown or requested on screen/audio).
* **Engineering Rationale**: Consolidates live spoken interviews and solo multi-page HackerRank assessments into one app (`SpatialHUD.app`) with SSE streaming speed, one TCC permission, zero pill clutter, and zero `Opt + Q` collision. Because `SpatialHUD` captures **system audio only** (not the MacBook microphone), silent solo assessments naturally transcribe empty and solve purely from stitched OCR + JPEGs.

### ADR-045: Complete Removal & Retirement of `SpatialVision`
* **Status**: Accepted & Implemented
* **Decision**: Deleted `SpatialVision.swift`, the compiled `SpatialVision` binary, and `/Applications/SpatialVision.app`, and stripped live `SpatialVision` entries from `.gitignore`, `readme.md`, and `AGENTS.md` (component map, hotkey table, and build commands). Left `SpatialHUD.swift` source untouched (keeping only its single benign comment mentioning `Opt + Q`) so the deployed `/Applications/SpatialHUD.app` binary remains exact without rebuilding.
* **Engineering Rationale**: With multi-page `Opt + S` capture and solo assessment support now consolidated inside `SpatialHUD`, maintaining or leaving a second duplicate daemon creates needless clutter and risk of launching the wrong app (`Option + Q` collision).

### ADR-046: Hot-Reloadable `~/.config/overlay/models.txt` & `scripts/update_models.py`
* **Status**: Accepted & Implemented
* **Decision**: Added `GeminiRESTEngine.defaultCascade` and `resolvedCandidateModels()` in `SpatialHUD.swift` to read the Gemini cascade dynamically from `~/.config/overlay/models.txt` on every request (ignoring comments/blank lines, honoring optional `GEMINI_MODEL` override first, and falling back to the hardcoded 7-model cascade if missing/empty). Added stdlib-only `scripts/update_models.py` supporting `--list-only` (0 quota), dry-run SSE benchmarking, and `--apply` (backs up to `models.txt.bak`, `chmod 600`, preserves temp-`429` current models, excludes `limit: 0` paid-only / `404` / `400` / `503` / slow models, aborts if `< 2` viable models remain).
* **Engineering Rationale**: Enables safe, repeatable Gemini model discovery, latency verification, and cascade updates with **zero Swift recompiles and zero macOS TCC permission re-adds** — while preventing blind auto-adoption of paid-only, broken, or incompatible models.

### ADR-047: On-Demand `⟳ Update Models` Button & Sticky Canary Ranking (`models.txt`)
* **Status**: Accepted & Implemented
* **Decision**: Added an on-demand **`⟳ Update Models`** button inside `renderIdleHUD()`'s welcome card (positioned below the top 85px `DraggableWKWebView` drag zone) wired via `WKScriptMessageHandler` (`modelSync`) to execute `scripts/update_models.py --apply` asynchronously with zero focus theft and zero Swift rebuilds. Upgraded `update_models.py` ranking to **sticky canary semantics**: drops only retired/unusable models (`404`, `400`, paid-only `limit: 0`), keeps proven models at the bottom on transient `429`/`503`/timeouts, promotes newly verified fast non-alias models to the active list, backs up `models.txt.bak`, and prints a concise `SUMMARY:` status line back to the HUD. Also changed `renderIdleHUD()`'s model badge to display `resolvedCandidateModels().first`.
* **Engineering Rationale**: Gives the candidate explicit one-click control before an interview or assessment instead of an invisible background cron job, while ensuring transient API congestion never drops proven backup models.

### ADR-048: `gateway/` Data Plane — Observability-First Python 3 Gateway (Logs + Traces + Metrics)
* **Status**: Accepted & Implemented
* **Decision**: Created `gateway/` inside `CortexGlass` (keeping `SpatialHUD.swift` and `/Applications/SpatialHUD.app` completely untouched) as a Python 3 / FastAPI observability data plane with `structlog` JSON logs (`trace_id`/`span_id` injection + secret/PII redaction), vendor-neutral OpenTelemetry tracing (`InMemorySpanExporter` in tests, OTLP/HTTP → Jaeger in Compose, swap 1 env var for GCP Cloud Trace), isolated Prometheus metrics (`CollectorRegistry` + alert rules), auto-provisioned Grafana Golden Signals dashboard, `MOCK_GEMINI=true` fault injection (`/v1/simulate`: `happy`, `failover_chain`, `pii_redaction`, `all_fail`), non-root `Dockerfile`, and `pytest` tests.
* **Engineering Rationale**: Separates enterprise learning (logs, trace waterfalls, metrics, alerts) from the latency-critical macOS stealth daemon so experiments never risk breaking a live interview.

### ADR-049: `controlplane/` — Identity, RBAC, PostgreSQL/Alembic, Redis Token Bucket & Audit Ledger
* **Status**: Accepted & Implemented
* **Decision**: Created `controlplane/` alongside `gateway/` using clean enterprise service naming (zero numeric phase labels) while keeping `SpatialHUD.app` and `gateway/` untouched. Implements RS256 JWT access/refresh tokens with rotation and `jti` revocation, Argon2id-hashed passwords and `cg_live_` API keys (shown once only), least-privilege RBAC (`viewer` / `candidate` / `admin`; self-registration blocks `admin`), PostgreSQL + SQLAlchemy 2 + Alembic migration (`0001_initial_schema`), atomic Redis Lua token-bucket rate limiter (with safe in-memory fallback), and SHA-256 hash-chained `audit_events` with `/v1/audit/verify` tamper detection.
* **Engineering Rationale**: Mirrors production Data Plane (`gateway/`) vs. Control Plane (`controlplane/`) separation so auth, migrations, distributed quotas, and tamper-evident auditing are cleanly isolated, independently testable, and reusable across services.

### ADR-050: Natural Spoken Problem → Solution Style for System Design (`Opt + 3`)
* **Status**: Accepted & Implemented
* **Decision**: Updated all three System Design prompt templates in `SpatialHUD.swift` (`.systemDesign` initial + all 7 few-shot `FLOW:` examples, `.systemDesign` follow-up, and `.auto` `[MODE: DESIGN]` prior to ADR-051) to phrase `Scope & Assumptions`, `STEP-BY-STEP FLOW`, and Card 3 trade-off bullets as conversational first-person **problem → solution bridges** (*"Since X, I'll add Y so Z doesn't break"*), explicitly banning stiff textbook phrases while preserving the exact 3-card layout, `<= 62`-char ASCII diagram, and 2-word max headings.
* **Engineering Rationale**: Under live interview pressure, reading noun-heavy diagram descriptions sounds scripted and increases cognitive friction; problem → solution phrasing directly explains why each component exists and reads naturally aloud.

### ADR-051: Permanent Removal of `Opt + A` / Single Auto Mode
* **Status**: Accepted & Implemented *(supersedes ADR-032 and the Auto toggle in ADR-033)*
* **Decision**: Completely removed `Mode.auto`, `autoModeEnabled`, `lastResolvedMode`, `toggleAutoMode()`, `classifyTurnLocally(spoken:ocr:)`, `extractAutoModeAndStrip(raw:)`, the `.auto` system/user prompts, `Opt + A` hotkey binding (`id: 29`), and all Auto Mode UI/JS branches (`window.__isAuto`, `isAutoJS`, `renderIdleHUD`/`renderRecordingHUD` auto branches) from `SpatialHUD.swift`. Kept `kVK_ANSI_A` inside `allCandidateKeys` so accidental `Opt + A` presses remain actively swallowed by Carbon (`id: 9999`, preventing `å` leaks).
* **Engineering Rationale**: Short 1-sentence interview prompts and live context switches caused sticky `lastResolvedMode` lock-ins, broad phrase false positives, and background-OCR hijacks in `classifyTurnLocally`. Explicit `Opt + 1 / 2 / 3` mode selection gives deterministic 100% predictability, eliminates ~45 lines of prompt overhead, and simplifies `SpatialHUD.swift`.

### ADR-052: Permanent Removal of `Opt + 7 / 8` Corner Snap Shortcuts
* **Status**: Accepted & Implemented
* **Decision**: Removed `Opt + 7` (`id: 27`, `kVK_ANSI_7`) and `Opt + 8` (`id: 28`, `kVK_ANSI_8`) from `binds`, `handleKey(_:)`, and the `renderIdleHUD()` shortcut grid in `SpatialHUD.swift`, and removed the unused `ScreenCorner` enum and `snapToCorner(_:)` helper. Kept `kVK_ANSI_7` and `kVK_ANSI_8` in `allCandidateKeys` so accidental taps remain actively swallowed by Carbon (`id: 9999`, preventing `¶` / `•` leaks).
* **Engineering Rationale**: Reduces unnecessary shortcut clutter; `Opt + 5 / 6` (left/right edge snap), `Opt + [ / ]` (scaling), arrow nudging, and header dragging already cover all HUD placement needs.

### ADR-053: Mode-Matched Accent Colors for HUD Title, Badge & `Active:` Pill (`Opt + 1 / 2 / 3`)
* **Status**: Accepted & Implemented
* **Decision**: Added `modeBadgeStyle(for:)` and an `accentMode: Mode? = nil` parameter to `renderHUD(...)` in `SpatialHUD.swift` so the `SPATIAL HUD` brand title (`#brand-title`), top mode badge (`#mode-badge`), and `Active:` pill on the idle screen all inherit the selected mode's exact border color (`Opt + 1` rose, `Opt + 2` sky blue, `Opt + 3` violet) across idle, recording, solving, streaming, final, and error views (including JS updates via `brandStyle` in `window.applyFinalCards`). Styled each row of the idle `MODES (OPT + 1 / 2 / 3)` card in its own mode color with a tinted border/background highlight and `●` indicator on the active row, and tinted the `MODES` header to match the active mode.
* **Engineering Rationale**: Previously, `SPATIAL HUD` and several badges stayed hardcoded sky blue while `Active:` stayed green, forcing candidates to squint at the border or text tag to confirm the active prompt. Matching title, badge, pill, and row colors gives instant peripheral visibility when switching between `Opt + 1 / 2 / 3`.

### ADR-054: Continuous 1-Hour Listening with Background 30s Chunked Whisper Transcription (Option B)
* **Status**: Accepted & Implemented
* **Decision**: Upgraded `Opt + S` in `SpatialHUD.swift` to start a continuous listening session (`isSessionRecording = true`, `hasShownAnswer = false`) backed by a 30s `DispatchSourceTimer` (`flushBackgroundAudioChunk()`) that drains `audioSamples` (≥ 5s), skips silent stretches via RMS gate (`computeRMS >= 0.005`), and serializes `whisper-cli` calls on `whisperQueue` using unique temp WAV paths (`/tmp/cortex_audio_<UUID>.wav`, deleted via `defer`). Pressing `Opt + Return` keeps `isSessionRecording` active, drains only the short tail since the last chunk, combines `pendingTurnTranscript + tailText` as *latest speech*, promotes prior turns into `earlierSessionTranscript` (capped at `40,000` chars ≈ 60 min for `Opt + 1` / `Opt + 3`; trimmed to `2,500` chars ≈ 3 min tail for `Opt + 2` Coding), keeps the visible answer card intact on repeat `Opt + S` page stitching and `Opt + 1/2/3` mode switches (updating footer `• 🎙️ Live • 📸 Np` and header colors in place), and uses `transcriptEpoch` so `Opt + R` cleanly stops listening and invalidates any in-flight Whisper task.
* **Engineering Rationale**: Eliminates having to re-tap `Opt + S` before every question during a 1-hour interview while keeping `Opt + Return` Whisper latency near-instant (<0.5s), zero extra Gemini API quota, zero temp-file collisions, and zero phantom text during quiet solo assessments.

### ADR-055: Whisper `1.9.6` (`ggml 1.3.0`) + `large-v3-turbo-q5_0` Upgrade, Tech-Vocab Prompt & Warning Hygiene
* **Status**: Accepted & Implemented
* **Decision**: Updated Homebrew (`brew update`) and upgraded `whisper.cpp` cleanly from `1.9.2` → `1.9.6` (with `ggml 0.22.0` → `1.3.0`, `ca-certificates 2026-12-03`, and full bottle provenance attestation — no security checks bypassed). Downloaded `ggml-large-v3-turbo-q5_0.bin` (`574,041,195` bytes) to `~/.config/overlay/whisper/`, updated `transcribeSamples(_:)` in `SpatialHUD.swift` to prefer `large-v3-turbo-q5_0` (then `small.en`, falling back to `ggml-base.en.bin`), forced `-l en`, added a technical-vocabulary `--prompt` (with prompt-echo filtering), fixed the stale `Opt+O` boot log line to `Opt+Q`, and silenced the remaining Swift 6 `#SendableClosureCaptures` and `evaluateJavaScript` warnings.
* **Engineering Rationale**: `base.en` dropped punctuation, accents, and engineering acronyms (`Kafka`, `PostgreSQL`, `gRPC`, `idempotency`, `p99`). `whisper.cpp 1.9.6` + `ggml 1.3.0` + `large-v3-turbo-q5_0` on Apple Silicon Metal + `-l en` + `--prompt` delivers major accuracy gains with fast cached GPU execution.

### ADR-056: Empirical Stealth & Stack Verification on macOS `27.3.1` (`26C91`)
* **Status**: Verified
* **Decision**: Ran a live 400×400 magenta (`#FF00FF`) pixel-count probe (`CONTROL` `sharingType = .readOnly` vs `STEALTH` `sharingType = .none`) on macOS `27.3.1 (Build 26C91)` alongside `whisper-cli 1.9.6` (`ggml 1.3.0`), `Apple Swift 6.4.4`, `scripts/update_models.py`, and both pytest suites. No code changes required.
* **Empirical Finding (macOS `27.3.1`, Build `26C91`)**:
  - `CONTROL (.readOnly)`: `SCScreenshotManager=160000`, `SCStream=160000`, `screencapture=160000`, `CGDisplayStream=160000`.
  - `STEALTH (.none)`: `SCScreenshotManager=0`, `SCStream=0`, `screencapture=0`, `CGDisplayStream=160000`.
  - `sharingType = .none` remains 100% excluded from `ScreenCaptureKit` (`SCStream` / `SCScreenshotManager`) and `screencapture -x`, while legacy `CGDisplayStreamCreateWithDispatchQueue` still leaks all pixels (matching `27.2.1` / `ADR-021`). Continue using Safari web apps and sharing a single browser **Window or Tab** (never Entire Screen) — note Chrome `159.0.8154.113` links `ScreenCaptureKit` *and* still imports `_CGDisplayStreamCreate`.

### ADR-057: Strong-First Gemini Cascade Ordering & `-lite`-Last Rule (`models.txt`)
* **Status**: Accepted & Implemented
* **Decision**: Reordered `~/.config/overlay/models.txt` (backed up to `models.txt.bak`, `chmod 600`) so all 6 full/frontier models execute first (`gemini-3-flash-preview`, `gemini-helium`, `gemini-4-hydrogen`, `gemini-3.8-flash`, `gemini-3.6-flash`, `gemini-2.5-flash`) and both high-RPD `-lite` models (`gemini-3.5-flash-lite`, `gemini-3.1-flash-lite`) sit at the bottom as a safety net. Updated `build_proposed_cascade()` in `scripts/update_models.py` with `is_lite_model()` tiering (`fast_full -> new_full -> temp_full -> fast_lite -> new_lite -> temp_lite`) so future `⟳ Update Models` runs never place `-lite` ahead of full models. Zero Swift rebuild or TCC re-add required.
* **Engineering Rationale**: Previously, `3.1-flash-lite` and `3.5-flash-lite` sat at #2 and #3, causing immediate downgrade to lighter answers after just 20 requests on `3-flash-preview` while 4 stronger models sat unused below.

### ADR-058: Bulletproof `FLOW:` Markdown Parsing & Daylight-Only Theme Lock
* **Status**: Accepted & Implemented
* **Decision**: Added `stripFenceLines(_:)` / `splitDesignDiagramAndFlow(_:)` in Swift (and matching `stripFenceLinesJS` / `splitDesignFlowJS` for live streaming) in `SpatialHUD.swift` using a case-insensitive regex matching `FLOW:` whether plain, bolded (`**FLOW:**`), heading-prefixed (`### FLOW:`), or placed after a premature closing ```` ``` ```` fence, stripping all stray triple-backtick fence lines from both diagram and flow, and removing any unmatched `**` after inline bold conversion. Hardened the `.systemDesign` prompt instruction to forbid bolding `FLOW:` or closing fences early. Locked `isDaylightTheme()` to always return `true` (removing macOS Dark Mode / `7pm–7am` night switches and the `AppleInterfaceThemeChangedNotification` observer).
* **Engineering Rationale**: Gemini occasionally emitted ```` ``` ```` before `**FLOW:**`, causing the exact literal `\nFLOW:\n` check to miss and rendering raw ```` ``` ```` and `**` inside a horizontally clipped `<pre><code>` block. Daylight-only matches the user's 9am–5pm US schedule with zero unexpected dark-mode flashes.

### ADR-059: Flicker-Free Full Auto-Watch Scoped to `Opt + 2` (Coding / Repo Bug-Fix)
* **Status**: Accepted & Implemented
* **Decision**: Added a background `DispatchSourceTimer` (`startScreenWatchTimer()`, 2.0s interval) in `SpatialHUD.swift` that runs strictly when `isSessionRecording && currentMode == .coding && !isSolving`. Uses `sharingType = .none` + `excludingWindows` directly (zero `panel.alphaValue = 0` flicker), compares a 64×36 grayscale thumbnail (`computeThumb` / `thumbMAD`) so it only runs Vision OCR + JPEG resize when the screen **settled** (`tickDiff <= 2.5`) **and** changed meaningfully (`savedDiff >= 6.0`, skipping blinking cursors/small edits/blur). Labels distinct views chronologically (`--- [VIEW N] ---`, instructing Gemini to trust the newest view on re-opened/edited files), caps rolling OCR at `25,000` chars (trimmed at `[VIEW ` boundaries), bumps `maxCapturedPages` from `4` → `6` (keeping Page 1 pinned + latest 5 changed views), keeps manual `Opt + S` pinning intact, and bumps `autoWatchEpoch` on `Opt + Return` and `Opt + R` to discard any stale in-flight frame.
* **Engineering Rationale**: Covers multi-file case-study bug-fixing rounds (description + failing tests + 2–3+ source files) automatically without requiring repeated `Opt + S` taps, while staying off in `Opt + 1 / 3` and avoiding heavy multi-megabyte screenshot payloads or HUD flicker.

### ADR-060: Selective System Design Fundamentals Guardrail (`Opt + 3` Only)
* **Status**: Accepted & Implemented
* **Decision**: Appended a compact 6-rule `KEY FUNDAMENTALS FOR FOLLOW-UPS` block inside `buildSystemInstruction(mode: .systemDesign)` in `SpatialHUD.swift` covering cache stampede defense, per-operation CP vs. AP consistency, consistent hashing with virtual nodes, cursor pagination + JWT vs. session ID auth, normalized-default + B-tree/hash/compound indexing, and decision-driven rough math + SSE/WebSocket reconnect jitter. Instructed Gemini to weave in **only the 1–2 items that genuinely apply** in casual first-person speech (never as a textbook checklist). Left `Opt + 1` and `Opt + 2` untouched.
* **Engineering Rationale**: Addresses the most common senior-level probing follow-up questions without bloating `Opt + 1` / `Opt + 2` or altering the 3-card layout and natural spoken delivery style established in `ADR-050`.

### ADR-061: 6-Beat Noun-Cue Speaking Card (`Opt + 3`), Scale Consistency & Diagram Numbering Match
* **Status**: Accepted & Implemented
* **Decision**: Renamed `.systemDesign` Card 1 from `📐 Scope & Assumptions` to `🧭 Speaking Cues` (`cardMeta` + `### 1. SPEAKING CUES`) and converted it from scripted paragraphs to **7 ultra-short noun/keyword cue lines** (`Scope`, `Spine`, `State`, `Async`, `Guard`, `Trade-off`, plus `Watch out` for *"what breaks first?"* pushback). Added two strict guardrails in `.systemDesign`: **Consistency Check** (never claim a single Postgres instance handles `50k` write TPS or waits until `10 TB` when write/hot-row contention breaks first) and **Numbering Match** (every `(N)` bullet in `FLOW:` must appear in the ASCII diagram, applied to both initial and follow-up templates).
* **Engineering Rationale**: Reading full sentences verbatim sounds scripted on camera; glancing at short `·`/`→` noun chips lets the candidate speak naturally in their own words while eliminating scale contradictions and orphan `(N)` labels under Staff-level probing.

### ADR-062: Color-Coded, Airy ASCII Architecture Diagrams (`Opt + 3`)
* **Status**: Accepted & Implemented
* **Decision**: Added zero-width-shift monospace highlighting for ASCII diagrams in both Swift (`highlightArchitecture(_:)`) and live streaming JS (`highlightArchJS`): `.arch-box` renders `[ Main Component ]` in bold violet pills (`box-shadow`, 0px horizontal shift so vertical `|` columns stay aligned), `.arch-step` renders `(1)`, `(2a)`, `(5b)` step badges in bold amber pills, and `.arch-pre` bumps readability (`12px`, `line-height: 1.62`, slate `#334155` base). Upgraded the `.systemDesign` ASCII prompt & few-shot example with blank `|` spacer lines, zero diagonal `\` slashes, and slightly richer plain-English edge labels (`<= 62` chars/line, exact `(1)`–`(8)` parity with `FLOW:`). `Copy Architecture` continues copying plain-text ASCII via `window.__rawCopyText` (no HTML tags).
* **Engineering Rationale**: Unstyled cramped ASCII blended boxes, arrows, and step numbers together under live interview glance stress. Color-distinguished `[ Component ]` pills, `(N)` badges, and spacious vertical lanes make the diagram effortless to scan in one second while keeping monospace alignment intact.

### ADR-063: Compact Horizontal-Spread ASCII Layout (Keep Color Pills, Minimize Scrolling)
* **Status**: Accepted & Implemented *(superseded by ADR-064)*
* **Decision**: Kept the `ADR-062` violet `[ Component ]` pills and amber `(N)` step badges, tightened `.arch-pre` to `font-size: 11px; line-height: 1.44; padding: 10px 12px`, removed blank `|` spacer lines from the `.systemDesign` ASCII prompt/example, and shifted side branches horizontally left/right of the main spine (`<= 12–14` lines tall, `<= 72` chars wide — cutting diagram height roughly in half while keeping every arrow labeled and `(1)`–`(8)` matched to `FLOW:`).
* **Engineering Rationale**: Preserves the instant visual contrast of color-coded boxes and step numbers while fitting the architecture diagram alongside `Speaking Cues` and `FLOW:` with minimal vertical scrolling.

### ADR-064: Revert ASCII Architecture Prompt & Styling to Commit `3c15814`
* **Status**: Accepted & Implemented *(supersedes ADR-062 and ADR-063)*
* **Decision**: Restored `SpatialHUD.swift` byte-for-byte to commit `3c1581472e43a51fcb4ed925676b9244038fa7eb`, removing `.arch-pre` / `.arch-box` / `.arch-step`, `highlightArchitecture(_:)`, `highlightArchJS`, and the `ADR-062`/`ADR-063` ASCII layout prompt edits while preserving `ADR-061` (`🧭 Speaking Cues`, Consistency Check, Numbering Match), `ADR-060` (fundamentals guardrail), `ADR-059` (`Opt + 2` Auto-Watch), `ADR-058` (`FLOW:` fix + Daylight-only), and all earlier ADRs intact.
* **Engineering Rationale**: Plain monochrome `<pre><code>` ASCII from `3c15814` looks cleaner and less distracting during live interviews than colored pills/badges inside monospace diagrams.

---

## 5. Build & Compilation Commands & Non-IDE Launching

* **Compile Multimodal Ambient Engine**:
  `swiftc -O SpatialHUD.swift -o SpatialHUD`
* **Deploy to macOS Applications**:
  `cp SpatialHUD /Applications/SpatialHUD.app/Contents/MacOS/SpatialHUD && touch /Applications/SpatialHUD.app`
* **Launch Without Antigravity IDE**:
  - **Spotlight Search (Recommended Default)**: Press **`Cmd + Space`**, type **`SpatialHUD`**, and press **`Return`**. Runs silently in background with zero dock icon (`LSUIElement = true`).
  - **Finder**: Open `/Applications/SpatialHUD.app`.
* **Stop Application Without Antigravity IDE**:
  - Press **`Option + Q`** directly from keyboard.

