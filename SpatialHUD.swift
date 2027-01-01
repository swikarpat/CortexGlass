import Cocoa
import WebKit
import Carbon
import Vision
import ScreenCaptureKit
import AVFoundation
import CoreMedia

// ============================================================================
// 1. Single-Instance Process Lock
// ============================================================================
let lockPath = "/tmp/com.swikar.spatialhud.lock"
let lock = open(lockPath, O_CREAT | O_WRONLY, 0o600)
if lock == -1 || flock(lock, LOCK_EX | LOCK_NB) != 0 { exit(0) }

// ============================================================================
// 2. Hardware-Isolated Spatial HUD Panel (Compositor-Level Window Virtualization)
// ============================================================================
class SpatialPanel: NSPanel {
    var isInteractive = true

    init(rect: NSRect) {
        super.init(
            contentRect: rect,
            styleMask: [.titled, .nonactivatingPanel, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Excluded from SCStream (ScreenCaptureKit / Safari / Chrome getDisplayMedia),
        // SCScreenshotManager, CGWindowListCreateImage, CGWindowListCreateImageFromArray,
        // CGDisplayCreateImage, and /usr/sbin/screencapture -x while staying 100% visible locally.
        // Note: AVSampleBufferDisplayLayer.preventsCapture = true was reverted (ADR-021) because
        // macOS 27.2.1 WindowServer blanks it on the physical local display during active Entire Screen sharing.
        sharingType = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = false // Interactive mouse control ON by default (Zero CoderPad Focus Loss)
        isMovable = true
        isMovableByWindowBackground = true

        // Clean hidden titlebar for AppKit WindowServer dragging compatibility
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true

        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 14
        contentView?.layer?.masksToBounds = true
        contentView?.layer?.borderWidth = 2.0
    }

    // Guarantee Zero Focus Theft: Never become Key or Main window so browser/CoderPad NEVER loses focus or triggers blur
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// Native Hardware Window Dragging Engine (Dual AppKit WindowServer & Real-Time Frame Tracking)
class DraggableWKWebView: WKWebView {
    private var dragStartMouseLocation: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var isDraggingWindow = false

    // Receive first click immediately even when window is not key/active
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        // In WKWebView (isFlipped == true):
        // Top 85px is the HUD drag-bar & header, bottom 40px is the footer: initiate native window drag
        if loc.y <= 85 || loc.y >= (bounds.height - 40) {
            isDraggingWindow = true
            dragStartMouseLocation = NSEvent.mouseLocation
            dragStartWindowOrigin = window?.frame.origin
            return
        }
        isDraggingWindow = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isDraggingWindow, let startMouse = dragStartMouseLocation, let startOrigin = dragStartWindowOrigin, let win = window {
            let currentMouse = NSEvent.mouseLocation
            let deltaX = currentMouse.x - startMouse.x
            let deltaY = currentMouse.y - startMouse.y
            win.setFrameOrigin(NSPoint(x: startOrigin.x + deltaX, y: startOrigin.y + deltaY))
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingWindow {
            isDraggingWindow = false
            dragStartMouseLocation = nil
            dragStartWindowOrigin = nil
            return
        }
        super.mouseUp(with: event)
    }
}

// ============================================================================
// 3. Direct Gemini REST Engine (SSE Streaming, Multi-Turn, Multimodal)
// ============================================================================
struct ConversationTurn: Sendable {
    let role: String // "user" or "model"
    let text: String
}

class GeminiRESTEngine {
    static let shared = GeminiRESTEngine()
    static let defaultModel = "gemini-3-flash-preview"
    static let defaultCascade = [
        "gemini-3-flash-preview",
        "gemini-3.1-flash-lite",
        "gemini-3.5-flash-lite",
        "gemini-4-hydrogen",
        "gemini-helium",
        "gemini-3.6-flash",
        "gemini-3.8-flash"
    ]
    static let modelsConfigPath = "~/.config/overlay/models.txt"
    static let defaultThinkingLevel = "LOW"
    private var activeTask: Task<Void, Never>?

    func resolveAPIKey() -> String? {
        if let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !envKey.isEmpty { return envKey }
        for p in ["~/.config/overlay/gemini_api_key.txt", "~/.config/overlay/api_key.txt"] {
            if let k = try? String(contentsOfFile: NSString(string: p).expandingTildeInPath, encoding: .utf8) {
                let cleaned = k.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    static func resolvedPreferredModel() -> String {
        if let env = ProcessInfo.processInfo.environment["GEMINI_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        return defaultModel
    }

    static func resolvedCandidateModels() -> [String] {
        var list: [String] = []
        let path = NSString(string: modelsConfigPath).expandingTildeInPath
        if let content = try? String(contentsOfFile: path, encoding: .utf8) {
            for raw in content.components(separatedBy: .newlines) {
                let line = raw.components(separatedBy: "#").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !line.isEmpty && !list.contains(line) {
                    list.append(line)
                }
            }
        }
        if list.isEmpty {
            list = defaultCascade
        }
        if let env = ProcessInfo.processInfo.environment["GEMINI_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            list = [env] + list.filter { $0 != env }
        }
        return list
    }

    static func resolvedThinkingLevel() -> String {
        let valid: Set<String> = ["MINIMAL", "LOW", "MEDIUM", "HIGH", "XHIGH"]
        if let env = ProcessInfo.processInfo.environment["GEMINI_THINKING_LEVEL"]?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           valid.contains(env) {
            return env
        }
        return defaultThinkingLevel
    }

    static func normalizedThinkingLevel(for model: String) -> String {
        let level = resolvedThinkingLevel()
        // Gemini 3.x Flash models support LOW, MEDIUM, HIGH (not MINIMAL / XHIGH)
        if model.hasPrefix("gemini-3") || model == "gemini-flash-latest" {
            if level == "MINIMAL" { return "LOW" }
            if level == "XHIGH" { return "HIGH" }
        }
        return level
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
    }

    func streamCompletion(
        systemInstruction: String,
        history: [ConversationTurn],
        userText: String,
        imageDatas: [Data],
        startTime: Date,
        onFirstToken: @escaping @MainActor (Double) -> Void,
        onToken: @escaping @MainActor (String) -> Void,
        onComplete: @escaping @MainActor (String, Double, Double, String) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        cancel()

        guard let apiKey = resolveAPIKey() else {
            Task { @MainActor in
                onError("GEMINI_API_KEY missing from ~/.config/overlay/gemini_api_key.txt")
            }
            return
        }

        let capturedSystem = systemInstruction
        let capturedHistory = history
        let capturedUserText = userText
        let capturedImageDatas = imageDatas

        activeTask = Task.detached(priority: .userInitiated) {
            let candidateModels = GeminiRESTEngine.resolvedCandidateModels()
            var lastErrorMsg = "Failed to connect"

            // Build multi-turn contents once; attach current screenshot only to the latest user turn.
            var contents: [[String: Any]] = capturedHistory.map { turn in
                ["role": turn.role, "parts": [["text": turn.text]]]
            }
            var currentParts: [[String: Any]] = [["text": capturedUserText]]
            for imgData in capturedImageDatas where !imgData.isEmpty {
                currentParts.append([
                    "inlineData": [
                        "mimeType": "image/jpeg",
                        "data": imgData.base64EncodedString()
                    ]
                ])
            }
            contents.append(["role": "user", "parts": currentParts])

            for model in candidateModels {
                if Task.isCancelled { return }
                guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?key=\(apiKey)&alt=sse") else { continue }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.timeoutInterval = 5.0

                var genConfig: [String: Any] = [
                    "maxOutputTokens": 4096
                ]

                let modelLabel: String
                if model.hasPrefix("gemini-2.5") {
                    genConfig["temperature"] = 0.1
                    let budget = Int(ProcessInfo.processInfo.environment["GEMINI_THINKING_BUDGET"] ?? "512") ?? 512
                    if budget >= 0 {
                        genConfig["thinkingConfig"] = ["thinkingBudget": budget]
                    }
                    modelLabel = budget > 0 ? "\(model) (budget \(budget))" : model
                } else {
                    let level = GeminiRESTEngine.normalizedThinkingLevel(for: model)
                    genConfig["thinkingConfig"] = ["thinkingLevel": level]
                    modelLabel = "\(model) (\(level.capitalized) Thinking)"
                }

                var body: [String: Any] = [
                    "contents": contents,
                    "generationConfig": genConfig
                ]
                if !capturedSystem.isEmpty {
                    body["systemInstruction"] = ["parts": [["text": capturedSystem]]]
                }

                do {
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let httpResp = response as? HTTPURLResponse else { continue }

                    if httpResp.statusCode != 200 {
                        var errSnippet = ""
                        for try await line in bytes.lines {
                            errSnippet += line + " "
                            if errSnippet.count >= 240 { break }
                        }
                        let trimmedErr = String(errSnippet.prefix(240)).trimmingCharacters(in: .whitespacesAndNewlines)
                        let msg = trimmedErr.isEmpty ? "HTTP \(httpResp.statusCode)" : "HTTP \(httpResp.statusCode): \(trimmedErr)"
                        if httpResp.statusCode == 429 || httpResp.statusCode == 404 || httpResp.statusCode == 503 || httpResp.statusCode == 400 {
                            print("⚠️ Gemini model '\(model)' returned \(msg). Failing over to next candidate...")
                            lastErrorMsg = "\(model): \(msg)"
                            continue
                        } else {
                            await MainActor.run { onError("Gemini API Error (\(model)): \(msg)") }
                            return
                        }
                    }

                    var firstTokenTime: Double? = nil
                    var accumulatedText = ""

                    for try await line in bytes.lines {
                        if Task.isCancelled { return }
                        if line.hasPrefix("data:") {
                            let jsonStr = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            guard !jsonStr.isEmpty, jsonStr != "[DONE]",
                                  let data = jsonStr.data(using: .utf8),
                                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                  let candidates = json["candidates"] as? [[String: Any]],
                                  let content = candidates.first?["content"] as? [String: Any],
                                  let parts = content["parts"] as? [[String: Any]] else {
                                continue
                            }

                            // Iterate all parts and skip internal thinking parts ("thought": true)
                            var chunkText = ""
                            for part in parts {
                                if (part["thought"] as? Bool) == true { continue }
                                if let t = part["text"] as? String {
                                    chunkText += t
                                }
                            }
                            guard !chunkText.isEmpty else { continue }

                            if firstTokenTime == nil {
                                let ttft = Date().timeIntervalSince(startTime)
                                firstTokenTime = ttft
                                await MainActor.run { onFirstToken(ttft) }
                            }
                            accumulatedText += chunkText
                            let delta = chunkText
                            await MainActor.run { onToken(delta) }
                        }
                    }

                    if accumulatedText.isEmpty {
                        print("⚠️ Gemini model '\(model)' returned empty response. Failing over...")
                        lastErrorMsg = "\(model): empty response"
                        continue
                    }

                    let totalDuration = Date().timeIntervalSince(startTime)
                    let finalTTFT = firstTokenTime ?? totalDuration
                    let finalAcc = accumulatedText
                    await MainActor.run {
                        onComplete(finalAcc, finalTTFT, totalDuration, modelLabel)
                    }
                    return
                } catch {
                    if Task.isCancelled { return }
                    print("⚠️ Gemini model '\(model)' network error: \(error.localizedDescription). Failing over...")
                    lastErrorMsg = "\(model): \(error.localizedDescription)"
                }
            }

            if Task.isCancelled { return }
            let finalErr = lastErrorMsg
            await MainActor.run {
                onError("All Gemini models exhausted: \(finalErr)")
            }
        }
    }
}

// ============================================================================
// 4. Autonomous Multimodal Application Controller (Apple Silicon M5 Pro)
// ============================================================================
class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKScriptMessageHandler, SCStreamOutput {
    var panel: SpatialPanel!
    var webView: DraggableWKWebView!
    var opacity: CGFloat = 1.0
    var questionBuffer = ""

    // High-Resolution Latency Telemetry, Multi-Turn History & Streaming State
    var solveStartTime: Date?
    var isSolving: Bool = false
    var streamingBuffer = ""
    var isAwaitingStreamDOM = false
    var pendingFinalRender: (() -> Void)?
    var conversationHistory: [(mode: Mode, turn: ConversationTurn)] = []
    let maxHistoryTurnsPerMode = 10 // 5 user/model pairs per mode

    // Explicit Manual Modes (Opt + 1 / 2 / 3)
    enum Mode {
        case coding, systemDesign, behavioralProjects

        var color: CGColor {
            let d = AppDelegate.isDaylightTheme()
            switch self {
            case .coding:             return (d ? NSColor(red: 0.05, green: 0.55, blue: 0.90, alpha: 0.90) : NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95)).cgColor
            case .systemDesign:       return (d ? NSColor(red: 0.50, green: 0.25, blue: 0.85, alpha: 0.90) : NSColor(red: 0.65, green: 0.33, blue: 0.97, alpha: 0.95)).cgColor
            case .behavioralProjects: return (d ? NSColor(red: 0.88, green: 0.20, blue: 0.35, alpha: 0.90) : NSColor(red: 0.96, green: 0.25, blue: 0.37, alpha: 0.95)).cgColor
            }
        }

        var label: String {
            switch self {
            case .coding: return "Coding / DSA"
            case .systemDesign: return "System Design (ASCII & Scaled Architecture)"
            case .behavioralProjects: return "Behavioral, Projects & Concepts"
            }
        }

        var tag: String {
            switch self {
            case .coding: return "CODING / DSA"
            case .systemDesign: return "SYSTEM DESIGN"
            case .behavioralProjects: return "BEHAVIORAL & PROJECTS"
            }
        }

        var cssRGB: String {
            let d = AppDelegate.isDaylightTheme()
            switch self {
            case .coding:             return d ? "2, 132, 199" : "56, 189, 248"
            case .systemDesign:       return d ? "124, 58, 237" : "192, 132, 252"
            case .behavioralProjects: return d ? "225, 29, 72" : "251, 113, 133"
            }
        }
    }

    var currentMode: Mode = .behavioralProjects

    func switchMode(_ mode: Mode) {
        currentMode = mode
        print("🔀 Mode Switched: \(mode.label)")
        updateBorder()
        if !isSolving && !isSessionRecording {
            renderIdleHUD()
        } else if isSessionRecording && !isSolving && !hasShownAnswer {
            renderRecordingHUD()
        } else if !isSolving {
            // Keep visible answer intact during continuous listening; update header title + badge color in place
            let rgb = mode.cssRGB
            let badgeStyle = modeBadgeStyle(for: mode)
            let js = """
            (function(){
                var b = document.getElementById('brand-title');
                if (b) b.setAttribute('style', 'color: rgb(\(rgb));');
                var m = document.getElementById('mode-badge');
                if (m) { m.textContent = '\(mode.tag)'; m.setAttribute('style', '\(badgeStyle)'); }
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // Continuous Session Listening State (Option B: 1-hr rolling background transcript)
    var isSessionRecording: Bool = false
    var hasShownAnswer: Bool = false
    var isAudioListening = true
    var speechDuration: Double = 0
    var silenceDuration: Double = 0
    var audioStream: SCStream?
    var audioSamples: [Float] = []
    var preRollBuffer: [Float] = []
    let audioQueue = DispatchQueue(label: "com.swikar.audio.q", qos: .userInteractive)
    let whisperQueue = DispatchQueue(label: "com.swikar.whisper.q", qos: .userInitiated)
    let transcriptQueue = DispatchQueue(label: "com.swikar.transcript.q")
    var earlierSessionTranscript: String = ""
    var pendingTurnTranscript: String = ""
    var transcriptEpoch: UInt64 = 0
    let maxEarlierTranscriptChars = 40_000
    let maxCodingEarlierTranscriptChars = 2_500
    var chunkTimer: DispatchSourceTimer?
    var solveCount: Int = 0

    var isScreenWatching = false
    var isSyncingModels = false
    var lastModelSyncStatus: String = ""
    var lastScreenText: String = ""
    var capturedPageImages: [Data] = []
    var capturedPageOCR: String = ""
    var lastCapturedImageHash: Int?
    let maxCapturedPages = 6
    let maxCapturedOCRChars = 25_000
    var viewCounter: Int = 1
    var screenWatchTimer: DispatchSourceTimer?
    var autoWatchEpoch: UInt64 = 0
    var isAutoWatchBusy: Bool = false
    var lastWatchTickThumb: [UInt8]? = nil
    var lastSavedWatchThumb: [UInt8]? = nil
    var autoCapturedViewCount: Int = 0
    var screenDebounceWorkItem: DispatchWorkItem?
    let visionQueue = DispatchQueue(label: "com.swikar.vision.diff", qos: .userInteractive)

    // ========================================================================
    // Lifecycle Initialization
    // ========================================================================
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let s = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let startX = floor(s.midX)
        let rightRect = NSRect(x: startX, y: s.minY, width: s.maxX - startX, height: s.height)
        panel = SpatialPanel(rect: rightRect)
        panel.setFrame(rightRect, display: true)
        panel.alphaValue = opacity
        updateBorder()

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.userContentController.add(self, name: "modelSync")

        webView = DraggableWKWebView(frame: panel.contentView!.bounds, configuration: cfg)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground") // Transparent window backing
        panel.contentView?.addSubview(webView)

        setupHotkeys()
        renderIdleHUD()
        panel.orderFront(nil)

        // Hands-Free Sentinel Boot: Auto-start audio tap (Mode locked to Behavioral, Projects & Concepts default)
        startAudioCapture()
        startScreenWatcher()
        let activeModel = GeminiRESTEngine.resolvedPreferredModel()
        print("🚀 CortexGlass Online: Direct Gemini REST Engine ACTIVE (\(activeModel)). Mode: \(currentMode.label)")
        print("☀️  Theme Engine: Locked to Daylight (Light Glass) permanently")
        print("🖱️  Mouse Control: Drag top header to move, drag edges to resize, trackpad to scroll (Zero CoderPad Focus Loss)")
        print("⌨️  Hotkeys: Opt+S (Continuous Listen / Stitch), Opt+Return (Solve), Opt+1/2/3 (Modes), Opt+Down/Up (Scroll), Opt+Left/Right (Move), Opt+[/] (Resize), Opt+R (Reset), Opt+Q (Quit)")
    }

    // Dynamic Border Visual Feedback:
    func updateBorder() {
        let isDaylight = AppDelegate.isDaylightTheme()
        if isSessionRecording && !hasShownAnswer {
            panel.contentView?.layer?.borderColor = isDaylight ?
                NSColor(red: 0.88, green: 0.20, blue: 0.15, alpha: 1.0).cgColor :
                NSColor(red: 0.95, green: 0.35, blue: 0.15, alpha: 1.0).cgColor // ACTIVE INITIAL RECORDING
            panel.contentView?.layer?.borderWidth = 2.5
        } else if isSolving {
            panel.contentView?.layer?.borderColor = isDaylight ?
                NSColor(red: 0.85, green: 0.60, blue: 0.05, alpha: 1.0).cgColor :
                NSColor(red: 1.0, green: 0.78, blue: 0.15, alpha: 1.0).cgColor // SOLVING
            panel.contentView?.layer?.borderWidth = 2.5
        } else if !panel.isInteractive {
            // Locked click-through mode: subtle semi-transparent border
            panel.contentView?.layer?.borderColor = isDaylight ?
                NSColor(red: 0.60, green: 0.65, blue: 0.75, alpha: 0.45).cgColor :
                NSColor(red: 0.40, green: 0.45, blue: 0.55, alpha: 0.45).cgColor
            panel.contentView?.layer?.borderWidth = 1.5
        } else {
            // Default interactive mouse control: Mode color (Daylight Sky Blue, etc.)
            panel.contentView?.layer?.borderColor = currentMode.color
            panel.contentView?.layer?.borderWidth = 2.0
        }
    }

    // Option + I : Toggle mouse interactivity, dragging, and resizing (Zero CoderPad Focus Loss)
    func toggleInteractive() {
        panel.isInteractive.toggle()
        panel.ignoresMouseEvents = !panel.isInteractive
        updateBorder()
        print(panel.isInteractive ? "🖱️ Mouse Control ACTIVE (Zero Focus Theft: CoderPad remains 100% focused)" : "🔒 Locked Stealth Click-Through Active")
    }

    // Option + R : Reset session buffers, 1-hr transcript, multi-turn history, stop continuous listening & clear HUD
    func resetRound() {
        GeminiRESTEngine.shared.cancel()
        stopChunkTimer()
        stopScreenWatchTimer()
        autoWatchEpoch &+= 1
        isAutoWatchBusy = false
        questionBuffer = ""
        isSessionRecording = false
        hasShownAnswer = false
        isSolving = false
        solveStartTime = nil
        solveCount = 0
        streamingBuffer = ""
        isAwaitingStreamDOM = false
        pendingFinalRender = nil
        conversationHistory.removeAll()
        transcriptQueue.sync {
            transcriptEpoch &+= 1
            earlierSessionTranscript = ""
            pendingTurnTranscript = ""
        }
        audioQueue.sync {
            audioSamples.removeAll()
            preRollBuffer.removeAll()
            speechDuration = 0
            silenceDuration = 0
        }
        lastScreenText = ""
        capturedPageImages.removeAll()
        capturedPageOCR = ""
        lastCapturedImageHash = nil
        lastWatchTickThumb = nil
        lastSavedWatchThumb = nil
        viewCounter = 1
        autoCapturedViewCount = 0
        screenDebounceWorkItem?.cancel()
        if let files = try? FileManager.default.contentsOfDirectory(atPath: "/tmp") {
            for f in files where f.hasPrefix("cortex_audio_") && f.hasSuffix(".wav") {
                try? FileManager.default.removeItem(atPath: "/tmp/\(f)")
            }
        }

        renderIdleHUD()
        print("🔄 Session context, 1-hr transcript, conversation history, audio buffers, and screen caches cleanly purged.")
        updateBorder()
    }

    func modeHistory(for mode: Mode) -> [ConversationTurn] {
        return conversationHistory.filter { $0.mode == mode }.map { $0.turn }
    }

    func modeSolveCount(for mode: Mode) -> Int {
        return conversationHistory.filter { $0.mode == mode && $0.turn.role == "user" }.count
    }

    func appendConversationPair(mode: Mode, userText: String, modelText: String) {
        conversationHistory.append((mode: mode, turn: ConversationTurn(role: "user", text: userText)))
        conversationHistory.append((mode: mode, turn: ConversationTurn(role: "model", text: modelText)))

        // Bound history per mode so payloads remain lean across long interviews
        let modeIndices = conversationHistory.indices.filter { conversationHistory[$0].mode == mode }
        let overflow = modeIndices.count - maxHistoryTurnsPerMode
        if overflow > 0 {
            let removeSet = Set(modeIndices.prefix(overflow))
            conversationHistory = conversationHistory.enumerated().compactMap { removeSet.contains($0.offset) ? nil : $0.element }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if isAwaitingStreamDOM {
            isAwaitingStreamDOM = false
            if let finalize = pendingFinalRender {
                pendingFinalRender = nil
                finalize()
            } else if !streamingBuffer.isEmpty {
                setStreamText(streamingBuffer)
            }
        }
    }

    func loadContextVault() -> String {
        let mdPath = NSString(string: "~/.config/overlay/ContextVault.md").expandingTildeInPath
        if let t = try? String(contentsOfFile: mdPath, encoding: .utf8), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return t
        }
        let txtPath = NSString(string: "~/.config/overlay/ContextVault.txt").expandingTildeInPath
        return (try? String(contentsOfFile: txtPath, encoding: .utf8)) ?? ""
    }

    // ========================================================================
    // 5. Autonomous Audio Tap Engine (ScreenCaptureKit System Audio Stream)
    // ========================================================================
    func startAudioCapture() {
        guard audioStream == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            print("⚠️ Screen & System Audio Access not granted in System Settings. Enable in System Settings -> Privacy & Security -> Screen & System Audio Recording.")
            return
        }
        Task {
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let d = c.displays.first else { return }
                let myPID = ProcessInfo.processInfo.processIdentifier
                let f = SCContentFilter(display: d, excludingWindows: c.windows.filter { $0.owningApplication?.processID == myPID })

                let cfg = SCStreamConfiguration()
                cfg.capturesAudio = true
                cfg.sampleRate = 16000
                cfg.channelCount = 1
                cfg.excludesCurrentProcessAudio = true
                cfg.width = 100
                cfg.height = 100
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)

                let s = SCStream(filter: f, configuration: cfg, delegate: nil)
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
                try await s.startCapture()
                self.audioStream = s
                print("🎙️ System Audio Tap Engaged (Capturing Remote Audio Stream).")
            } catch {
                print("❌ Audio Stream Error: \(error)")
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, isAudioListening,
              let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return }

        var bb: CMBlockBuffer?
        var abl = AudioBufferList()
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb, bufferListSizeNeededOut: nil, bufferListOut: &abl,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: 0, blockBufferOut: &bb
        ) == noErr else { return }

        var chunk: [Float] = []
        for b in UnsafeMutableAudioBufferListPointer(&abl) {
            guard let d = b.mData else { continue }
            if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
                chunk.append(contentsOf: UnsafeBufferPointer(start: d.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4))
            } else if asbd.mBitsPerChannel == 16 {
                let p = d.assumingMemoryBound(to: Int16.self)
                for i in 0..<(Int(b.mDataByteSize) / 2) { chunk.append(Float(p[i]) / 32768.0) }
            }
        }
        guard !chunk.isEmpty else { return }

        if isSessionRecording {
            let dur = Double(chunk.count) / 16000.0
            speechDuration += dur
            audioSamples.append(contentsOf: chunk)
            let maxSamples = 16000 * 600
            if audioSamples.count > maxSamples {
                audioSamples.removeFirst(audioSamples.count - maxSamples)
            }
        } else {
            preRollBuffer.append(contentsOf: chunk)
            if preRollBuffer.count > 160000 {
                preRollBuffer.removeFirst(preRollBuffer.count - 160000)
            }
        }
    }

    nonisolated static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        return sqrtf(sumSq / Float(samples.count))
    }

    nonisolated static func trimTranscript(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let suffix = String(text.suffix(maxChars))
        if let nl = suffix.firstIndex(of: "\n") {
            return String(suffix[suffix.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let sp = suffix.firstIndex(of: " ") {
            return String(suffix[suffix.index(after: sp)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return suffix
    }

    func startChunkTimer() {
        stopChunkTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 30.0, repeating: 30.0)
        timer.setEventHandler { [weak self] in
            self?.flushBackgroundAudioChunk()
        }
        chunkTimer = timer
        timer.resume()
    }

    func stopChunkTimer() {
        chunkTimer?.cancel()
        chunkTimer = nil
    }

    func flushBackgroundAudioChunk() {
        guard isSessionRecording, !isSolving else { return }
        var chunk: [Float] = []
        audioQueue.sync {
            guard self.audioSamples.count >= 16000 * 5 else { return }
            chunk = self.audioSamples
            self.audioSamples.removeAll()
        }
        guard !chunk.isEmpty else { return }
        // RMS silence gate: skip silent stretches (e.g., solo assessments) — 0% CPU, zero phantom text
        guard AppDelegate.computeRMS(chunk) >= 0.005 else { return }
        let epoch = transcriptQueue.sync { self.transcriptEpoch }

        whisperQueue.async { [weak self] in
            guard let self = self else { return }
            let text = AppDelegate.transcribeSamples(chunk)
            guard !text.isEmpty else { return }
            self.transcriptQueue.sync {
                guard self.transcriptEpoch == epoch else { return }
                let joined = self.pendingTurnTranscript.isEmpty ? text : "\(self.pendingTurnTranscript) \(text)"
                self.pendingTurnTranscript = AppDelegate.trimTranscript(joined, maxChars: self.maxEarlierTranscriptChars)
            }
            print("📝 Background chunk transcribed (\(text.count) chars)")
        }
    }

    nonisolated static func transcribeSamples(_ samples: [Float]) -> String {
        var pcm = Data()
        pcm.reserveCapacity(samples.count * 2)
        for s in samples {
            let iv = Int16(max(-1.0, min(1.0, s)) * 32767.0).littleEndian
            withUnsafeBytes(of: iv) { pcm.append(contentsOf: $0) }
        }

        let tmpPath = "/tmp/cortex_audio_\(UUID().uuidString).wav"
        let tmpURL = URL(fileURLWithPath: tmpPath)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let wav = makeWav(size: pcm.count) + pcm
        try? wav.write(to: tmpURL)

        let whisperPaths = [
            "/usr/local/bin/whisper-engine/whisper-cli",
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli"
        ]
        let whisperBin = whisperPaths.first { FileManager.default.fileExists(atPath: $0) } ?? "/opt/homebrew/bin/whisper-cli"

        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        let modelPaths = [
            "\(homeDir)/.config/overlay/whisper/ggml-large-v3-turbo-q5_0.bin",
            "\(homeDir)/.config/overlay/whisper/ggml-small.en.bin",
            "/usr/local/bin/whisper-engine/ggml-large-v3-turbo-q5_0.bin",
            "/usr/local/bin/whisper-engine/ggml-small.en.bin",
            "/usr/local/bin/whisper-engine/ggml-base.en.bin",
            "/opt/homebrew/share/whisper-cpp/models/ggml-base.en.bin"
        ]
        let modelBin = modelPaths.first { FileManager.default.fileExists(atPath: $0) } ?? "/usr/local/bin/whisper-engine/ggml-base.en.bin"
        let techPrompt = "Software engineering interview: Python, Java, SQL, Kafka, Redis, PostgreSQL, Kubernetes, Docker, gRPC, REST API, microservices, sharding, replication, idempotency, rate limiter, outbox, DLQ, p99 latency, throughput, Big-O, hash map, binary tree, sliding window, LeetCode, AWS, GCP, LLM, RAG, vLLM."

        let p = Process()
        p.executableURL = URL(fileURLWithPath: whisperBin)
        p.arguments = ["-m", modelBin, "-f", tmpPath, "-l", "en", "--no-timestamps", "-nt", "-t", "8", "--prompt", techPrompt]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()

        guard (try? p.run()) != nil else { return "" }
        p.waitUntilExit()

        guard let txt = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) else { return "" }
        let cleaned = txt
            .replacingOccurrences(of: "[BLANK_AUDIO]", with: "")
            .replacingOccurrences(of: "[silence]", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "(silence)", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "[music]", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let low = cleaned.lowercased()
        let junk: Set<String> = ["you", "you.", "thank you", "thank you.", "thanks for watching.", "bye.", ".", "(no audio)"]
        if low.isEmpty || junk.contains(low) || low.contains("software engineering interview: python, java") {
            return ""
        }
        return cleaned
    }

    nonisolated static func makeWav(size: Int) -> Data {
        var h = Data("RIFF".utf8); var s = UInt32(36 + size).littleEndian; h.append(Data(bytes: &s, count: 4))
        h.append(Data("WAVEfmt ".utf8)); var ss: UInt32 = 16, f: UInt16 = 1, ch: UInt16 = 1, sr: UInt32 = 16000
        var br: UInt32 = 32000, ba: UInt16 = 2, bp: UInt16 = 16, ds = UInt32(size).littleEndian
        h.append(Data(bytes: &ss, count: 4)); h.append(Data(bytes: &f, count: 2)); h.append(Data(bytes: &ch, count: 2))
        h.append(Data(bytes: &sr, count: 4)); h.append(Data(bytes: &br, count: 4)); h.append(Data(bytes: &ba, count: 2))
        h.append(Data(bytes: &bp, count: 2)); h.append(Data("data".utf8)); h.append(Data(bytes: &ds, count: 4))
        return h
    }

    // ========================================================================
    // 6. Multimodal Screen Capture (Layout-Sorted Vision OCR + Downscaled JPEG)
    // ========================================================================
    struct ScreenSnapshot: Sendable {
        let ocrText: String
        let jpegData: Data?
        let lineCount: Int
    }

    nonisolated private static let hudScrubKeywords = [
        "cortexglass", "spatial hud", "spatialhud", "thought out loud", "what to say aloud", "python implementation", "exact python 3", "time & space complexity",
        "quick operational guide", "direct gemini rest", "opt + s", "opt + return"
    ]

    nonisolated static func encodeResizedJPEG(from cgImage: CGImage, maxLongEdge: CGFloat = 1440, quality: CGFloat = 0.72) -> Data? {
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let longEdge = max(srcW, srcH)
        let scale = longEdge > maxLongEdge ? (maxLongEdge / longEdge) : 1.0
        let dstW = max(1, Int((srcW * scale).rounded()))
        let dstH = max(1, Int((srcH * scale).rounded()))

        let targetImage: CGImage
        if scale < 1.0 {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: dstW,
                height: dstH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            guard let scaled = ctx.makeImage() else { return nil }
            targetImage = scaled
        } else {
            targetImage = cgImage
        }

        let rep = NSBitmapImageRep(cgImage: targetImage)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    nonisolated static func formatSortedOCR(results: [VNRecognizedTextObservation]) -> (text: String, lineCount: Int) {
        let items: [(text: String, box: CGRect)] = results.compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            let lower = text.lowercased()
            if hudScrubKeywords.contains(where: { lower.contains($0) }) { return nil }
            return (text, obs.boundingBox)
        }
        guard !items.isEmpty else { return ("", 0) }

        func formatPane(_ paneItems: [(text: String, box: CGRect)]) -> [String] {
            guard !paneItems.isEmpty else { return [] }
            let baseX = paneItems.map { $0.box.minX }.min() ?? 0.0
            let sortedTopDown = paneItems.sorted { a, b in
                if abs(a.box.midY - b.box.midY) > 0.012 { return a.box.midY > b.box.midY }
                return a.box.minX < b.box.minX
            }

            // Group observations sharing the same horizontal row, then emit with relative indentation
            var rows: [[(text: String, box: CGRect)]] = []
            for item in sortedTopDown {
                if let lastRowIdx = rows.indices.last,
                   let refY = rows[lastRowIdx].first?.box.midY,
                   abs(refY - item.box.midY) <= 0.012 {
                    rows[lastRowIdx].append(item)
                } else {
                    rows.append([item])
                }
            }

            return rows.map { row in
                let ordered = row.sorted { $0.box.minX < $1.box.minX }
                let leadX = ordered.first?.box.minX ?? baseX
                let indentCount = min(24, Int(max(0, (leadX - baseX) / 0.012)))
                let indent = String(repeating: " ", count: indentCount)
                return indent + ordered.map { $0.text }.joined(separator: "   ")
            }
        }

        // Detect clean 2-column split-pane layouts (e.g., CoderPad / LeetCode)
        let spanning = items.filter { $0.box.minX < 0.40 && $0.box.maxX > 0.56 }.count
        let leftItems = items.filter { $0.box.midX < 0.48 }
        let rightItems = items.filter { $0.box.midX >= 0.48 }

        let lines: [String]
        if leftItems.count >= 4 && rightItems.count >= 4 && Double(spanning) / Double(items.count) < 0.10 {
            let leftLines = formatPane(leftItems)
            let rightLines = formatPane(rightItems)
            lines = ["[LEFT PANE]"] + leftLines + ["", "[RIGHT PANE]"] + rightLines
        } else {
            lines = formatPane(items)
        }

        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (joined, items.count)
    }

    nonisolated static func computeThumb(from cgImage: CGImage, w: Int = 64, h: Int = 36) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(
            data: &buf, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }

    nonisolated static func thumbMAD(_ a: [UInt8], _ b: [UInt8]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 255.0 }
        var total = 0
        for i in 0..<a.count {
            total += abs(Int(a[i]) - Int(b[i]))
        }
        return Float(total) / Float(a.count)
    }

    func captureScreenContext(hidePanel: Bool = true) async -> ScreenSnapshot {
        guard CGPreflightScreenCaptureAccess() else {
            print("⚠️ Screen recording permission not yet granted in System Settings.")
            return ScreenSnapshot(ocrText: "", jpegData: nil, lineCount: 0)
        }

        // Manual Opt+S / Opt+Return hides alpha briefly for extra safety;
        // silent background Auto-Watch relies on sharingType=.none + excludingWindows (zero flicker!).
        var savedAlpha: CGFloat = 1.0
        if hidePanel {
            savedAlpha = await MainActor.run { () -> CGFloat in
                let current = self.panel.alphaValue
                self.panel.alphaValue = 0
                return current
            }
        }

        do {
            if hidePanel {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }

            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = c.displays.first else {
                if hidePanel { await MainActor.run { self.panel.alphaValue = savedAlpha } }
                return ScreenSnapshot(ocrText: "", jpegData: nil, lineCount: 0)
            }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let f = SCContentFilter(display: d, excludingWindows: c.windows.filter { $0.owningApplication?.processID == myPID })

            let cfg = SCStreamConfiguration()
            cfg.width = Int(d.width)
            cfg.height = Int(d.height)
            cfg.showsCursor = false

            let img = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)

            if hidePanel {
                await MainActor.run {
                    self.panel.alphaValue = savedAlpha
                }
            }

            let jpegData = AppDelegate.encodeResizedJPEG(from: img)

            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: img, options: [:]).perform([req])

            let formatted = AppDelegate.formatSortedOCR(results: req.results ?? [])
            return ScreenSnapshot(ocrText: formatted.text, jpegData: jpegData, lineCount: formatted.lineCount)
        } catch {
            if hidePanel {
                await MainActor.run {
                    self.panel.alphaValue = savedAlpha
                }
            }
            return ScreenSnapshot(ocrText: "", jpegData: nil, lineCount: 0)
        }
    }

    func startScreenWatchTimer() {
        stopScreenWatchTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 2.5, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.tickAutoScreenWatch()
            }
        }
        screenWatchTimer = timer
        timer.resume()
    }

    func stopScreenWatchTimer() {
        screenWatchTimer?.cancel()
        screenWatchTimer = nil
    }

    @MainActor
    private func tickAutoScreenWatch() async {
        // Scoped strictly to Opt + 2 (Coding / Repo Bug-Fix) while continuous listening is ON and idle.
        guard isSessionRecording, currentMode == .coding, !isSolving, !isAutoWatchBusy else { return }
        guard CGPreflightScreenCaptureAccess() else { return }
        isAutoWatchBusy = true
        let epoch = autoWatchEpoch
        defer { isAutoWatchBusy = false }

        do {
            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = c.displays.first else { return }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let f = SCContentFilter(display: d, excludingWindows: c.windows.filter { $0.owningApplication?.processID == myPID })
            let cfg = SCStreamConfiguration()
            cfg.width = Int(d.width)
            cfg.height = Int(d.height)
            cfg.showsCursor = false

            // Zero-flicker frame grab (relies on sharingType=.none + excludingWindows; verified 0 px on macOS 27.3.1)
            let img = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
            guard self.autoWatchEpoch == epoch, self.isSessionRecording, self.currentMode == .coding, !self.isSolving else { return }

            guard let thumb = AppDelegate.computeThumb(from: img) else { return }
            let prevTick = self.lastWatchTickThumb
            self.lastWatchTickThumb = thumb

            // 1. Wait for screen to settle (ignore mid-scroll / animations / tab switch blur)
            if let prev = prevTick {
                let tickDiff = AppDelegate.thumbMAD(prev, thumb)
                if tickDiff > 2.5 {
                    return
                }
            } else {
                // First tick establishes baseline without double-capturing startup screen
                self.lastSavedWatchThumb = thumb
                return
            }

            // 2. Skip unchanged screens (blinking cursor, clock, minor keystrokes)
            if let saved = self.lastSavedWatchThumb {
                let savedDiff = AppDelegate.thumbMAD(saved, thumb)
                if savedDiff < 6.0 {
                    return
                }
            }

            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
            let formatted = AppDelegate.formatSortedOCR(results: req.results ?? [])
            guard formatted.lineCount >= 3, !formatted.text.isEmpty else { return }

            let jpegData = AppDelegate.encodeResizedJPEG(from: img)
            guard self.autoWatchEpoch == epoch, self.isSessionRecording, self.currentMode == .coding, !self.isSolving else { return }

            let prevLen = self.capturedPageOCR.count
            let prevImgs = self.capturedPageImages.count
            let snap = ScreenSnapshot(ocrText: formatted.text, jpegData: jpegData, lineCount: formatted.lineCount)
            self.appendCapturedSnapshot(snap)
            self.lastSavedWatchThumb = thumb

            if self.capturedPageOCR.count != prevLen || self.capturedPageImages.count != prevImgs {
                self.autoCapturedViewCount += 1
                if !self.hasShownAnswer && !self.isSolving {
                    self.renderRecordingHUD()
                } else {
                    let count = self.capturedPageImages.count
                    let liveSuffix = " • 🎙️ Live • 📸 \(count)p"
                    _ = try? await self.webView.evaluateJavaScript("(function(){var el=document.getElementById('footer-left'); if(el){var base=el.textContent.split(' • 🎙️ Live')[0]; el.textContent=base+'\(liveSuffix)';}})();")
                }
                print("👀 Auto-Watch captured view #\(self.viewCounter) (\(self.capturedPageImages.count)/\(self.maxCapturedPages) JPEGs, \(self.capturedPageOCR.count) chars OCR)")
            }
        } catch {
            // Silently ignore transient capture errors during background ticks
        }
    }

    func startScreenWatcher() {
        guard isScreenWatching else { return }
    }

    // ========================================================================
    // 7. Cognitive Technical Synthesis Engine (systemInstruction + User Turn)
    // ========================================================================
    func cardMeta(for mode: Mode) -> (card1: String, card2: String, card3: String, copyLabel: String, codeSubBadge: String) {
        switch mode {
        case .coding:
            return ("🗣️ Thought Out Loud", "💻 Python Implementation", "⏱️ TIME & SPACE COMPLEXITY", "Copy Code", "solution.py")
        case .systemDesign:
            return ("🧭 Speaking Cues", "🏗️ Step-by-Step ASCII Architecture", "⚖️ Core Choices & Trade-offs", "Copy Architecture", "architecture.txt")
        case .behavioralProjects:
            return ("🗣️ Opening Answer / Context", "⚡ Key Actions / Core Points", "📈 Outcome / Practical Takeaway", "Copy Notes", "snippet.txt")
        }
    }

    func buildSystemInstruction(mode: Mode) -> String {
        if mode == .coding {
            return """
            ROLE: Senior Software Engineer in a live technical coding interview (CoderPad, CodePair, or multi-file Python repo).
            LANGUAGE: Default to **Python 3** (matching existing class, method, and helper signatures; use another language only if explicitly shown or requested on screen/audio).
            STYLE: Write in clean first-person ("I"). Never output meta-commentary or dense essays.
            HUMAN-WRITABLE CODE RULE: Write straightforward, readable code (Python 3 by default) the way a real human engineer types live in an interview — clear variable names, simple `for`/`if`/`else` steps, standard library tools (`dict`, `set`, `list`, `deque`, `heapq`, `Counter`), and brief `#` (or `//`) comments on key steps. AVOID clever one-liners, nested comprehensions, walrus operators (`:=`), unnecessary classes/abstractions, obscure library tricks, or "AI code-golf". Still keep optimal (or clean practical) Big-O complexity.
            SKEPTICISM RULE: Be technically honest — do NOT blindly agree with a flawed idea or buggy snippet. Actively check subtle bugs (<= vs <, empty strings, self-match like substring == word, off-by-one, mutation) and hidden Python costs (string slicing s[i:j] is O(M) copy, `x in list` is O(N), repeated allocations).
            MULTI-TURN RULE: If prior turns exist and the latest message modifies the same problem/repo, patch only what changed instead of rewriting unchanged working code. If the screen/audio clearly switches to a completely different coding problem, solve the new problem cleanly from scratch.

            CRITICAL INSTRUCTION FOR "THOUGHT OUT LOUD":
            Format Section 1 as EXACTLY 3 clear bullet points (each starting with '- ', 1-2 punchy conversational sentences to speak aloud).

            ALWAYS OUTPUT EXACTLY THESE 3 MARKDOWN HEADERS:
            ### 1. THOUGHT OUT LOUD
            - **...:** ...
            - **...:** ...
            - **...:** ...

            ### 2. PYTHON IMPLEMENTATION
            ```python
            # Clean, minimal Python 3 solution or targeted patch matching existing repo helpers.
            ```

            ### 3. TIME & SPACE COMPLEXITY
            Time: O(...) | Space: O(...)
            """
        }

        var sys = """
        ROLE & TONE:
        You are my personal real-time technical copilot in a live high-stakes engineering interview.
        Write in FIRST PERSON ("I", "my team", "we") as a senior Staff Software / Database / AI-ML & Distributed Systems Engineer.
        Write clean, direct, conversational English for me to speak aloud immediately.
        NEVER write meta-commentary, introductory remarks, or academic lectures.
        MULTI-TURN RULE: When prior turns exist in this conversation, build directly on your earlier answer and only modify the relevant subsystem, trade-off, or follow-up point.
        ALWAYS output EXACTLY 3 sections headed by `### 1.`, `### 2.`, and `### 3.`.
        """

        if mode == .systemDesign {
            sys += """


            CORE SYSTEM DESIGN PATTERNS (recognize which 1-3 fit, start with the simplest working tool, and do not over-engineer):
            1. Scaling Reads: Indexes/denormalize -> read replicas (watch lag) -> Redis cache (watch staleness/hot key) + CDN.
            2. Scaling Writes: Shard by access pattern (avoid hot shards like country); queue/batch/load-shed bursts.
            3. Contention (booking/bidding/last seat): Solve in ONE relational DB first (conditional update, row lock, or optimistic lock + retry); avoid splitting DBs prematurely.
            4. Large Blobs (video/files): Pre-signed S3 upload URL (chunked direct upload) + CDN signed download URL + S3 event notification to update DB.
            5. Long-Running Tasks (transcoding/reports): Return Job ID immediately -> queue + worker pool + retries/DLQ (stay synchronous if <200ms).
            6. Real-Time Updates (chat/progress): Start with polling -> SSE (1-way) -> WebSockets (2-way) + Pub/Sub (consistent routing for stateful docs).
            7. Multi-Step Workflows (hours/days): Durable workflow engine (Temporal / AWS Step Functions) instead of hand-rolled cron/status columns.
            8. Proximity Search (Uber/Yelp): Built-in geo index (PostGIS / Redis Geo / Elasticsearch geo); skip if <1,000 rows.

            KEY FUNDAMENTALS FOR FOLLOW-UPS (weave in ONLY the 1-2 that genuinely apply, phrased casually in first person — NEVER dump a textbook checklist or recite all of these):
            - Cache Stampede: If a hot key expires under heavy traffic, mention one refresher at a time (single-flight) or refreshing slightly early so Postgres doesn't get hammered.
            - Per-Operation Consistency: Never call the whole system "AP" — say which step MUST stay strictly consistent (payments, seats, inventory, privacy) vs. what can lag briefly (feeds, likes, search).
            - Consistent Hashing: Only if scaling nodes/shards or chat servers comes up — explain `hash % N` moves almost everything on resize, so a ring with virtual nodes keeps moves small.
            - API Pagination & Auth: Use cursor pagination (`timestamp`/`id`) on shifting feeds instead of page numbers; note JWT (no DB lookup, harder to revoke) vs. session ID (DB lookup, instant revoke) when relevant.
            - Data Model & Indexes: Default to normalized Postgres tables (denormalize only when big joins hurt); use B-tree for exact + range queries, hash for exact only, and compound indexes matching filter/sort order.
            - Numbers & Reconnects: Do quick round math only when it changes the design (`~100K sec/day`, `~1 ms` in-DC vs `tens of ms` cross-region, `~10K` indexed DB QPS vs `~100K+` Redis; don't shard just for 1-2 TB on disk). Add random jitter/backoff so dropped SSE/WebSocket clients don't slam one server at once.
            """
        } else if mode == .behavioralProjects {
            let vault = loadContextVault()
            if !vault.isEmpty {
                sys += "\n\nGROUND TRUTH CONTEXT (My technical career history, projects, and numbers):\n\(vault)"
            }
        }
        return sys
    }

    func buildUserPrompt(mode: Mode, spokenInput: String, earlierTranscript: String, screenContext: String, isFollowUp: Bool, imageCount: Int) -> String {
        let spokenBlock = spokenInput.isEmpty
            ? "NO NEW SPOKEN AUDIO CAPTURED FOR THIS TURN (rely on the screen state and prior conversation)."
            : "\"\(spokenInput)\""
        let scopedEarlier: String
        if mode == .coding {
            scopedEarlier = AppDelegate.trimTranscript(earlierTranscript, maxChars: maxCodingEarlierTranscriptChars)
        } else {
            scopedEarlier = earlierTranscript
        }
        let earlierBlock = scopedEarlier.isEmpty
            ? ""
            : "\nEARLIER INTERVIEW TRANSCRIPT (Context only — DO NOT re-answer old questions; use only for requirements, constraints, names, and continuity):\n\"\(scopedEarlier)\"\n"
        let screenBlock = screenContext.isEmpty ? "(No OCR text detected)" : screenContext
        let visionNote: String
        if imageCount > 1 {
            visionNote = "\nNOTE: \(imageCount) live screenshots are attached in capture order (page 1 first; latest screenshot is the current view). OCR views labeled `[VIEW N]` are chronological — if the same file appears more than once, trust the highest/newest VIEW number. Inspect screenshots directly for full problem statements, superscripts (e.g. 10^5), diagrams, whiteboard arrows, tables, indentation, highlighting, and error messages."
        } else if imageCount == 1 {
            visionNote = "\nNOTE: A live screenshot of the screen is attached alongside the OCR text. Inspect it directly for diagrams, whiteboard arrows, tables, superscripts, code indentation, highlighting, and error messages."
        } else {
            visionNote = ""
        }

        if mode == .coding {
            let label = isFollowUp ? "INTERVIEWER FOLLOW-UP QUERY" : "INTERVIEWER AUDIO"
            let bullets = isFollowUp
                ? """
                - **Follow-up / Root Cause:** Directly address the new constraint, failing test, or bug (push back plainly if a proposed idea is flawed).
                - **Targeted Patch:** Specify the exact function/lines to change reusing existing helpers (or full clean code if it is a brand-new problem).
                - **Discuss Aloud (or Built-in AI Prompt):** 1 natural collaborative check-in — OR, if an AI assistant chat pane is visible on screen, 1 short unbiased prompt I can ask it.
                """
                : """
                - **Approach / Root Cause:** Name the optimal approach (for a new problem), exact bug (for debugging/failing tests or `?` assertions), or real bottleneck incl. hidden Python slicing/lookup costs (for optimization).
                - **Mechanism & Edge Cases:** Core logic, helper reuse, and traps (<= vs <, empty inputs, duplicates, self-matches, mutation).
                - **Discuss Aloud (or Built-in AI Prompt):** 1 natural collaborative question confirming alignment — OR, if an AI assistant chat pane is visible on screen, 1 short unbiased prompt I can ask it.
                """
            let codeHint = isFollowUp
                ? "# Only the modified function/lines (or full solution if a new problem)"
                : "# Clean Python 3 solution OR minimal targeted patch reusing existing repo helpers"
            return """
            \(isFollowUp ? "FOLLOW-UP OR NEW CODING TURN." : "AUTO-DETECT CODING TASK (New Problem / Bug Fix / Optimization / Code Review).")
            \(earlierBlock)\(label):
            \(spokenBlock)

            CURRENT SCREEN / CODERPAD / REPO OCR:
            \(screenBlock)\(visionNote)

            AUTO-DETECT TASK TYPE:
            - **New DSA / LeetCode problem:** Optimal, minimal Python 3 solution matching the signature (unless another language is explicitly shown or requested on screen/audio).
            - **Debug / Fix existing repo or failing test (incl. `?` expected values):** Pinpoint the exact root cause and output only the minimal targeted patch preserving existing class/helper names.
            - **Optimize slow / failing scale test:** Call out the real bottleneck (e.g., Python slicing s[i:j] O(M), `in list` O(N)), implement the faster version reusing existing helpers, and show `Old: O(...) -> New: O(...)` in Section 3.
            - **Code review / AI-assisted round:** Summarize in 1-2 crisp sentences, flag real flaws honestly, and give 1 short unbiased prompt for the built-in AI only if a chat pane is visible.

            REQUIRED BULLET STRUCTURE FOR SECTION 1:
            \(bullets)

            OUTPUT EXACTLY:
            ### 1. THOUGHT OUT LOUD
            ### 2. PYTHON IMPLEMENTATION
            ```python
            \(codeHint)
            ```
            ### 3. TIME & SPACE COMPLEXITY
            Time: O(...) | Space: O(...)
            """
        }

        switch mode {
        case .coding:
            return ""
        case .systemDesign:
            if isFollowUp {
                return """
                FOLLOW-UP / AMENDMENT TO PREVIOUS SYSTEM DESIGN.
                \(earlierBlock)INTERVIEWER UPDATE (answer THIS): \(spokenBlock)
                CURRENT SCREEN CONTEXT:
                \(screenBlock)\(visionNote)

                STYLE RULE:
                Keep it simple, practical, and easy to defend aloud in a 6+ YoE interview.
                Avoid unnecessary buzzwords (e.g., Envoy sidecar, Lua scripts, exotic consensus algorithms) unless the interviewer explicitly asked about them.

                OUTPUT EXACTLY:
                ### 1. DIRECT AMENDMENT (Read Aloud)
                2 short first-person sentences directly answering the follow-up in plain English.

                ### 2. UPDATED ASCII ARCHITECTURE
                ```
                # Keep ALL diagram lines <= 62 chars wide. Number arrows (1), (2), (3)... matching FLOW exactly.
                # Right below the diagram (inside the same code block), put a blank line, then plain literal "FLOW:",
                # then 1 bullet per changed/key step written as a natural first-person problem -> solution bridge (1-2 casual spoken sentences, NO textbook phrasing).
                # Keep EVERY step title to MAX 2 words (no "&", "/", or "+" joining extra words):
                #
                # FLOW:
                # - **(1) Two Words:** Since X happens now, I'll change/add Y so Z doesn't break.
                ```

                ### 3. KEY TRADE-OFFS (Short Bullets)
                4 crisp bullets (1-2 lines each, plain English, MAX 2 words per bold label):
                - **What Changes:** ...
                - **Async Impact:** ...
                - **Key Benefit:** ...
                - **Main Risk:** ...
                """
            }
            return """
            \(earlierBlock)SYSTEM DESIGN SCENARIO (answer THIS): \(spokenBlock)
            SCREEN CONTEXT:
            \(screenBlock)\(visionNote)

            STYLE RULE (PRO LEVEL — CLEAR, PRACTICAL, NOT TOO SHORT & NOT OVER-ENGINEERED):
            - Aim for a solid Senior/Staff 6+ YoE interview answer: real production tools (**Kafka**, Postgres, Redis, Elasticsearch/OpenSearch, S3/CDN, SQS/DLQ where they genuinely fit), NOT vague labels like generic "Event Bus".
            - Realistic retail/production scale (e.g., 10k-50k read RPS / 5k-10k write TPS, honest rough math).
            - **CONSISTENCY CHECK (CRITICAL):** Your scale numbers MUST match your DB choice! NEVER claim a single Postgres instance handles `50k` write TPS or waits until `10 TB` to shard if write/hot-row contention breaks first. Either scope writes realistically (e.g., `5k-10k` TPS) AND name hot-SKU row contention, OR shard by `store_id`/`region`/key buckets upfront.
            - **NUMBERING MATCH:** Every `(N)` bullet in `FLOW:` MUST match an `(N)` label actually drawn in the ASCII diagram (zero orphan numbers).
            - AVOID baiting obscure deep-dives with buzzwords you don't need (NO Envoy sidecar, Lua scripts, CRDTs, gossip protocol unless asked).
            - Whenever you mention a DB mechanism (like `SELECT FOR UPDATE`, conditional `UPDATE`, outbox, or idempotency key), explain it in 1 plain-English phrase so it's immediately understandable aloud.
            - **NATURAL SPOKEN TONE:** Card 1 gives SHORT keyword cues so I speak in my own voice (NO teleprompter paragraphs!). `FLOW:` and Card 3 stay conversational first-person **problem → solution bridges** — AVOID stiff textbook phrasing like *"is used for asynchronous event-driven decoupling"*, *"cache-aside pattern reduces database load"*, or *"horizontally partitioned for high write throughput"*.

            OUTPUT EXACTLY:
            ### 1. SPEAKING CUES
            EXACTLY 7 ultra-short **noun/keyword cue lines** (NO full sentences or paragraphs to read word-for-word — use short `·` and `→` chips so I glance for 0.5s and explain in my own words!). Assumptions MUST match Section 2's ASCII diagram:
            - **Scope:** scale · read/write TPS · consistency priority · 1-2 diagram-matched assumptions
            - **Spine:** Client → Gateway → Core Service → Primary DB
            - **State:** cache/index · key/idempotency guard · atomic write · error code
            - **Async:** outbox/queue → Kafka (`partition_key`) → consumers/DLQ
            - **Guard:** locking/limits · fail-open vs fail-closed · what stays up
            - **Trade-off:** chosen priority > cost · exact trigger to shard/scale
            - **Watch out:** *what breaks first under pushback* → 1-phrase defense

            ### 2. STEP-BY-STEP ASCII ARCHITECTURE
            Draw a clean, airy, easy-to-scan top-to-bottom ASCII diagram (ALL diagram lines <= 62 chars wide so nothing wraps) with:
            - Every main component clearly wrapped in `[ Component Name ]` with blank `|` spacer lines above/below so boxes never feel cramped.
            - Short plain-English action text on each numbered arrow (`(1) HTTPS checkout + idempotency key`, `(2) Read hot cache (~1ms)`, `(5a) Atomic UPDATE (qty >= 1)`) — descriptive enough to understand at a glance, NO diagonal `\\` slashes or tangled crossings.
            - Explicit Allow vs Reject branch (e.g., Sold Out `409` / `429`) and **Kafka** (with partition key) -> downstream consumers + DLQ where async updates apply.
            Right below the diagram (inside the SAME code block), leave 1 blank line, write plain literal `FLOW:` (NO `**` around `FLOW:` and NO closing triple-backticks before `FLOW:`), and add 1 natural first-person **problem → solution** bullet per numbered step (`- **(N) Short Title:** Since ..., I'll ... so ...`). Keep EVERY step title to **MAX 2 words** (e.g., `API Gateway`, `Redis Read`, `Atomic Write` — no `&`, `/`, or `+` stuffing extra words).
            ```
            [ Client (Web / App / POS) ]
               |
               | (1) HTTPS request + idempotency key
               v
            [ API Gateway ]
               |
               | (2) Check hot cache (~1ms) -----> [ Redis Cache ]
               |                                       |
               |                                       | (3) Cache miss
               |                                       v
               |                                   [ Read Replica / ES ]
               |
               | (4) Validate & reserve item
               v
            [ Core Service ]
               |
               | (5a) Atomic UPDATE (qty >= 1) --> [ Postgres Primary ]
               |                                       |
               | (5b) 0 rows left -> 409 Sold Out      | (6) Same-TX outbox
               v                                       v
            [ Error Response ]                     [ Outbox Relay ]
                                                       |
                                                       | (7) Key: sku_id
                                                       v
                                                   [ Kafka Cluster ]
                                                       |
                                                       | (8) Async + DLQ
                                                       v
                                                   [ Search / Alerts ]

            FLOW:
            - **(1) API Gateway:** First, requests hit the API Gateway with an idempotency key so retries never double-charge or double-deduct stock.
            - **(2) Redis Read:** Since way more people browse than buy, I'll put Redis in front (~1ms reads) so the primary DB doesn't get hammered.
            - **(3) Cache Miss:** If Redis misses, we fetch from the read replica or Elasticsearch and cache it with a short TTL so the next view is fast.
            - **(4) Core Service:** Next, the service validates the checkout payload and routes the write cleanly to Postgres.
            - **(5a) Atomic Write:** To stop two buyers grabbing the last unit, I'll run one conditional `UPDATE ... SET qty = qty - 1 WHERE qty >= 1` in Postgres so only one succeeds.
            - **(5b) Clear Reject:** If zero rows are affected, we immediately return `409 Sold Out` instead of leaving the user hanging.
            - **(6) Outbox Relay:** So Postgres and Kafka never drift out of sync, I'll write the event into an outbox table in the same DB transaction and let a relay publish it.
            - **(7) Kafka Topic:** The relay publishes to Kafka keyed by `sku_id` so every update for one item stays in exact order.
            - **(8) Async Consumers:** Background workers update search, alerts, and analytics off the hot path — and anything that keeps failing goes to a DLQ.
            ```

            ### 3. CORE CHOICES & TRADE-OFFS
            5 crisp, conversational bullets (1-2 lines each, plain English saying what we chose and what we give up, MAX 2 words per bold label — no `&`, `/`, or `+`):
            - **Data Guard:** Which DB owns truth + exact plain-English guard (conditional update, row lock, or idempotency key) and why.
            - **Storage Scale:** Partition/index keys, Redis key + TTL + rough capacity note (read/write ratio).
            - **Async Events:** Kafka (or SQS) topic/partition key, consumer groups, and how duplicate or out-of-order events are handled.
            - **Failure Mode:** Fail-open vs fail-closed, timeout/retry/DLQ fallback, and what stays up during a partial outage.
            - **Main Trade-off:** Clear pro vs con (e.g., strict accuracy vs latency, simplicity vs global scale).
            """

        case .behavioralProjects:
            if isFollowUp {
                return """
                FOLLOW-UP TO PREVIOUS BEHAVIORAL, PROJECT, OR CONCEPT DISCUSSION.
                \(earlierBlock)INTERVIEWER FOLLOW-UP (answer THIS): \(spokenBlock)
                SCREEN CONTEXT:
                \(screenBlock)\(visionNote)

                STYLE RULE:
                - Answer in plain, natural, conversational first-person English matching the follow-up intent (behavioral judgment, past project detail, or technical concept/scenario).
                - Keep light, realistic SWE context (e.g., latency SLA, API contract, release plan, trade-off), avoiding low-level plumbing/file-path jargon unless asked.
                - Use Ground Truth Context metrics ONLY when directly relevant and present — NEVER fabricate numbers, dollar figures, or timeline claims, and do NOT force unrelated banking metrics into general theory or another team's scenario.

                OUTPUT EXACTLY:
                ### 1. OPENING ANSWER / CONTEXT
                1-2 crisp, human first-person sentences directly answering the follow-up.

                ### 2. KEY ACTIONS / CORE POINTS
                EXACTLY 3 short bullets (1-2 lines each, starting with '- '):
                - **Decision / Mechanism:** ...
                - **Collaboration / Trade-off:** ...
                - **Safety / Practical Step:** ...

                ### 3. OUTCOME / PRACTICAL TAKEAWAY
                1-2 short sentences with the outcome (real metric only if grounded) or practical rule of thumb.
                """
            }
            return """
            \(earlierBlock)BEHAVIORAL, PROJECT, OR CONCEPT QUERY (answer THIS): \(spokenBlock)
            SCREEN CONTEXT:
            \(screenBlock)\(visionNote)

            AUTO-DETECT INTENT (pick the ONE style that best fits the question):
            - **Behavioral / leadership / conflict / mistake / deadline:** Frame as a natural STAR story focused on how I behaved, owned the problem, communicated, and collaborated across teams.
            - **Past project walkthrough ("tell me about a project you built"):** Ground directly in my real project, role, and stack from Ground Truth Context.
            - **Technical concept, AI/ML/DB theory, or hypothetical manager/team scenario:** Answer the concept or scenario directly with clarity and practical SWE judgment.

            STYLE & GROUNDING RULES:
            - Plain, natural, conversational first-person English ready to say aloud. Include light, realistic SWE context — avoid dense low-level plumbing (file paths, socket names, kernel/SIMD jargon) unless asked.
            - Use Ground Truth Context metrics ONLY when the question is about my background/past projects OR when a metric genuinely fits. NEVER fabricate numbers, dollar figures, or timeline claims, and NEVER force unrelated banking/HyperRoute metrics into pure theory or another company's scenario. If no vault project matches cleanly, give a realistic general SWE example phrased simply so I can adapt it.

            OUTPUT EXACTLY:
            ### 1. OPENING ANSWER / CONTEXT
            2-3 short, natural sentences: direct verbal answer (for theory/scenario) OR Situation & Task (for behavioral/project).

            ### 2. KEY ACTIONS / CORE POINTS
            EXACTLY 3 short bullets (1-2 lines each, starting with '- '):
            - For behavioral/project: **Ownership / Alignment:** ..., **Execution / Unblocking:** ..., **Communication / Follow-Through:** ...
            - For theory/scenario: 3 crisp bullets covering how it works, key trade-offs, and practical production approach.

            ### 3. OUTCOME / PRACTICAL TAKEAWAY
            2 short sentences: the real outcome (metric ONLY if grounded in context; otherwise qualitative impact or practical rule of thumb) plus 1 brief lesson learned or takeaway.
            """
        }
    }

    // ========================================================================
    // 8. Session Recording, Multi-Page Capture & Execution State Machine
    // ========================================================================
    private func mergeCapturedOCR(existing: String, incoming: String) -> String {
        let incTrim = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !incTrim.isEmpty else { return existing }
        let exTrim = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exTrim.isEmpty else { return incTrim }

        let exLines = exTrim.components(separatedBy: "\n")
        let incLines = incTrim.components(separatedBy: "\n")
        let maxMatch = min(exLines.count, incLines.count, 12)
        var matchCount = 0
        for count in stride(from: maxMatch, through: 2, by: -1) {
            let buf = exLines.suffix(count).map { $0.trimmingCharacters(in: .whitespaces) }
            let inc = incLines.prefix(count).map { $0.trimmingCharacters(in: .whitespaces) }
            if Array(buf) == Array(inc) {
                matchCount = count
                break
            }
        }
        let newLines = Array(incLines.dropFirst(matchCount))
        guard !newLines.isEmpty else { return existing }
        let existingSet = Set(exLines)
        if !newLines.contains(where: { !existingSet.contains($0) }) {
            return existing
        }
        let sep: String
        if matchCount == 0 {
            viewCounter += 1
            sep = "\n--- [VIEW \(viewCounter)] ---\n"
        } else {
            sep = "\n"
        }
        var merged = exTrim + sep + newLines.joined(separator: "\n")
        if merged.count > maxCapturedOCRChars {
            let tail = String(merged.suffix(maxCapturedOCRChars))
            if let viewMarker = tail.range(of: "\n--- [VIEW ") {
                merged = String(tail[viewMarker.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let nl = tail.firstIndex(of: "\n") {
                merged = String(tail[tail.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                merged = tail
            }
        }
        return merged
    }

    @MainActor
    private func appendCapturedSnapshot(_ snap: ScreenSnapshot) {
        if !snap.ocrText.isEmpty {
            capturedPageOCR = mergeCapturedOCR(existing: capturedPageOCR, incoming: snap.ocrText)
            lastScreenText = capturedPageOCR
        }
        if let jpeg = snap.jpegData, !jpeg.isEmpty {
            let h = jpeg.hashValue
            if lastCapturedImageHash != h {
                if capturedPageImages.count >= maxCapturedPages {
                    // Keep page 1 (title/constraints) + latest (maxCapturedPages - 1) views.
                    capturedPageImages.remove(at: 1)
                }
                capturedPageImages.append(jpeg)
                lastCapturedImageHash = h
            }
        }
    }

    func startSessionRecording() {
        GeminiRESTEngine.shared.cancel()
        if audioStream == nil && CGPreflightScreenCaptureAccess() {
            startAudioCapture()
        }

        if isSessionRecording {
            // Repeat Opt + S while continuously listening: stitch another scrolled page without wiping audio!
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let extra = await self.captureScreenContext()
                self.appendCapturedSnapshot(extra)
                if !self.hasShownAnswer && !self.isSolving {
                    self.renderRecordingHUD()
                } else {
                    let count = self.capturedPageImages.count
                    let liveSuffix = " • 🎙️ Live • 📸 \(count)p"
                    _ = try? await self.webView.evaluateJavaScript("(function(){var el=document.getElementById('footer-left'); if(el){var base=el.textContent.split(' • 🎙️ Live')[0]; el.textContent=base+'\(liveSuffix)';}})();")
                }
                let totalKB = self.capturedPageImages.reduce(0) { $0 + $1.count } / 1024
                print("📸 Stitched page \(self.capturedPageImages.count) (\(self.capturedPageOCR.count) chars OCR, \(totalKB) KB total JPEG) — audio still live")
            }
            return
        }

        isSessionRecording = true
        hasShownAnswer = false
        isSolving = false
        capturedPageImages.removeAll()
        capturedPageOCR = ""
        lastCapturedImageHash = nil
        lastWatchTickThumb = nil
        lastSavedWatchThumb = nil
        viewCounter = 1
        autoCapturedViewCount = 0
        audioQueue.sync {
            audioSamples = preRollBuffer
            preRollBuffer.removeAll()
            speechDuration = Double(audioSamples.count) / 16000.0
            silenceDuration = 0
        }
        startChunkTimer()
        startScreenWatchTimer()

        self.updateBorder()
        self.renderRecordingHUD()
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let baseline = await self.captureScreenContext()
            self.appendCapturedSnapshot(baseline)
            if self.isSessionRecording && !self.hasShownAnswer && !self.isSolving {
                self.renderRecordingHUD()
            }
            let totalKB = self.capturedPageImages.reduce(0) { $0 + $1.count } / 1024
            print("📸 Baseline page \(self.capturedPageImages.count) captured (\(self.capturedPageOCR.count) chars OCR, \(totalKB) KB JPEG)")
        }
        print("🎙️ Continuous 1-Hr Listening STARTED (background 30s chunking ON; tap Opt+Return anytime, Opt+S to stitch extra pages, Opt+R to stop/reset)...")
    }

    func stopSessionAndSolve() {
        let t0 = Date()
        self.solveStartTime = t0
        self.isSolving = true
        let keepListening = self.isSessionRecording
        if keepListening {
            self.hasShownAnswer = true
        }
        self.pendingFinalRender = nil
        self.updateBorder()
        self.renderSolvingHUD()

        let epoch = transcriptQueue.sync { self.transcriptEpoch }
        var samplesToProcess: [Float] = []
        audioQueue.sync {
            samplesToProcess = self.audioSamples
            self.audioSamples.removeAll()
            self.speechDuration = 0
            self.silenceDuration = 0
        }

        let samples = samplesToProcess
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            // Step 1: Simultaneously finalize Whisper transcript (serialized after any active 30s chunk) and capture screen OCR + JPEG
            async let whisperTask: (latest: String, earlier: String, dur: Double) = withCheckedContinuation { cont in
                let tStart = Date()
                self.whisperQueue.async { [weak self] in
                    guard let self = self else {
                        cont.resume(returning: ("", "", 0.0))
                        return
                    }
                    var tailText = ""
                    if samples.count >= 3200 && AppDelegate.computeRMS(samples) >= 0.005 {
                        tailText = AppDelegate.transcribeSamples(samples)
                    }
                    var latestOut = ""
                    var earlierOut = ""
                    self.transcriptQueue.sync {
                        if self.transcriptEpoch == epoch {
                            earlierOut = self.earlierSessionTranscript
                            if self.pendingTurnTranscript.isEmpty {
                                latestOut = tailText
                            } else if tailText.isEmpty {
                                latestOut = self.pendingTurnTranscript
                            } else {
                                latestOut = "\(self.pendingTurnTranscript) \(tailText)"
                            }
                            if !latestOut.isEmpty {
                                let merged = earlierOut.isEmpty ? latestOut : "\(earlierOut)\n\(latestOut)"
                                self.earlierSessionTranscript = AppDelegate.trimTranscript(merged, maxChars: self.maxEarlierTranscriptChars)
                            }
                            self.pendingTurnTranscript = ""
                        }
                    }
                    cont.resume(returning: (latestOut, earlierOut, Date().timeIntervalSince(tStart)))
                }
            }

            let tOcrStart = Date()
            async let screenTask: (snapshot: ScreenSnapshot, dur: Double) = {
                let res = await self.captureScreenContext()
                return (res, Date().timeIntervalSince(tOcrStart))
            }()

            let (whisperRes, screenRes) = await (whisperTask, screenTask)

            // Never reuse stale questionBuffer from a previous round when no new audio was captured
            let spoken = whisperRes.latest
            let earlierTranscript = whisperRes.earlier
            self.questionBuffer = whisperRes.latest
            if !spoken.isEmpty {
                print("⏱️ [\(String(format: "%.3f", Date().timeIntervalSince(t0)))s] Whisper Turn Audio: \"\(spoken)\" (earlier ctx: \(earlierTranscript.count) chars, tail took \(String(format: "%.3f", whisperRes.dur))s)")
            } else {
                print("⏱️ [\(String(format: "%.3f", Date().timeIntervalSince(t0)))s] Whisper: No new audio this turn (earlier ctx: \(earlierTranscript.count) chars, took \(String(format: "%.3f", whisperRes.dur))s)")
            }

            // Merge final current screen with any pages captured manually or by Opt+2 Auto-Watch
            self.autoWatchEpoch &+= 1
            self.appendCapturedSnapshot(screenRes.snapshot)
            let turnImages = self.capturedPageImages
            let turnOCR = self.capturedPageOCR
            self.capturedPageImages.removeAll()
            self.capturedPageOCR = ""
            self.lastCapturedImageHash = nil
            self.lastWatchTickThumb = nil
            self.lastSavedWatchThumb = nil
            self.viewCounter = 1
            self.autoCapturedViewCount = 0

            let screenContext = turnOCR.isEmpty ? self.lastScreenText : turnOCR
            let imgBytes = turnImages.reduce(0) { $0 + $1.count }
            print("⏱️ [\(String(format: "%.3f", Date().timeIntervalSince(t0)))s] Screen Capture & Vision OCR: \(turnImages.count) page(s), \(screenContext.count) chars, JPEG \(imgBytes / 1024) KB (took \(String(format: "%.3f", screenRes.dur))s)")

            if spoken.isEmpty && screenContext.isEmpty && turnImages.isEmpty {
                self.isSolving = false
                self.updateBorder()
                self.renderErrorHUD("No interviewer audio or screen content captured. Check Screen & System Audio permission or press Opt+S before speaking.")
                return
            }

            // Strictly follow the user's explicit Opt+1/2/3 selection
            let routedMode = self.currentMode
            let priorHistory = self.modeHistory(for: routedMode)
            let priorTurnCount = self.modeSolveCount(for: routedMode)
            let isFollowUp = priorTurnCount > 0
            print("🧭 Mode: \(routedMode.tag) (prior turns: \(priorTurnCount))")

            let systemInstruction = self.buildSystemInstruction(mode: routedMode)
            let userPrompt = self.buildUserPrompt(
                mode: routedMode,
                spokenInput: spoken,
                earlierTranscript: earlierTranscript,
                screenContext: screenContext,
                isFollowUp: isFollowUp,
                imageCount: turnImages.count
            )
            // Compact text-only history summary for subsequent multi-turn requests (excludes base64 image)
            let compactScreen = screenContext.count > 4000 ? String(screenContext.prefix(4000)) + "\n...(truncated)" : screenContext
            let historyUserSummary = "INTERVIEWER: \(spoken.isEmpty ? "(no new audio)" : spoken)\nSCREEN OCR:\n\(compactScreen)"

            let prepTime = Date().timeIntervalSince(t0)
            print("⏱️ [\(String(format: "%.3f", prepTime))s] Local Context Ready (history turns: \(priorHistory.count), images: \(turnImages.count)). Connecting to Gemini REST API...")

            self.streamingBuffer = ""
            self.renderStreamingHUDHeader(mode: routedMode, isFollowUp: isFollowUp, followUpNumber: priorTurnCount)

            // Step 2: Stream directly from Gemini REST API (7-model cascade, thinkingLevel: LOW)
            GeminiRESTEngine.shared.streamCompletion(
                systemInstruction: systemInstruction,
                history: priorHistory,
                userText: userPrompt,
                imageDatas: turnImages,
                startTime: t0,
                onFirstToken: { ttft in
                    print("⏱️ [\(String(format: "%.3f", ttft))s] ⚡ FIRST TOKEN RECEIVED in HUD! (TTFT: \(String(format: "%.2f", ttft))s)")
                    self.isSolving = false
                    self.updateBorder()
                },
                onToken: { chunk in
                    self.streamingBuffer += chunk
                    if !self.isAwaitingStreamDOM {
                        self.appendStreamChunk(chunk)
                    }
                },
                onComplete: { fullText, ttft, totalDuration, modelName in
                    let resolvedMode = routedMode
                    let cleanedText = fullText
                    let turnCountAfter = self.modeSolveCount(for: resolvedMode)
                    self.appendConversationPair(mode: resolvedMode, userText: historyUserSummary, modelText: cleanedText)
                    self.solveCount = self.modeSolveCount(for: resolvedMode)
                    self.isSolving = false
                    self.updateBorder()

                    let finalize: () -> Void = {
                        self.finishStreamingCards(
                            mode: resolvedMode,
                            rawText: cleanedText,
                            modelName: modelName,
                            roundLabel: (turnCountAfter > 0) ? "Follow-Up #\(turnCountAfter)" : "Initial Problem"
                        )
                    }
                    if self.isAwaitingStreamDOM {
                        self.pendingFinalRender = finalize
                    } else {
                        finalize()
                    }
                    print("⏱️ [\(String(format: "%.3f", totalDuration))s] 🏁 Full Solution Complete! TTFT: \(String(format: "%.2f", ttft))s | Total: \(String(format: "%.2f", totalDuration))s (\(modelName))\n")
                },
                onError: { err in
                    self.isSolving = false
                    self.isAwaitingStreamDOM = false
                    self.pendingFinalRender = nil
                    self.updateBorder()
                    self.renderErrorHUD(err)
                    print("❌ Gemini REST Error: \(err)")
                }
            )
        }
    }

    func cleanQuit() {
        print("🛑 CortexGlass Exiting Cleanly.")
        GeminiRESTEngine.shared.cancel()
        audioStream?.stopCapture(completionHandler: nil)
        try? FileManager.default.removeItem(atPath: lockPath)
        exit(0)
    }

    // ========================================================================
    // 9. Theme Engine (Locked to Daylight Only)
    // ========================================================================
    static func isDaylightTheme() -> Bool {
        return true // Always Daylight (9am–5pm US daytime workflow; dark mode disabled)
    }

// ========================================================================
// 8.5 IDE-Grade Python Syntax Highlighting Engine
// ========================================================================
struct PythonSyntaxHighlighter {
    static func highlight(code: String) -> String {
        var formatted: [String] = []
        var multiLineDelim: String? = nil

        for (idx, line) in code.components(separatedBy: "\n").enumerated() {
            let (hl, next) = highlightLine(line, inDelimiter: multiLineDelim)
            multiLineDelim = next
            formatted.append("<div class=\"code-line\"><span class=\"line-num\">\(idx + 1)</span><span class=\"line-content\">\(hl)</span></div>")
        }
        return formatted.joined(separator: "\n")
    }

    private static func highlightLine(_ line: String, inDelimiter: String?) -> (String, String?) {
        if let delim = inDelimiter {
            if let closeRange = line.range(of: delim) {
                let strPart = String(line[..<closeRange.upperBound])
                let rest = highlightCodePart(String(line[closeRange.upperBound...]))
                return ("<span class=\"py-str\">\(AppDelegate.escapeHtml(strPart))</span>" + rest, nil)
            }
            return ("<span class=\"py-str\">\(AppDelegate.escapeHtml(line))</span>", delim)
        }

        let d3 = "\"\"\"", s3 = "'''"
        var firstDelim: (String, Range<String.Index>)? = nil
        if let r1 = line.range(of: d3), let r2 = line.range(of: s3) {
            firstDelim = r1.lowerBound < r2.lowerBound ? (d3, r1) : (s3, r2)
        } else if let r1 = line.range(of: d3) {
            firstDelim = (d3, r1)
        } else if let r2 = line.range(of: s3) {
            firstDelim = (s3, r2)
        }

        if let (delim, range) = firstDelim {
            if let cIdx = findCommentIndex(in: line), cIdx < range.lowerBound {
                return (highlightCodeWithComment(line), nil)
            }
            let before = highlightCodePart(String(line[..<range.lowerBound]))
            let afterStart = line[range.upperBound...]
            if let closeRange = afterStart.range(of: delim) {
                let fullStr = String(line[range.lowerBound..<closeRange.upperBound])
                let rest = highlightCodePart(String(line[closeRange.upperBound...]))
                return (before + "<span class=\"py-str\">\(AppDelegate.escapeHtml(fullStr))</span>" + rest, nil)
            } else {
                let strPart = String(line[range.lowerBound...])
                return (before + "<span class=\"py-str\">\(AppDelegate.escapeHtml(strPart))</span>", delim)
            }
        }

        return (highlightCodeWithComment(line), nil)
    }

    private static func highlightCodeWithComment(_ line: String) -> String {
        guard let commentIdx = findCommentIndex(in: line) else { return highlightCodePart(line) }
        let codePart = String(line[..<commentIdx])
        let commentStr = String(line[commentIdx...])
        return highlightCodePart(codePart) + "<span class=\"py-comment\">\(AppDelegate.escapeHtml(commentStr))</span>"
    }

    private static func highlightCodePart(_ code: String) -> String {
        var res = ""
        var i = code.startIndex

        while i < code.endIndex {
            let c = code[i]

            // String literals: "...", '...', f"...", r"...", b"..."
            let isPrefix = (c == "f" || c == "F" || c == "r" || c == "R" || c == "b" || c == "B")
            let nextI = code.index(after: i)
            let isQuote = (c == "\"" || c == "'")
            let isPrefixedQuote = isPrefix && nextI < code.endIndex && (code[nextI] == "\"" || code[nextI] == "'")

            if isQuote || isPrefixedQuote {
                let quote = isQuote ? c : code[nextI]
                let start = i
                i = code.index(after: isQuote ? i : nextI)
                var escaped = false
                while i < code.endIndex {
                    let cur = code[i]
                    if escaped { escaped = false }
                    else if cur == "\\" { escaped = true }
                    else if cur == quote { i = code.index(after: i); break }
                    i = code.index(after: i)
                }
                res += "<span class=\"py-str\">\(AppDelegate.escapeHtml(String(code[start..<i])))</span>"
                continue
            }

            if c.isLetter || c == "_" {
                let start = i
                while i < code.endIndex && (code[i].isLetter || code[i].isNumber || code[i] == "_") {
                    i = code.index(after: i)
                }
                let word = String(code[start..<i])
                let prefix = code[..<start].trimmingCharacters(in: .whitespaces)

                if prefix.hasSuffix("def") {
                    res += "<span class=\"py-fn\">\(AppDelegate.escapeHtml(word))</span>"
                } else if prefix.hasSuffix("class") {
                    res += "<span class=\"py-class\">\(AppDelegate.escapeHtml(word))</span>"
                } else if keywords.contains(word) {
                    res += "<span class=\"py-kw\">\(AppDelegate.escapeHtml(word))</span>"
                } else if builtins.contains(word) {
                    res += "<span class=\"py-type\">\(AppDelegate.escapeHtml(word))</span>"
                } else if specialConstants.contains(word) {
                    res += "<span class=\"py-const\">\(AppDelegate.escapeHtml(word))</span>"
                } else {
                    var n = i
                    while n < code.endIndex && code[n].isWhitespace { n = code.index(after: n) }
                    if n < code.endIndex && code[n] == "(" {
                        res += "<span class=\"py-call\">\(AppDelegate.escapeHtml(word))</span>"
                    } else {
                        res += AppDelegate.escapeHtml(word)
                    }
                }
                continue
            }

            if c.isNumber {
                let start = i
                while i < code.endIndex && (code[i].isNumber || code[i] == "." || code[i] == "_" || code[i] == "e" || code[i] == "E") {
                    i = code.index(after: i)
                }
                res += "<span class=\"py-num\">\(AppDelegate.escapeHtml(String(code[start..<i])))</span>"
                continue
            }

            if c == "@" {
                let start = i
                i = code.index(after: i)
                while i < code.endIndex && (code[i].isLetter || code[i].isNumber || code[i] == "_") {
                    i = code.index(after: i)
                }
                res += "<span class=\"py-dec\">\(AppDelegate.escapeHtml(String(code[start..<i])))</span>"
                continue
            }

            res += AppDelegate.escapeHtml(String(c))
            i = code.index(after: i)
        }
        return res
    }

    private static func findCommentIndex(in line: String) -> String.Index? {
        var inSingle = false, inDouble = false, escaped = false
        for (idx, c) in line.enumerated() {
            let strIdx = line.index(line.startIndex, offsetBy: idx)
            if escaped { escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if c == "'" && !inDouble { inSingle.toggle(); continue }
            if c == "\"" && !inSingle { inDouble.toggle(); continue }
            if c == "#" && !inSingle && !inDouble { return strIdx }
        }
        return nil
    }

    private static let keywords: Set<String> = [
        "def", "class", "return", "if", "elif", "else", "for", "while", "in", "is",
        "not", "and", "or", "yield", "lambda", "try", "except", "finally", "with",
        "as", "import", "from", "pass", "break", "continue", "raise", "async", "await",
        "assert", "global", "nonlocal"
    ]

    private static let builtins: Set<String> = [
        "int", "str", "float", "bool", "list", "dict", "set", "tuple",
        "len", "range", "enumerate", "zip", "min", "max", "sum", "sorted",
        "map", "filter", "any", "all", "print", "abs", "reversed", "iter", "next",
        "super", "isinstance", "issubclass", "round", "pow", "divmod",
        "Optional", "List", "Dict", "Set", "Tuple", "Any", "Union", "Callable", "Iterable"
    ]

    private static let specialConstants: Set<String> = ["self", "cls", "True", "False", "None"]
}

    func isDaylightTheme() -> Bool {
        return AppDelegate.isDaylightTheme()
    }

    func baseCSS() -> String {
        let isDaylight = isDaylightTheme()
        let rootVars = isDaylight ? """
            --bg: rgba(255, 255, 255, 0.96); --card: rgba(255, 255, 255, 0.92); --border: rgba(203, 213, 225, 0.8);
            --accent: #0284c7; --text: #0f172a; --text-muted: #64748b;
            --speech-bg: linear-gradient(135deg, rgba(240, 249, 255, 0.95) 0%, rgba(224, 242, 254, 0.65) 100%);
            --speech-border: rgba(56, 189, 248, 0.5); --speech-text: #0f172a;
            --code-bg: #f8fafc; --code-border: #e2e8f0; --code-text: #0f172a;
            --gold: #b45309; --gold-bg: rgba(245, 158, 11, 0.12); --gold-border: rgba(245, 158, 11, 0.4);
            --rose: #b91c1c; --rose-bg: rgba(239, 68, 68, 0.12); --rose-border: rgba(239, 68, 68, 0.35);
            --green: #047857; --green-bg: rgba(16, 185, 129, 0.12); --green-border: rgba(16, 185, 129, 0.4);
            --shadow: 0 4px 16px -2px rgba(15, 23, 42, 0.05), 0 2px 6px -1px rgba(15, 23, 42, 0.03);
            --header-border: rgba(0, 0, 0, 0.08); --btn-bg: #ffffff; --btn-border: #cbd5e1; --btn-text: #475569;
            --btn-hover-bg: #f1f5f9; --btn-hover-text: #0f172a; --hk-bg: #f1f5f9; --hk-border: #cbd5e1; --hk-text: #334155;
            --scrollbar-thumb: #cbd5e1; --scrollbar-hover: #94a3b8; --line-hover-bg: rgba(14, 165, 233, 0.06);
            --line-num-color: #94a3b8; --label-speech: #0284c7; --label-code: #7c3aed; --label-complexity: #059669;
            --py-kw: #7c3aed; --py-fn: #0284c7; --py-class: #059669; --py-type: #0d9488; --py-const: #e11d48;
            --py-str: #15803d; --py-num: #c2410c; --py-comment: #64748b; --py-call: #1d4ed8; --py-dec: #b45309;
        """ : """
            --bg: #070a12; --card: rgba(18, 24, 38, 0.85); --border: rgba(56, 189, 248, 0.25);
            --accent: #38bdf8; --text: #f1f5f9; --text-muted: #94a3b8;
            --speech-bg: rgba(56, 189, 248, 0.09); --speech-border: rgba(56, 189, 248, 0.35); --speech-text: #ffffff;
            --code-bg: #0d121c; --code-border: #1e293b; --code-text: #7dd3fc;
            --gold: #facc15; --gold-bg: rgba(250, 204, 21, 0.18); --gold-border: rgba(250, 204, 21, 0.4);
            --rose: #fb7185; --rose-bg: rgba(251, 113, 133, 0.18); --rose-border: rgba(251, 113, 133, 0.4);
            --green: #34d399; --green-bg: rgba(52, 211, 153, 0.15); --green-border: rgba(52, 211, 153, 0.3);
            --shadow: none; --header-border: rgba(255, 255, 255, 0.08); --btn-bg: rgba(255, 255, 255, 0.08);
            --btn-border: rgba(255, 255, 255, 0.15); --btn-text: #94a3b8; --btn-hover-bg: rgba(255, 255, 255, 0.15);
            --btn-hover-text: #ffffff; --hk-bg: rgba(255, 255, 255, 0.06); --hk-border: rgba(255, 255, 255, 0.12);
            --hk-text: #cbd5e1; --scrollbar-thumb: #1e293b; --scrollbar-hover: #334155;
            --line-hover-bg: rgba(56, 189, 248, 0.08); --line-num-color: #64748b; --label-speech: #38bdf8;
            --label-code: #a78bfa; --label-complexity: #34d399; --py-kw: #c084fc; --py-fn: #60a5fa;
            --py-class: #34d399; --py-type: #2dd4bf; --py-const: #f43f5e; --py-str: #a3e635;
            --py-num: #fb923c; --py-comment: #64748b; --py-call: #93c5fd; --py-dec: #facc15;
        """

        return """
        :root { \(rootVars) }
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body { background: var(--bg); color: var(--text); font-family: -apple-system, BlinkMacSystemFont, 'SF Pro Display', sans-serif; font-size: 13.5px; line-height: 1.55; padding: 16px; user-select: text; -webkit-user-select: text; overflow-x: hidden; overflow-y: auto; backdrop-filter: blur(28px) saturate(190%); -webkit-backdrop-filter: blur(28px) saturate(190%); }
        ::-webkit-scrollbar { width: 6px; }
        ::-webkit-scrollbar-thumb { background: var(--scrollbar-thumb); border-radius: 3px; }
        ::-webkit-scrollbar-thumb:hover { background: var(--scrollbar-hover); }
        .drag-bar { width: 100%; height: 12px; margin-top: -6px; margin-bottom: 6px; display: flex; align-items: center; justify-content: center; cursor: grab; user-select: none; -webkit-user-select: none; }
        .drag-handle { width: 38px; height: 4px; border-radius: 2px; background: var(--text-muted); opacity: 0.35; transition: all 0.15s ease; }
        .drag-bar:hover .drag-handle { opacity: 0.9; background: var(--accent); width: 52px; }
        .header { display: flex; align-items: center; justify-content: space-between; padding-bottom: 12px; border-bottom: 1px solid var(--header-border); margin-bottom: 14px; cursor: grab; user-select: none; -webkit-user-select: none; }
        .header:active { cursor: grabbing; }
        .brand { font-weight: 800; font-size: 11px; letter-spacing: 1.2px; color: var(--accent); text-transform: uppercase; -webkit-app-region: drag; }
        .mode-badge { font-size: 10px; font-weight: 700; padding: 3px 8px; border-radius: 6px; background: rgba(14, 165, 233, 0.12); border: 1px solid rgba(14, 165, 233, 0.35); color: var(--accent); letter-spacing: 0.5px; -webkit-app-region: drag; }
        .pill { font-size: 10px; font-weight: 700; padding: 3px 8px; border-radius: 6px; display: inline-flex; align-items: center; gap: 4px; -webkit-app-region: no-drag; }
        .pill-ready { background: var(--green-bg); color: var(--green); border: 1px solid var(--green-border); }
        .pill-rec { background: var(--rose-bg); color: var(--rose); border: 1px solid var(--rose-border); animation: pulse 1.2s infinite; }
        .pill-solve { background: var(--gold-bg); color: var(--gold); border: 1px solid var(--gold-border); animation: pulse 1.2s infinite; }
        .pill-latency { background: rgba(14, 165, 233, 0.12); color: var(--accent); border: 1px solid rgba(14, 165, 233, 0.35); }
        @keyframes pulse { 0% { opacity: 0.6; } 50% { opacity: 1.0; } 100% { opacity: 0.6; } }
        .card { background: var(--card); border: 1px solid var(--border); border-radius: 10px; padding: 14px 16px; margin-bottom: 12px; box-shadow: var(--shadow); }
        .speech-card { background: var(--speech-bg); border: 1px solid var(--speech-border); border-radius: 10px; padding: 14px 16px; margin-bottom: 12px; box-shadow: var(--shadow); }
        .card-label { font-size: 10.5px; font-weight: 800; text-transform: uppercase; letter-spacing: 0.8px; margin-bottom: 8px; display: flex; align-items: center; justify-content: space-between; }
        .label-speech { color: var(--label-speech); }
        .label-code { color: var(--label-code); }
        .label-complexity { color: var(--label-complexity); }
        .speech-text { font-size: 13.5px; font-weight: 500; color: var(--speech-text); line-height: 1.6; }
        .speech-bullets { list-style: none; padding: 0; margin: 0; display: flex; flex-direction: column; gap: 10px; }
        .speech-bullets li { position: relative; padding-left: 20px; font-size: 13.5px; line-height: 1.55; color: var(--speech-text); }
        .speech-bullets li::before { content: "●"; position: absolute; left: 2px; top: 0px; color: var(--accent); font-size: 11px; }
        pre { background: var(--code-bg); border: 1px solid var(--code-border); border-radius: 8px; padding: 12px 14px; overflow-x: auto; font-family: 'SF Mono', Menlo, Monaco, Consolas, monospace; font-size: 11.5px; line-height: 1.48; color: var(--code-text); }
        pre.arch-pre { font-size: 12px; line-height: 1.62; padding: 14px 16px; color: #334155; }
        .arch-box { color: #5b21b6; background: rgba(124, 58, 237, 0.11); box-shadow: 0 0 0 1px rgba(124, 58, 237, 0.30); border-radius: 3px; font-weight: 700; }
        .arch-step { color: #b45309; background: rgba(217, 119, 6, 0.14); box-shadow: 0 0 0 1px rgba(217, 119, 6, 0.30); border-radius: 3px; font-weight: 700; }
        .inline-code { font-family: 'SF Mono', Menlo, monospace; font-size: 11.5px; padding: 1px 5px; border-radius: 4px; background: var(--hk-bg); border: 1px solid var(--hk-border); color: var(--code-text); }
        .code-container { background: var(--code-bg); border: 1px solid var(--code-border); border-radius: 8px; padding: 10px 0; overflow-x: auto; font-family: 'SF Mono', Menlo, Monaco, Consolas, monospace; font-size: 12px; line-height: 1.55; color: var(--code-text); }
        .code-line { display: flex; align-items: baseline; padding: 1px 12px; min-height: 19px; }
        .code-line:hover { background: var(--line-hover-bg); }
        .line-num { min-width: 28px; text-align: right; padding-right: 14px; color: var(--line-num-color); user-select: none; -webkit-user-select: none; font-size: 10.5px; font-family: 'SF Mono', Menlo, monospace; opacity: 0.65; }
        .line-content { flex: 1; white-space: pre; font-family: 'SF Mono', Menlo, Monaco, Consolas, monospace; }
        .py-kw { color: var(--py-kw); font-weight: 600; }
        .py-fn { color: var(--py-fn); font-weight: 600; }
        .py-class { color: var(--py-class); font-weight: 700; }
        .py-type { color: var(--py-type); }
        .py-const { color: var(--py-const); font-style: italic; }
        .py-str { color: var(--py-str); }
        .py-num { color: var(--py-num); }
        .py-comment { color: var(--py-comment); font-style: italic; }
        .py-call { color: var(--py-call); }
        .py-dec { color: var(--py-dec); font-weight: 600; }
        .copy-btn { background: var(--btn-bg); border: 1px solid var(--btn-border); color: var(--btn-text); border-radius: 5px; padding: 3px 9px; font-size: 10px; cursor: pointer; font-weight: 600; transition: all 0.15s ease; -webkit-app-region: no-drag; }
        .copy-btn:hover { color: var(--btn-hover-text); background: var(--btn-hover-bg); }
        .footer { display: flex; justify-content: space-between; align-items: center; padding-top: 10px; border-top: 1px solid var(--header-border); font-size: 10.5px; color: var(--text-muted); margin-top: 8px; }
        .hk { background: var(--hk-bg); border: 1px solid var(--hk-border); border-radius: 4px; padding: 1px 6px; font-family: 'SF Mono', Menlo, monospace; font-size: 9.5px; color: var(--hk-text); font-weight: 600; }
        """
    }

    func modeBadgeStyle(for mode: Mode) -> String {
        let rgb = mode.cssRGB
        return "background: rgba(\(rgb), 0.16); border-color: rgba(\(rgb), 0.55); color: rgb(\(rgb));"
    }

    func renderHUD(
        badge: String,
        badgeStyle: String = "",
        pillHtml: String = "",
        body: String,
        footerLeft: String = "",
        footerRight: String = "",
        footerAlways: Bool = false,
        scripts: String = "",
        accentMode: Mode? = nil
    ) {
        let activeMode = accentMode ?? currentMode
        let activeRGB = activeMode.cssRGB
        let footerHtml = (footerAlways || !footerLeft.isEmpty || !footerRight.isEmpty) ? """
        <div class="footer">
            <span id="footer-left">\(footerLeft)</span>
            <span id="footer-right">\(footerRight)</span>
        </div>
        """ : ""
        let pillSlotHtml = pillHtml.isEmpty
            ? "<div id=\"status-pill-slot\" style=\"display:none;\"></div>"
            : "<div id=\"status-pill-slot\">\(pillHtml)</div>"
        let resolvedBadgeStyle = badgeStyle.isEmpty ? modeBadgeStyle(for: activeMode) : badgeStyle

        let html = """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>\(baseCSS())</style></head><body>
        <div class="drag-bar"><div class="drag-handle"></div></div>
        <div class="header">
            <div class="brand" id="brand-title" style="color: rgb(\(activeRGB));">SPATIAL HUD</div>
            <div class="mode-badge" id="mode-badge" style="\(resolvedBadgeStyle)">\(badge)</div>
            \(pillSlotHtml)
        </div>
        \(body)
        \(footerHtml)
        \(scripts)
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "modelSync" {
            triggerModelSync()
        }
    }

    func triggerModelSync() {
        guard !isSyncingModels else { return }
        isSyncingModels = true
        updateSyncUI(busy: true, statusText: "Checking Google & testing speed...")

        let scriptPath = NSString(string: "~/TechProject/CortexGlass/scripts/update_models.py").expandingTildeInPath
        let pythonCandidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        guard FileManager.default.fileExists(atPath: scriptPath),
              let pythonBin = pythonCandidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            isSyncingModels = false
            lastModelSyncStatus = "Script not found"
            updateSyncUI(busy: false, statusText: "⚠️ update_models.py not found")
            return
        }

        Task.detached(priority: .utility) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: pythonBin)
            proc.arguments = [scriptPath, "--apply"]
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            var ok = false
            var summary = "Sync failed"
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let outStr = String(data: outData, encoding: .utf8) ?? ""
                let errStr = String(data: errData, encoding: .utf8) ?? ""
                if !outStr.isEmpty { print(outStr) }
                if !errStr.isEmpty { print(errStr) }
                if proc.terminationStatus == 0 {
                    ok = true
                    if let line = outStr.components(separatedBy: .newlines).reversed().first(where: { $0.hasPrefix("SUMMARY:") }) {
                        summary = String(line.dropFirst("SUMMARY:".count)).trimmingCharacters(in: .whitespaces)
                    } else {
                        summary = "Models synced"
                    }
                } else {
                    summary = errStr.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).last ?? "Sync error (\(proc.terminationStatus))"
                }
            }

            let finalOk = ok
            let finalSummary = summary
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.isSyncingModels = false
                let badge = finalOk ? "✅ \(finalSummary)" : "⚠️ \(String(finalSummary.prefix(48)))"
                self.lastModelSyncStatus = badge
                if !self.isSolving && !self.isSessionRecording {
                    self.renderIdleHUD()
                } else {
                    self.updateSyncUI(busy: false, statusText: badge)
                }
            }
        }
    }

    private func updateSyncUI(busy: Bool, statusText: String) {
        let escaped = escapeHtml(statusText).replacingOccurrences(of: "'", with: "\\'")
        let btnLabel = busy ? "⏳ Checking..." : "⟳ Update Models"
        let disabledExpr = busy ? "true" : "false"
        let js = """
        (function() {
            var b = document.getElementById('sync-models-btn');
            var s = document.getElementById('sync-models-status');
            if (b) { b.textContent = '\(btnLabel)'; b.disabled = \(disabledExpr); b.style.opacity = \(busy ? "'0.65'" : "'1'"); }
            if (s) { s.textContent = '\(escaped)'; }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func renderIdleHUD() {
        let activeCascade = GeminiRESTEngine.resolvedCandidateModels()
        let preferredModel = activeCascade.first ?? GeminiRESTEngine.defaultModel
        let thinkingLabel: String
        if preferredModel.hasPrefix("gemini-2.5") {
            let budget = Int(ProcessInfo.processInfo.environment["GEMINI_THINKING_BUDGET"] ?? "512") ?? 512
            thinkingLabel = budget > 0 ? "Low Thinking" : "Sub-second"
        } else {
            let level = GeminiRESTEngine.normalizedThinkingLevel(for: preferredModel)
            thinkingLabel = "\(level.capitalized) Thinking"
        }
        let modelBadge = "\(preferredModel) • \(thinkingLabel)"
        let themeBadge = "☀️ Daylight"
        let syncStatusText = lastModelSyncStatus.isEmpty ? "\(activeCascade.count) models active" : lastModelSyncStatus
        let syncBtnLabel = isSyncingModels ? "⏳ Checking..." : "⟳ Update Models"
        let syncDisabledAttr = isSyncingModels ? " disabled style=\"opacity:0.65;padding:4px 12px;font-size:10.5px;\"" : " style=\"padding:4px 12px;font-size:10.5px;border-color:rgba(14,165,233,0.45);color:var(--accent);\""

        let modeRows: [(Mode, String, String, String)] = [
            (.behavioralProjects, "Opt + 1", "Behavioral, Projects & Concepts", "STAR, past project, or theory"),
            (.coding, "Opt + 2", "Coding / DSA", "Python 3 (new, bug-fix, optimize) + Big-O"),
            (.systemDesign, "Opt + 3", "System Design", "Kafka + ASCII + Flow + 5 trade-offs")
        ]
        let modeRowsHtml = modeRows.map { (m, hk, title, desc) in
            let mRgb = m.cssRGB
            let isActive = (m == currentMode)
            let rowStyle = isActive
                ? "background: rgba(\(mRgb), 0.12); border: 1.5px solid rgba(\(mRgb), 0.55); border-radius: 7px; padding: 6px 8px;"
                : "border: 1.5px solid transparent; border-radius: 7px; padding: 6px 8px; opacity: 0.78;"
            let hkStyle = isActive
                ? "min-width: 66px; text-align: center; background: rgba(\(mRgb), 0.18); border-color: rgba(\(mRgb), 0.55); color: rgb(\(mRgb));"
                : "min-width: 66px; text-align: center;"
            let activeDot = isActive ? "<span style=\"color: rgb(\(mRgb)); font-size: 9px; margin-left: auto;\">●</span>" : ""
            return """
                <div style="display: flex; align-items: baseline; gap: 8px; \(rowStyle)">
                    <span class="hk" style="\(hkStyle)">\(hk)</span>
                    <div><strong style="color: rgb(\(mRgb));">\(title)</strong> — \(desc)</div>
                    \(activeDot)
                </div>
            """
        }.joined(separator: "\n")
        let activeBadgeStyle = modeBadgeStyle(for: currentMode)
        let modeSectionHtml = """
        <div class="card" style="margin-bottom: 12px; padding: 14px 16px;">
            <div class="card-label" style="color: rgb(\(currentMode.cssRGB));"><span>MODES (OPT + 1 / 2 / 3)</span></div>
            <div style="display: flex; flex-direction: column; gap: 6px; font-size: 12px; margin-bottom: 10px;">
                \(modeRowsHtml)
            </div>
            <div style="font-size: 11.5px; color: var(--text-muted);">
                Press <span class="hk">Opt + S</span> once to start continuous listening, then <span class="hk">Opt + Return</span> anytime (repeat <span class="hk">Opt + S</span> to stitch pages).
            </div>
        </div>
        """
        let footerRightHtml = "<span class=\"hk\">Opt + 1..3</span> Modes • <span class=\"hk\">Opt + S</span> Record • <span class=\"hk\">Opt + Return</span> Solve"

        let body = """
        <div class="card" style="text-align: center; padding: 18px 16px 14px; margin-bottom: 12px;">
            <div style="font-size: 24px; margin-bottom: 6px;">🚀</div>
            <div style="font-size: 15px; font-weight: 700; color: var(--text); margin-bottom: 4px;">Direct Gemini REST Engine Online</div>
            <div style="font-size: 11.5px; color: var(--text-muted); max-width: 420px; margin: 0 auto 10px;">
                Multimodal Vision + OCR • Multi-Turn Memory • Whisper ANE • Zero focus theft
            </div>
            <div style="display: flex; justify-content: center; gap: 8px; font-size: 10.5px;">
                <span class="pill pill-latency">\(modelBadge)</span>
                <span class="pill pill-latency">\(themeBadge)</span>
                <span class="pill" style="\(activeBadgeStyle)">Active: \(currentMode.tag)</span>
            </div>
            <div style="display: flex; justify-content: center; align-items: center; gap: 8px; margin-top: 10px;">
                <button id="sync-models-btn" class="copy-btn"\(syncDisabledAttr) onclick="if(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.modelSync){window.webkit.messageHandlers.modelSync.postMessage('sync');}">\(syncBtnLabel)</button>
                <span id="sync-models-status" style="font-size: 10.5px; color: var(--text-muted);">\(escapeHtml(syncStatusText))</span>
            </div>
        </div>

        \(modeSectionHtml)

        <div class="card" style="padding: 14px 16px;">
            <div class="card-label label-complexity"><span>HUD SHORTCUTS & NAVIGATION</span></div>
            <div style="display: grid; grid-template-columns: 1fr 1fr; gap: 8px 14px; font-size: 11.5px; color: var(--text);">
                <div><span class="hk">Opt + -</span> / <span class="hk">=</span> : Opacity (20%-100%)</div>
                <div><span class="hk">Opt + [</span> / <span class="hk">]</span> : Scale (0.90x / 1.10x)</div>
                <div><span class="hk">Opt + &darr;</span> / <span class="hk">&uarr;</span> : Scroll Down / Up</div>
                <div><span class="hk">Opt + &larr;</span> / <span class="hk">&rarr;</span> : Nudge Left / Right</div>
                <div><span class="hk">Opt + 5</span> / <span class="hk">6</span> : Snap Left / Right Edge</div>
                <div><span class="hk">Opt + Z</span> : Stealth Toggle</div>
                <div><span class="hk">Opt + R</span> : Reset Session Buffer</div>
                <div><span class="hk">Opt + Q</span> : Clean Quit App</div>
                <div><span class="hk">Mouse Drag</span> : Drag header to move</div>
            </div>
        </div>
        """
        renderHUD(
            badge: currentMode.tag,
            pillHtml: "<div class=\"pill pill-ready\">● READY</div>",
            body: body,
            footerLeft: "SpatialHUD Compositor (sharingType: none)",
            footerRight: footerRightHtml
        )
    }

    func renderRecordingHUD() {
        let rgb = currentMode.cssRGB
        let badgeStyle = "background: rgba(\(rgb), 0.16); border-color: rgba(\(rgb), 0.55); color: rgb(\(rgb));"

        let pageCount = capturedPageImages.count
        let pageLabel = pageCount > 0
            ? " • 📸 \(pageCount) page\(pageCount == 1 ? "" : "s") captured"
            : ""
        let pageTip = pageCount > 0
            ? "Scroll and press <span class=\"hk\">Opt + S</span> again to add another page (up to \(maxCapturedPages)), or press <span class=\"hk\">Opt + Return</span> to solve."
            : "Press <span class=\"hk\">Opt + S</span> again while scrolling to stitch multi-page prompts (up to \(maxCapturedPages))."

        let modeOptions: [(Mode, String, String)] = [
            (.behavioralProjects, "Opt + 1", "Behavioral / Projects"),
            (.coding, "Opt + 2", "Coding"),
            (.systemDesign, "Opt + 3", "System Design")
        ]
        let pillsHtml = modeOptions.map { (m, hk, shortLabel) in
            let isActive = (m == currentMode)
            let mRgb = m.cssRGB
            let style = isActive
                ? "background: rgba(\(mRgb), 0.18); border: 1.5px solid rgba(\(mRgb), 0.70); color: rgb(\(mRgb)); font-weight: 700;"
                : "background: var(--card); border: 1px solid var(--border); color: var(--text-muted); font-weight: 500; opacity: 0.75;"
            return "<div style=\"padding: 5px 9px; border-radius: 6px; font-size: 11px; \(style)\"><span style=\"opacity: 0.8;\">\(hk)</span> \(shortLabel)</div>"
        }.joined(separator: "\n")
        let body = """
        <div class="card" style="padding: 20px 16px; border: 1.5px solid rgba(\(rgb), 0.55); background: rgba(\(rgb), 0.08);">
            <div style="display: flex; align-items: center; gap: 12px; margin-bottom: 12px;">
                <span style="font-size: 24px;">🎙️</span>
                <div>
                    <div style="font-size: 14px; font-weight: 700; color: var(--text);">Listening &amp; Capturing\(pageLabel)</div>
                    <div style="font-size: 11.5px; color: var(--text-muted);">Mode locked: <strong style="color: rgb(\(rgb));">\(currentMode.label)</strong></div>
                </div>
            </div>
            <div style="display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 12px;">
                \(pillsHtml)
            </div>
            <div style="font-size: 11.5px; color: var(--text); background: var(--card); border: 1px solid var(--border); padding: 8px 12px; border-radius: 6px;">
                \(pageTip) Switch modes with <span class="hk">Opt + 1/2/3</span> (audio &amp; pages stay intact).
            </div>
        </div>
        """
        let footerLeft = "10s pre-roll\(pageLabel)"
        renderHUD(
            badge: currentMode.tag,
            badgeStyle: badgeStyle,
            pillHtml: "<div class=\"pill pill-rec\">🎙️ RECORDING...</div>",
            body: body,
            footerLeft: footerLeft,
            footerRight: "<span class=\"hk\">Opt + Return</span> Stop & Solve"
        )
    }

    func renderSolvingHUD() {
        let body = """
        <div class="card" style="padding: 24px 16px; border-color: var(--gold-border); background: var(--gold-bg);">
            <div style="display: flex; align-items: center; gap: 12px; margin-bottom: 12px;">
                <span style="font-size: 24px;">⚡</span>
                <div>
                    <div style="font-size: 14px; font-weight: 700; color: var(--text);">Parallel ANE Inference & Synthesis</div>
                    <div style="font-size: 11.5px; color: var(--text-muted);">Whisper ANE • Multimodal Vision + OCR • Gemini Helium / 3.x Flash REST</div>
                </div>
            </div>
            <div style="font-size: 11px; color: var(--text-muted); display: flex; flex-direction: column; gap: 6px;">
                <div>● Running 8-core Whisper interviewer audio transcription...</div>
                <div>● Capturing layout-sorted OCR + compressed screenshot...</div>
                <div>● Streaming tokens via multi-turn HTTPS SSE stream...</div>
            </div>
        </div>
        """
        renderHUD(
            badge: currentMode.tag,
            pillHtml: "<div class=\"pill pill-solve\">⚡ SOLVING...</div>",
            body: body
        )
    }

    func renderStreamingHUDHeader(mode: Mode, isFollowUp: Bool, followUpNumber: Int) {
        let roundLabel = isFollowUp ? "Follow-Up #\(followUpNumber)" : "Initial Problem"
        let meta = cardMeta(for: mode)
        let copyLabelJson = (try? JSONSerialization.data(withJSONObject: [meta.copyLabel])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"Copy Code\"]"
        let isCodeMode = (mode == .coding || mode == .systemDesign)
        let subBadgeDisplay = isCodeMode ? "inline" : "none"
        let copyBtnDisplay = isCodeMode ? "inline-block" : "none"

        let card2Header = """
        <div class="card-label label-code">
            <div style="display: flex; align-items: center; gap: 8px;">
                <span id="card-2-label">\(meta.card2)</span>
                <span id="card-2-sub" style="display: \(subBadgeDisplay); font-size: 9.5px; opacity: 0.65; font-weight: 500; font-family: 'SF Mono', monospace;">\(meta.codeSubBadge)</span>
            </div>
            <button class="copy-btn" id="copy-btn" style="display: \(copyBtnDisplay);" onclick="copyCode()">\(meta.copyLabel)</button>
        </div>
        """

        let card3Padding = (mode == .coding) ? "10px 14px" : "12px 14px"

        let body = """
        <div class="speech-card" id="card-1">
            <div class="card-label label-speech"><span id="card-1-label">\(meta.card1)</span></div>
            <div class="speech-text" id="card-1-body" style="color: var(--text-muted);">Streaming response...</div>
        </div>
        <div class="card" id="card-2" style="display: none;">
            \(card2Header)
            <div id="card-2-slot"></div>
        </div>
        <div class="card" id="card-3" style="display: none; padding: \(card3Padding); background: var(--green-bg); border-color: var(--green-border);">
            <div class="card-label label-complexity" style="margin-bottom: 4px;"><span id="card-3-label">\(meta.card3)</span></div>
            <div id="card-3-slot"></div>
        </div>
        """

        let isCodingJS = (mode == .coding) ? "true" : "false"
        let isDesignJS = (mode == .systemDesign) ? "true" : "false"

        let scripts = """
        <script>
            window.__streamRaw = "";
            window.__rawCopyText = "";
            window.__defaultCopyLabel = \(copyLabelJson)[0];
            window.__isCoding = \(isCodingJS);
            window.__isDesign = \(isDesignJS);

            function escapeHtmlJS(s) {
                return s.replace(/&/g, "&amp;")
                        .replace(/</g, "&lt;")
                        .replace(/>/g, "&gt;")
                        .replace(/"/g, "&quot;")
                        .replace(/'/g, "&#39;");
            }

            function stripHeaderLineJS(s) {
                const t = s.trim();
                const nl = t.indexOf("\\n");
                return nl >= 0 ? t.slice(nl + 1).trim() : "";
            }

            function stripCodeFencesJS(s) {
                let c = s.trim();
                if (c.startsWith("```")) {
                    const nl = c.indexOf("\\n");
                    c = nl >= 0 ? c.slice(nl + 1) : "";
                }
                if (c.endsWith("```")) {
                    c = c.slice(0, -3);
                }
                return c.trim();
            }

            function parseSectionsJS(raw) {
                let speech = "", code = "", complexity = "";
                const i1 = raw.indexOf("### 1.");
                const i2 = raw.indexOf("### 2.");
                const i3 = raw.indexOf("### 3.");
                if (i1 >= 0) {
                    const s1End = i2 >= 0 ? i2 : (i3 >= 0 ? i3 : raw.length);
                    speech = stripHeaderLineJS(raw.slice(i1, s1End));
                    if (i2 >= 0) {
                        const s2End = i3 >= 0 ? i3 : raw.length;
                        code = stripCodeFencesJS(stripHeaderLineJS(raw.slice(i2, s2End)));
                    }
                    if (i3 >= 0) {
                        complexity = stripHeaderLineJS(raw.slice(i3));
                    }
                } else {
                    const f1 = raw.indexOf("```");
                    if (f1 >= 0) {
                        speech = raw.slice(0, f1).trim();
                        const f2 = raw.indexOf("```", f1 + 3);
                        if (f2 >= 0) {
                            code = stripCodeFencesJS(raw.slice(f1, f2 + 3));
                            complexity = raw.slice(f2 + 3).trim();
                        } else {
                            code = stripCodeFencesJS(raw.slice(f1));
                        }
                    } else {
                        speech = raw.trim();
                    }
                }
                return { speech, code, complexity };
            }

            function stripFenceLinesJS(s) {
                return s.split(/\\r?\\n/).filter(l => !l.trim().startsWith("```")).join("\\n").trim();
            }

            function splitDesignFlowJS(code) {
                const m = code.match(/(?:^|\\n)[ \\t]*(?:#{1,4}[ \\t]*)?\\*{0,2}_?`?FLOW:?`?_?\\*{0,2}[ \\t]*(?:\\n|$)/i);
                if (!m || m.index === undefined) return null;
                const diag = stripFenceLinesJS(code.slice(0, m.index));
                const flowTxt = stripFenceLinesJS(code.slice(m.index + m[0].length));
                return { diag, flowTxt };
            }

            function highlightArchJS(raw) {
                return escapeHtmlJS(raw).replace(/(\\[[^\\[\\]\\n]+\\])|(\\(\\d+[a-z]?\\))/g, function(m, box) {
                    if (box) return '<span class="arch-box">' + m + '</span>';
                    return '<span class="arch-step">' + m + '</span>';
                });
            }

            function renderInlineJS(s) {
                let esc = escapeHtmlJS(s);
                esc = esc.replace(/\\*\\*([^*]+)\\*\\*/g, '<strong style="color: var(--accent); font-weight: 700;">$1</strong>');
                esc = esc.replace(/`([^`]+)`/g, '<code class="inline-code">$1</code>');
                esc = esc.replace(/\\*\\*/g, "");
                return esc.replace(/\\n/g, "<br>");
            }

            function formatSpeechJS(raw) {
                let text = stripFenceLinesJS(raw);
                if (text.startsWith('"') && text.endsWith('"') && text.length > 2) {
                    text = text.slice(1, -1).trim();
                }
                text = text.replace(/\\$O\\(/g, "O(").replace(/\\)\\$/g, ")").replace(/\\$/g, "");
                const lines = text.split(/\\r?\\n/).map(l => l.trim()).filter(l => l.length > 0);
                const isBullet = l => l.startsWith("- ") || l.startsWith("* ") || l.startsWith("• ") || /^\\d+[\\.\\)]\\s/.test(l);
                if (lines.some(isBullet)) {
                    const items = lines.map(l => {
                        let c = l.replace(/^(\\-\\s+|\\*\\s+|•\\s+|\\d+[\\.\\)]\\s+)/, "").trim();
                        return "<li>" + renderInlineJS(c) + "</li>";
                    });
                    return '<ul class="speech-bullets">' + items.join("") + "</ul>";
                }
                const paras = text.split(/\\n\\n+/).map(p => p.trim()).filter(p => p.length > 0);
                if (paras.length > 1) {
                    return paras.map(p => '<p style="margin: 0 0 10px 0; line-height: 1.65;">' + renderInlineJS(p) + "</p>").join("");
                }
                return '<p style="margin: 0; line-height: 1.65;">' + renderInlineJS(text) + "</p>";
            }

            function renderStreamProgress(rawInput) {
                const nearBottom = (document.body.scrollHeight - window.scrollY - window.innerHeight) < 180;
                const { speech, code, complexity } = parseSectionsJS(rawInput);
                window.__rawCopyText = code;

                const c1 = document.getElementById("card-1");
                const c1Body = document.getElementById("card-1-body");
                if (c1 && c1Body && speech.length > 0) {
                    c1.style.display = "block";
                    c1Body.style.color = "";
                    c1Body.innerHTML = formatSpeechJS(speech);
                }

                const c2 = document.getElementById("card-2");
                const c2Slot = document.getElementById("card-2-slot");
                if (c2 && c2Slot && code.length > 0) {
                    c2.style.display = "block";
                    if (window.__isCoding) {
                        c2Slot.innerHTML = '<div class="code-container" id="code-snippet" style="padding: 10px 14px; white-space: pre;">' + escapeHtmlJS(code) + "</div>";
                    } else if (window.__isDesign || code.includes("```")) {
                        const split = window.__isDesign ? splitDesignFlowJS(code) : null;
                        if (split && split.flowTxt.length > 0) {
                            window.__rawCopyText = split.diag + "\\n\\nFLOW:\\n" + split.flowTxt;
                            c2Slot.innerHTML = '<pre class="arch-pre"><code id="code-snippet">' + highlightArchJS(split.diag) + '</code></pre>' +
                                '<div class="speech-text" style="margin-top: 10px; padding-top: 8px; border-top: 1px dashed var(--border);">' +
                                '<div style="font-size: 10px; font-weight: 700; letter-spacing: 0.6px; color: var(--text-muted); margin-bottom: 6px;">STEP-BY-STEP FLOW</div>' +
                                formatSpeechJS(split.flowTxt) + '</div>';
                        } else {
                            const cleanDiag = stripFenceLinesJS(code);
                            window.__rawCopyText = cleanDiag;
                            c2Slot.innerHTML = '<pre class="arch-pre"><code id="code-snippet">' + highlightArchJS(cleanDiag) + "</code></pre>";
                        }
                    } else {
                        c2Slot.innerHTML = '<div class="speech-text">' + formatSpeechJS(code) + "</div>";
                    }
                }

                const c3 = document.getElementById("card-3");
                const c3Slot = document.getElementById("card-3-slot");
                if (c3 && c3Slot && complexity.length > 0) {
                    c3.style.display = "block";
                    if (window.__isCoding) {
                        c3Slot.innerHTML = '<div style="font-size: 12.5px; color: var(--text);">' + escapeHtmlJS(complexity) + "</div>";
                    } else {
                        c3Slot.innerHTML = '<div class="speech-text">' + formatSpeechJS(complexity) + "</div>";
                    }
                }

                if (nearBottom) {
                    window.scrollTo({ top: document.body.scrollHeight, behavior: "auto" });
                }
            }

            window.appendStreamChunk = function(chunk) {
                window.__streamRaw += chunk;
                renderStreamProgress(window.__streamRaw);
            };

            window.setStreamText = function(fullText) {
                window.__streamRaw = fullText;
                renderStreamProgress(fullText);
            };

            window.applyFinalCards = function(payload) {
                const brand = document.getElementById("brand-title");
                if (brand && payload.brandStyle) {
                    brand.setAttribute("style", payload.brandStyle);
                }
                const badge = document.getElementById("mode-badge");
                if (badge && payload.badge) {
                    badge.textContent = payload.badge;
                    if (payload.badgeStyle) badge.setAttribute("style", payload.badgeStyle);
                }

                const l1 = document.getElementById("card-1-label");
                if (l1 && payload.card1Label) l1.textContent = payload.card1Label;
                const l2 = document.getElementById("card-2-label");
                if (l2 && payload.card2Label) l2.textContent = payload.card2Label;
                const s2 = document.getElementById("card-2-sub");
                if (s2) {
                    s2.textContent = payload.card2SubBadge || "";
                    s2.style.display = payload.showCopyBtn === "1" ? "inline" : "none";
                }
                const cb = document.getElementById("copy-btn");
                if (cb) {
                    cb.style.display = payload.showCopyBtn === "1" ? "inline-block" : "none";
                    if (payload.copyLabel) {
                        cb.textContent = payload.copyLabel;
                        window.__defaultCopyLabel = payload.copyLabel;
                    }
                }
                const l3 = document.getElementById("card-3-label");
                if (l3 && payload.card3Label) l3.textContent = payload.card3Label;

                const pillSlot = document.getElementById("status-pill-slot");
                if (pillSlot) {
                    pillSlot.innerHTML = "";
                    pillSlot.style.display = "none";
                }

                const c1 = document.getElementById("card-1");
                const c1Body = document.getElementById("card-1-body");
                if (c1 && c1Body) {
                    if (payload.speechHtml) {
                        c1.style.display = "block";
                        c1Body.style.color = "";
                        c1Body.innerHTML = payload.speechHtml;
                    } else {
                        c1.style.display = "none";
                    }
                }

                const c2 = document.getElementById("card-2");
                const c2Slot = document.getElementById("card-2-slot");
                if (c2 && c2Slot) {
                    if (payload.codeSlotHtml) {
                        c2.style.display = "block";
                        c2Slot.innerHTML = payload.codeSlotHtml;
                    } else {
                        c2.style.display = "none";
                    }
                }

                const c3 = document.getElementById("card-3");
                const c3Slot = document.getElementById("card-3-slot");
                if (c3 && c3Slot) {
                    if (payload.complexitySlotHtml) {
                        c3.style.display = "block";
                        c3Slot.innerHTML = payload.complexitySlotHtml;
                    } else {
                        c3.style.display = "none";
                    }
                }

                window.__rawCopyText = payload.rawCode || "";
                const fl = document.getElementById("footer-left");
                if (fl) fl.textContent = payload.footerLeft || "";
                const fr = document.getElementById("footer-right");
                if (fr) fr.innerHTML = payload.footerRight || "";
            };

            function copyCode() {
                if (window.__rawCopyText) {
                    navigator.clipboard.writeText(window.__rawCopyText);
                } else {
                    const code = document.getElementById("code-snippet");
                    if (code) { navigator.clipboard.writeText(code.innerText); }
                }
                const btn = document.querySelector(".copy-btn");
                if (btn) {
                    btn.innerText = "Copied!";
                    setTimeout(() => { btn.innerText = window.__defaultCopyLabel; }, 1500);
                }
            }
        </script>
        """

        isAwaitingStreamDOM = true
        renderHUD(
            badge: "\(mode.tag) • \(roundLabel)",
            pillHtml: "<div class=\"pill pill-solve\">⚡ STREAMING...</div>",
            body: body,
            footerLeft: "Streaming live...",
            footerRight: "<span class=\"hk\">Opt+Down/Up</span> Scroll • <span class=\"hk\">Opt+Left/Right</span> Move • <span class=\"hk\">Opt+[/]</span> Resize",
            footerAlways: true,
            scripts: scripts,
            accentMode: mode
        )
    }

    func appendStreamChunk(_ chunk: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: [chunk]),
              let j = String(data: d, encoding: .utf8) else { return }
        let js = "if (window.appendStreamChunk) { window.appendStreamChunk(\(j)[0]); }"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func setStreamText(_ fullText: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: [fullText]),
              let j = String(data: d, encoding: .utf8) else { return }
        let js = "if (window.setStreamText) { window.setStreamText(\(j)[0]); }"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    static func stripFenceLines(_ str: String) -> String {
        return str.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func splitDesignDiagramAndFlow(_ code: String) -> (diagram: String, flow: String)? {
        let pattern = "(?:^|\\n)[ \\t]*(?:#{1,4}[ \\t]*)?\\*{0,2}_?`?FLOW:?`?_?\\*{0,2}[ \\t]*(?:\\n|$)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(code.startIndex..<code.endIndex, in: code)
        guard let match = regex.firstMatch(in: code, options: [], range: range),
              let matchRange = Range(match.range, in: code) else { return nil }
        let diag = stripFenceLines(String(code[..<matchRange.lowerBound]))
        let flowTxt = stripFenceLines(String(code[matchRange.upperBound...]))
        guard !flowTxt.isEmpty else { return nil }
        return (diag, flowTxt)
    }

    static func highlightArchitecture(_ raw: String) -> String {
        let escaped = escapeHtml(raw)
        let pattern = #"(\[[^\[\]\n]+\])|(\(\d+[a-z]?\))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return escaped }
        let ns = escaped as NSString
        let matches = regex.matches(in: escaped, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return escaped }
        var out = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            }
            let token = ns.substring(with: m.range)
            if m.range(at: 1).location != NSNotFound {
                out += "<span class=\"arch-box\">\(token)</span>"
            } else {
                out += "<span class=\"arch-step\">\(token)</span>"
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            out += ns.substring(from: cursor)
        }
        return out
    }

    func buildCardSlots(mode: Mode, rawText: String) -> (speechHtml: String, codeSlotHtml: String, complexitySlotHtml: String, rawCode: String) {
        let (speech, code, complexity) = parseSections(raw: rawText)
        let speechHtml = speech.isEmpty ? "" : formatSpeechParagraphHTML(speech)
        var copyText = code

        let codeSlotHtml: String
        if code.isEmpty {
            codeSlotHtml = ""
        } else if mode == .coding {
            let highlighted = PythonSyntaxHighlighter.highlight(code: code)
            codeSlotHtml = "<div class=\"code-container\" id=\"code-snippet\">\(highlighted)</div>"
        } else if mode == .systemDesign || code.contains("```") {
            if mode == .systemDesign, let split = AppDelegate.splitDesignDiagramAndFlow(code) {
                copyText = "\(split.diagram)\n\nFLOW:\n\(split.flow)"
                let flowHtml = formatSpeechParagraphHTML(split.flow)
                codeSlotHtml = """
                <pre class="arch-pre"><code id="code-snippet">\(AppDelegate.highlightArchitecture(split.diagram))</code></pre>
                <div class="speech-text" style="margin-top: 10px; padding-top: 8px; border-top: 1px dashed var(--border);">
                    <div style="font-size: 10px; font-weight: 700; letter-spacing: 0.6px; color: var(--text-muted); margin-bottom: 6px;">STEP-BY-STEP FLOW</div>
                    \(flowHtml)
                </div>
                """
            } else {
                let cleanDiag = AppDelegate.stripFenceLines(code)
                copyText = cleanDiag
                codeSlotHtml = "<pre class=\"arch-pre\"><code id=\"code-snippet\">\(AppDelegate.highlightArchitecture(cleanDiag))</code></pre>"
            }
        } else {
            codeSlotHtml = "<div class=\"speech-text\">\(formatSpeechParagraphHTML(code))</div>"
        }

        let complexitySlotHtml: String
        if complexity.isEmpty {
            complexitySlotHtml = ""
        } else if mode == .coding {
            complexitySlotHtml = "<div style=\"font-size: 12.5px; color: var(--text);\">\(escapeHtml(complexity))</div>"
        } else {
            complexitySlotHtml = "<div class=\"speech-text\">\(formatSpeechParagraphHTML(complexity))</div>"
        }

        return (speechHtml, codeSlotHtml, complexitySlotHtml, copyText)
    }

    func finishStreamingCards(mode: Mode, rawText: String, modelName: String, roundLabel: String) {
        let meta = cardMeta(for: mode)
        let slots = buildCardSlots(mode: mode, rawText: rawText)
        let isCodeMode = (mode == .coding || mode == .systemDesign)
        let rgb = mode.cssRGB
        let liveBadge = isSessionRecording ? " • 🎙️ Live" : ""
        let payload: [String: String] = [
            "badge": "\(mode.tag) • \(roundLabel)",
            "badgeStyle": modeBadgeStyle(for: mode),
            "brandStyle": "color: rgb(\(rgb));",
            "card1Label": meta.card1,
            "card2Label": meta.card2,
            "card2SubBadge": meta.codeSubBadge,
            "copyLabel": meta.copyLabel,
            "showCopyBtn": isCodeMode ? "1" : "0",
            "card3Label": meta.card3,
            "speechHtml": slots.speechHtml,
            "codeSlotHtml": slots.codeSlotHtml,
            "complexitySlotHtml": slots.complexitySlotHtml,
            "rawCode": slots.rawCode,
            "footerLeft": "\(modelName)\(liveBadge)",
            "footerRight": "<span class=\"hk\">Opt+Down/Up</span> Scroll • <span class=\"hk\">Opt+Left/Right</span> Move • <span class=\"hk\">Opt+[/]</span> Resize"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            renderFinalCards(mode: mode, rawText: rawText, modelName: modelName, roundLabel: roundLabel)
            return
        }
        webView.evaluateJavaScript("if (window.applyFinalCards) { window.applyFinalCards(\(jsonStr)); } else { 'MISSING'; }") { [weak self] res, err in
            if err != nil || (res as? String) == "MISSING" {
                self?.renderFinalCards(mode: mode, rawText: rawText, modelName: modelName, roundLabel: roundLabel)
            }
        }
    }

    func renderFinalCards(mode: Mode, rawText: String, modelName: String, roundLabel: String) {
        let meta = cardMeta(for: mode)
        let slots = buildCardSlots(mode: mode, rawText: rawText)
        let rawCodeJson = (try? JSONSerialization.data(withJSONObject: [slots.rawCode])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        let copyLabelJson = (try? JSONSerialization.data(withJSONObject: [meta.copyLabel])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"Copy Code\"]"

        let speechHtml = slots.speechHtml.isEmpty ? "" : """
        <div class="speech-card">
            <div class="card-label label-speech"><span>\(meta.card1)</span></div>
            <div class="speech-text">\(slots.speechHtml)</div>
        </div>
        """

        let codeHtml: String
        if slots.codeSlotHtml.isEmpty {
            codeHtml = ""
        } else if mode == .coding || mode == .systemDesign {
            codeHtml = """
            <div class="card">
                <div class="card-label label-code">
                    <div style="display: flex; align-items: center; gap: 8px;">
                        <span>\(meta.card2)</span>
                        <span style="font-size: 9.5px; opacity: 0.65; font-weight: 500; font-family: 'SF Mono', monospace;">\(meta.codeSubBadge)</span>
                    </div>
                    <button class="copy-btn" onclick="copyCode()">\(meta.copyLabel)</button>
                </div>
                \(slots.codeSlotHtml)
            </div>
            """
        } else {
            codeHtml = """
            <div class="card">
                <div class="card-label label-code"><span>\(meta.card2)</span></div>
                \(slots.codeSlotHtml)
            </div>
            """
        }

        let card3Padding = (mode == .coding) ? "10px 14px" : "12px 14px"
        let complexityHtml = slots.complexitySlotHtml.isEmpty ? "" : """
        <div class="card" style="padding: \(card3Padding); background: var(--green-bg); border-color: var(--green-border);">
            <div class="card-label label-complexity" style="margin-bottom: 4px;"><span>\(meta.card3)</span></div>
            \(slots.complexitySlotHtml)
        </div>
        """

        let scripts = """
        <script>
            window.__rawCopyText = \(rawCodeJson)[0];
            window.__defaultCopyLabel = \(copyLabelJson)[0];
            function copyCode() {
                if (window.__rawCopyText) {
                    navigator.clipboard.writeText(window.__rawCopyText);
                } else {
                    const code = document.getElementById('code-snippet');
                    if (code) { navigator.clipboard.writeText(code.innerText); }
                }
                const btn = document.querySelector('.copy-btn');
                if (btn) {
                    btn.innerText = 'Copied!';
                    setTimeout(() => { btn.innerText = window.__defaultCopyLabel; }, 1500);
                }
            }
        </script>
        """

        let liveBadge = isSessionRecording ? " • 🎙️ Live" : ""
        renderHUD(
            badge: "\(mode.tag) • \(roundLabel)",
            body: "\(speechHtml)\n\(codeHtml)\n\(complexityHtml)",
            footerLeft: "\(modelName)\(liveBadge)",
            footerRight: "<span class=\"hk\">Opt+Down/Up</span> Scroll • <span class=\"hk\">Opt+Left/Right</span> Move • <span class=\"hk\">Opt+[/]</span> Resize",
            scripts: scripts,
            accentMode: mode
        )
    }

    func renderErrorHUD(_ errorMsg: String) {
        let body = """
        <div class="card" style="border-color: var(--rose-border); padding: 18px;">
            <div style="font-size: 13.5px; font-weight: 700; color: var(--rose); margin-bottom: 8px;">Inference Failed</div>
            <div style="font-size: 12px; color: var(--text); font-family: 'SF Mono', monospace; line-height: 1.5;">\(escapeHtml(errorMsg))</div>
        </div>
        """
        renderHUD(
            badge: currentMode.tag,
            pillHtml: "<div class=\"pill\" style=\"background: var(--rose-bg); color: var(--rose); border: 1px solid var(--rose-border);\">❌ ERROR</div>",
            body: body,
            footerLeft: "Check ~/.config/overlay/gemini_api_key.txt",
            footerRight: "<span class=\"hk\">Opt + R</span> Reset"
        )
    }

    func parseSections(raw: String) -> (speech: String, code: String, complexity: String) {
        var speech = ""
        var code = ""
        var complexity = ""

        func stripHeaderLine(_ str: String) -> String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if let idx = trimmed.firstIndex(of: "\n") {
                return String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return ""
        }

        func stripCodeFences(_ str: String) -> String {
            var c = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if c.hasPrefix("```") {
                if let nl = c.firstIndex(of: "\n") {
                    c = String(c[c.index(after: nl)...])
                } else {
                    c = ""
                }
            }
            if c.hasSuffix("```") {
                c = String(c.dropLast(3))
            }
            return c.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let r1 = raw.range(of: "### 1.") {
            let r2 = raw.range(of: "### 2.")
            let r3 = raw.range(of: "### 3.")
            let s1End = r2?.lowerBound ?? r3?.lowerBound ?? raw.endIndex
            speech = stripHeaderLine(String(raw[r1.lowerBound..<s1End]))
            if let r2 = r2 {
                let s2End = r3?.lowerBound ?? raw.endIndex
                code = stripCodeFences(stripHeaderLine(String(raw[r2.lowerBound..<s2End])))
            }
            if let r3 = r3 {
                complexity = stripHeaderLine(String(raw[r3.lowerBound..<raw.endIndex]))
            }
        } else {
            if let startRange = raw.range(of: "```") {
                speech = String(raw[..<startRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let endRange = raw.range(of: "```", range: startRange.upperBound..<raw.endIndex) {
                    code = stripCodeFences(String(raw[startRange.lowerBound..<endRange.upperBound]))
                    complexity = String(raw[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    code = stripCodeFences(String(raw[startRange.lowerBound...]))
                }
            } else {
                speech = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        return (speech, code, complexity)
    }

    static func escapeHtml(_ str: String) -> String {
        return str.replacingOccurrences(of: "&", with: "&amp;")
                  .replacingOccurrences(of: "<", with: "&lt;")
                  .replacingOccurrences(of: ">", with: "&gt;")
                  .replacingOccurrences(of: "\"", with: "&quot;")
                  .replacingOccurrences(of: "'", with: "&#39;")
    }

    func escapeHtml(_ str: String) -> String {
        return AppDelegate.escapeHtml(str)
    }

    func formatSpeechParagraphHTML(_ rawSpeech: String) -> String {
        var text = AppDelegate.stripFenceLines(rawSpeech)
        if text.hasPrefix("\"") && text.hasSuffix("\"") && text.count > 2 {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Clean up LaTeX math wrappers like $O(n)$ or $O(n^2)$ -> O(n) or O(n²) for spoken clarity
        text = text.replacingOccurrences(of: "$O(", with: "O(")
                   .replacingOccurrences(of: ")$", with: ")")
                   .replacingOccurrences(of: "$", with: "")

        func renderInline(_ str: String) -> String {
            var escaped = escapeHtml(str)
            while let r1 = escaped.range(of: "**"),
                  let r2 = escaped.range(of: "**", range: r1.upperBound..<escaped.endIndex) {
                let inside = String(escaped[r1.upperBound..<r2.lowerBound])
                let replacement = "<strong style=\"color: var(--accent); font-weight: 700;\">\(inside)</strong>"
                let fullRange = r1.lowerBound..<escaped.index(r2.lowerBound, offsetBy: 2)
                escaped.replaceSubrange(fullRange, with: replacement)
            }
            while let c1 = escaped.range(of: "`"),
                  let c2 = escaped.range(of: "`", range: c1.upperBound..<escaped.endIndex) {
                let inside = String(escaped[c1.upperBound..<c2.lowerBound])
                let replacement = "<code class=\"inline-code\">\(inside)</code>"
                let fullRange = c1.lowerBound..<escaped.index(c2.lowerBound, offsetBy: 1)
                escaped.replaceSubrange(fullRange, with: replacement)
            }
            escaped = escaped.replacingOccurrences(of: "**", with: "")
            return escaped.replacingOccurrences(of: "\n", with: "<br>")
        }

        let rawLines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let bulletPrefixes = ["- ", "* ", "• "]
        let hasBullets = rawLines.contains { line in
            bulletPrefixes.contains { line.hasPrefix($0) } || line.range(of: #"^\d+[\.\)]\s"#, options: .regularExpression) != nil
        }

        if hasBullets {
            var items: [String] = []
            for line in rawLines {
                var content = line
                for p in bulletPrefixes where content.hasPrefix(p) {
                    content = String(content.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                    break
                }
                if let numRange = content.range(of: #"^\d+[\.\)]\s"#, options: .regularExpression) {
                    content = String(content[numRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                }
                items.append("<li>\(renderInline(content))</li>")
            }
            return "<ul class=\"speech-bullets\">\(items.joined())</ul>"
        }

        let paragraphs = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if paragraphs.count > 1 {
            return paragraphs.map { "<p style=\"margin: 0 0 10px 0; line-height: 1.65;\">\(renderInline($0))</p>" }.joined()
        } else {
            return "<p style=\"margin: 0; line-height: 1.65;\">\(renderInline(text))</p>"
        }
    }

    // ========================================================================
    // 10. Carbon Hotkeys & Swallowing Engine (Zero CoderPad Focus Theft)
    // ========================================================================
    func setupHotkeys() {
        var s = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { (_, ev, u) -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let del = Unmanaged<AppDelegate>.fromOpaque(u!).takeUnretainedValue()
            DispatchQueue.main.async { del.handleKey(hk.id) }
            return noErr
        }, 1, &s, Unmanaged.passUnretained(self).toOpaque(), nil)

        let opt = UInt32(optionKey)

        // Core Hotkeys (Strictly Single Option Chords - Explicit Manual Modes Opt+1/2/3):
        // Option + S           : Start Session Recording / Stitch Page
        // Option + Return      : Stop Session & Solve
        // Option + 1..3        : Switch modes (1=Behavioral/Projects/Concepts, 2=Coding Python 3, 3=System Design)
        // Option + A / 4 / O   : Actively suppressed (prevents å / ¢ / ø dead-key leaks)
        // Option + Q           : Clean Quit Application
        // Option + Z           : Stealth HUD Visibility Toggle
        // Option + I           : Interactive Mouse Toggle
        // Option + R           : Reset Session Buffers & Clear HUD
        // Option + Down Arrow  : Remote Scroll Down (+320px)
        // Option + Up Arrow    : Remote Scroll Up (-320px)
        // Option + [ or -      : Scale HUD Down (0.90x)
        // Option + ] or =      : Scale HUD Up (1.10x)
        // Option + Left Arrow  : Nudge HUD Left (-60px)
        // Option + Right Arrow : Nudge HUD Right (+60px)
        // Option + H           : Nudge HUD Left (-60px)
        // Option + L           : Nudge HUD Right (+60px)
        // Option + K or U      : Nudge HUD Up (+60px)
        // Option + J or D      : Nudge HUD Down (-60px)
        // Option + 5           : Snap Left Edge
        // Option + 6           : Snap Right Edge (Default side)
        // Option + 7 / 8       : Actively suppressed (prevents ¶ / • dead-key leaks)
        let binds: [(UInt32, Int)] = [
            (1, kVK_ANSI_S), (2, kVK_Return), (3, kVK_ANSI_1), (4, kVK_ANSI_2), (5, kVK_ANSI_3),
            (7, kVK_ANSI_Q), (8, kVK_ANSI_Z), (9, kVK_ANSI_I), (10, kVK_ANSI_R), (11, kVK_DownArrow), (12, kVK_UpArrow),
            (13, kVK_ANSI_LeftBracket), (14, kVK_ANSI_RightBracket), (15, kVK_ANSI_Minus), (16, kVK_ANSI_Equal),
            (17, kVK_LeftArrow), (18, kVK_RightArrow), (19, kVK_ANSI_H), (20, kVK_ANSI_L), (21, kVK_ANSI_K), (22, kVK_ANSI_J),
            (23, kVK_ANSI_U), (24, kVK_ANSI_D), (25, kVK_ANSI_5), (26, kVK_ANSI_6)
        ]
        for (id, code) in binds {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(code), opt, EventHotKeyID(signature: OSType(0x5350), id: id), GetApplicationEventTarget(), 0, &ref)
        }

        // Active key suppression matrix to swallow all remaining Option + key chords.
        let allCandidateKeys: [Int] = [
            kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
            kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
            kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
            kVK_ANSI_Y, kVK_ANSI_Z, kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
            kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_Equal, kVK_ANSI_Minus,
            kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_Semicolon, kVK_ANSI_Slash,
            kVK_ANSI_Quote, kVK_ANSI_Comma, kVK_ANSI_Period, kVK_ANSI_Grave, kVK_ANSI_Backslash
        ]
        let activeSet = Set(binds.map { $0.1 })
        for code in allCandidateKeys where !activeSet.contains(code) {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(code), opt, EventHotKeyID(signature: OSType(0x5350), id: 9999), GetApplicationEventTarget(), 0, &ref)
        }
    }

    func handleKey(_ id: UInt32) {
        switch id {
        case 1: startSessionRecording()
        case 2: stopSessionAndSolve()
        case 3: switchMode(.behavioralProjects)
        case 4: switchMode(.coding)
        case 5: switchMode(.systemDesign)
        case 7: cleanQuit()
        case 8: panel.alphaValue = panel.alphaValue > 0 ? 0 : opacity
        case 9: toggleInteractive()
        case 10: resetRound()
        case 11: webView.evaluateJavaScript("window.scrollBy({top: 320, behavior: 'smooth'});", completionHandler: nil)
        case 12: webView.evaluateJavaScript("window.scrollBy({top: -320, behavior: 'smooth'});", completionHandler: nil)
        case 13: scaleWindow(0.90) // Opt + [
        case 14: scaleWindow(1.10) // Opt + ]
        case 15: adjustOpacity(-0.20) // Opt + - : Decrease Opacity (more transparent / see-through)
        case 16: adjustOpacity(+0.20) // Opt + = : Increase Opacity (more solid / opaque)
        case 17, 19: moveWindow(dx: -60, dy: 0) // Opt + Left Arrow or Opt + H
        case 18, 20: moveWindow(dx: 60, dy: 0)  // Opt + Right Arrow or Opt + L
        case 21, 23: moveWindow(dx: 0, dy: 60)  // Opt + K or Opt + U (Up)
        case 22, 24: moveWindow(dx: 0, dy: -60) // Opt + J or Opt + D (Down)
        case 25: snapToEdge(.left)              // Opt + 5
        case 26: snapToEdge(.right)             // Opt + 6
        default: break
        }
    }

    // Zero-Focus Opacity & Transparency Control (Read behind HUD)
    func adjustOpacity(_ delta: CGFloat) {
        opacity = min(1.0, max(0.20, ((opacity + delta) * 100).rounded() / 100.0))
        panel.alphaValue = opacity
        let pct = Int((opacity * 100).rounded())
        let js = """
        (function() {
            var el = document.getElementById('hud-opacity-toast');
            if (!el) {
                el = document.createElement('div');
                el.id = 'hud-opacity-toast';
                el.style.cssText = 'position:fixed;bottom:16px;right:16px;background:rgba(15,23,42,0.9);color:#38bdf8;border:1px solid rgba(56,189,248,0.4);box-shadow:0 4px 12px rgba(0,0,0,0.15);padding:5px 12px;border-radius:6px;font-size:11px;font-weight:700;font-family:-apple-system,sans-serif;z-index:99999;pointer-events:none;transition:opacity 0.25s ease,transform 0.25s ease;';
                document.body.appendChild(el);
            }
            el.textContent = '🌓 HUD OPACITY: \(pct)%';
            el.style.opacity = '1'; el.style.transform = 'translateY(0)';
            clearTimeout(window.__opacityToastTimer);
            window.__opacityToastTimer = setTimeout(function() { el.style.opacity = '0'; el.style.transform = 'translateY(6px)'; }, 1200);
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
        print("🌓 Spatial HUD Opacity: \(pct)%")
    }

    // Zero-Focus Window Repositioning & Resizing Engine
    func moveWindow(dx: CGFloat, dy: CGFloat) {
        guard let s = NSScreen.main?.visibleFrame else { return }
        var f = panel.frame
        let newX = max(s.minX, min(s.maxX - f.width, f.origin.x + dx))
        let newY = max(s.minY, min(s.maxY - f.height, f.origin.y + dy))
        f.origin = CGPoint(x: newX, y: newY)
        panel.setFrame(f, display: true, animate: false)
    }

    enum ScreenEdge { case left, right }
    func snapToEdge(_ edge: ScreenEdge) {
        guard let s = NSScreen.main?.visibleFrame else { return }
        var f = panel.frame
        let margin: CGFloat = 20
        switch edge {
        case .left:  f.origin.x = s.minX + margin
        case .right: f.origin.x = s.maxX - f.width - margin
        }
        panel.setFrame(f, display: true, animate: false)
    }

    func scaleWindow(_ d: CGFloat) {
        guard let s = NSScreen.main?.visibleFrame else { return }
        var f = panel.frame
        let nw = max(340, min(s.width * 0.80, f.width * d))
        let nh = max(380, min(s.height, f.height * d))
        let newX = max(s.minX, min(s.maxX - nw, f.origin.x))
        let newY = max(s.minY, min(s.maxY - nh, f.maxY - nh))
        f.origin = CGPoint(x: newX, y: newY)
        f.size = CGSize(width: nw, height: nh)
        panel.setFrame(f, display: true, animate: false)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
