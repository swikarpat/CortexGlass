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
// 2. Capture-Protected Spatial HUD Panel (sharingType = .none + AVSampleBufferDisplayLayer.preventsCapture)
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
        // Defense-in-depth:
        // 1) sharingType = .none excludes the panel from SCStream, SCScreenshotManager,
        //    CGWindowListCreateImage, CGWindowListCreateImageFromArray, CGDisplayCreateImage, and screencapture.
        // 2) hasShadow = false + NO layer border on contentView ensures zero unprotected pixels leak
        //    to CGDisplayStream / AVCaptureScreenInput. All HUD visuals (incl. rounded corners & border)
        //    are rendered exclusively inside AVSampleBufferDisplayLayer with preventsCapture = true.
        sharingType = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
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
        contentView?.layer?.backgroundColor = NSColor.clear.cgColor
    }

    // Guarantee Zero Focus Theft: Never become Key or Main window so browser/CoderPad NEVER loses focus or triggers blur
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// Capture-Protected Display Surface:
// Displays Retina snapshots from an off-screen (orderOut) WKWebView inside an AVSampleBufferDisplayLayer
// with preventsCapture = true, blocking CGDisplayStream, AVCaptureScreenInput, SCStream, and screenshots.
class ProtectedHUDView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    var currentBorderColor: CGColor = NSColor(red: 0.05, green: 0.55, blue: 0.90, alpha: 0.90).cgColor
    var currentBorderWidth: CGFloat = 2.0
    var cornerRadius: CGFloat = 14.0
    private var lastCGImage: CGImage?

    var onContentClick: ((NSPoint) -> Void)?
    var onScroll: ((CGFloat, CGFloat) -> Void)?

    private var dragStartMouseLocation: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var isDraggingWindow = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        displayLayer.frame = bounds
        displayLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        displayLayer.videoGravity = .resizeAspectFill
        displayLayer.backgroundColor = NSColor.clear.cgColor
        displayLayer.isOpaque = false
        displayLayer.preventsCapture = true
        layer?.addSublayer(displayLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }

    func presentCGImage(_ cgImage: CGImage) {
        lastCGImage = cgImage
        enqueueCompositedFrame(cgImage)
    }

    func reCompositeCurrentFrame() {
        guard let cg = lastCGImage else { return }
        enqueueCompositedFrame(cg)
    }

    private func enqueueCompositedFrame(_ cgImage: CGImage) {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return }

        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb
        ) == kCVReturnSuccess, let pixelBuffer = pb else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let cs = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            if let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: bitmapInfo) {
                let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
                ctx.clear(fullRect)

                let scale = max(1.0, CGFloat(width) / max(1.0, bounds.width))
                let cr = cornerRadius * scale
                let bw = currentBorderWidth * scale
                let clipPath = CGPath(roundedRect: fullRect, cornerWidth: cr, cornerHeight: cr, transform: nil)

                ctx.saveGState()
                ctx.addPath(clipPath)
                ctx.clip()
                ctx.draw(cgImage, in: fullRect)
                ctx.restoreGState()

                if bw > 0 {
                    let inset = bw / 2.0
                    let strokeRect = fullRect.insetBy(dx: inset, dy: inset)
                    let strokePath = CGPath(roundedRect: strokeRect, cornerWidth: max(0, cr - inset), cornerHeight: max(0, cr - inset), transform: nil)
                    ctx.addPath(strokePath)
                    ctx.setStrokeColor(currentBorderColor)
                    ctx.setLineWidth(bw)
                    ctx.strokePath()
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var fmt: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &fmt) == noErr,
              let formatDesc = fmt else { return }

        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: formatDesc, sampleTiming: &timing, sampleBufferOut: &sb) == noErr,
              let sampleBuffer = sb else { return }

        if let arr = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        if displayLayer.sampleBufferRenderer.status == .failed {
            displayLayer.sampleBufferRenderer.flush()
        }
        displayLayer.preventsCapture = true
        displayLayer.sampleBufferRenderer.enqueue(sampleBuffer)
    }

    // Receive first click immediately even when window is not key/active
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let topY = bounds.height - loc.y
        // Top 85px is the HUD drag-bar & header, bottom 40px is the footer: initiate native window drag
        if topY <= 85 || topY >= (bounds.height - 40) {
            isDraggingWindow = true
            dragStartMouseLocation = NSEvent.mouseLocation
            dragStartWindowOrigin = window?.frame.origin
            return
        }
        isDraggingWindow = false
        onContentClick?(NSPoint(x: loc.x, y: topY))
    }

    override func mouseDragged(with event: NSEvent) {
        if isDraggingWindow, let startMouse = dragStartMouseLocation, let startOrigin = dragStartWindowOrigin, let win = window {
            let currentMouse = NSEvent.mouseLocation
            let deltaX = currentMouse.x - startMouse.x
            let deltaY = currentMouse.y - startMouse.y
            win.setFrameOrigin(NSPoint(x: startOrigin.x + deltaX, y: startOrigin.y + deltaY))
            return
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingWindow {
            isDraggingWindow = false
            dragStartMouseLocation = nil
            dragStartWindowOrigin = nil
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
        let dx = -event.scrollingDeltaX * factor
        let dy = -event.scrollingDeltaY * factor
        if abs(dx) > 0.01 || abs(dy) > 0.01 {
            onScroll?(dx, dy)
        }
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
    static let defaultModel = "gemini-helium"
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
        imageData: Data?,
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
        let capturedImageData = imageData

        activeTask = Task.detached(priority: .userInitiated) {
            let preferredModel = GeminiRESTEngine.resolvedPreferredModel()
            var candidateModels = [preferredModel]
            for fallback in ["gemini-3.8-flash", "gemini-3.6-flash", "gemini-3-flash-preview", "gemini-flash-latest"] {
                if !candidateModels.contains(fallback) { candidateModels.append(fallback) }
            }
            var lastErrorMsg = "Failed to connect"

            // Build multi-turn contents once; attach current screenshot only to the latest user turn.
            var contents: [[String: Any]] = capturedHistory.map { turn in
                ["role": turn.role, "parts": [["text": turn.text]]]
            }
            var currentParts: [[String: Any]] = [["text": capturedUserText]]
            if let imgData = capturedImageData, !imgData.isEmpty {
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
                request.timeoutInterval = 15.0

                var genConfig: [String: Any] = [
                    "temperature": 0.1,
                    "maxOutputTokens": 4096
                ]

                let modelLabel: String
                if model.hasPrefix("gemini-2.5") {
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
class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, SCStreamOutput {
    var panel: SpatialPanel!
    var protectedView: ProtectedHUDView!
    var renderPanel: NSPanel!
    var webView: WKWebView!
    var opacity: CGFloat = 1.0
    var questionBuffer = ""

    private var isSnapshotting = false
    private var needsAnotherSnapshot = false
    private var snapshotWorkItem: DispatchWorkItem?
    private var streamRefreshTimer: Timer?
    private var pulseTimer: Timer?

    // High-Resolution Latency Telemetry, Multi-Turn History & Streaming State
    var solveStartTime: Date?
    var isSolving: Bool = false
    var streamingBuffer = ""
    var isAwaitingStreamDOM = false
    var pendingFinalRender: (() -> Void)?
    var conversationHistory: [(mode: Mode, turn: ConversationTurn)] = []
    let maxHistoryTurnsPerMode = 10 // 5 user/model pairs per mode

    // 4-Mode Cognitive Routing Engine (Default: Coding / DSA)
    enum Mode {
        case coding, systemDesign, behavioral, projectDeepDive

        var color: CGColor {
            let d = AppDelegate.isDaylightTheme()
            switch self {
            case .coding:          return (d ? NSColor(red: 0.05, green: 0.55, blue: 0.90, alpha: 0.90) : NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95)).cgColor
            case .systemDesign:    return (d ? NSColor(red: 0.50, green: 0.25, blue: 0.85, alpha: 0.90) : NSColor(red: 0.65, green: 0.33, blue: 0.97, alpha: 0.95)).cgColor
            case .behavioral:      return (d ? NSColor(red: 0.88, green: 0.20, blue: 0.35, alpha: 0.90) : NSColor(red: 0.96, green: 0.25, blue: 0.37, alpha: 0.95)).cgColor
            case .projectDeepDive: return (d ? NSColor(red: 0.85, green: 0.50, blue: 0.05, alpha: 0.90) : NSColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 0.95)).cgColor
            }
        }

        var label: String {
            switch self {
            case .coding: return "Coding / DSA"
            case .systemDesign: return "System Design (ASCII & Scaled Architecture)"
            case .behavioral: return "Leadership & Behavioral (STAR Method)"
            case .projectDeepDive: return "AI Concepts & Projects (Multi-Agent, Theory & Retrospectives)"
            }
        }

        var tag: String {
            switch self {
            case .coding: return "CODING / DSA"
            case .systemDesign: return "SYSTEM DESIGN"
            case .behavioral: return "BEHAVIORAL (STAR)"
            case .projectDeepDive: return "AI CONCEPTS & PROJECTS"
            }
        }
    }

    var currentMode: Mode = .coding

    func switchMode(_ mode: Mode) {
        currentMode = mode
        print("🔀 Mode Switched: \(mode.label)")
        updateBorder()
        if !isSolving && !isSessionRecording {
            renderIdleHUD()
        }
    }

    // Manual Session Recording State, 5s Pre-Roll Buffer & Multi-Turn Counter
    var isSessionRecording: Bool = false
    var isAudioListening = true
    var speechDuration: Double = 0
    var silenceDuration: Double = 0
    var audioStream: SCStream?
    var audioSamples: [Float] = []
    var preRollBuffer: [Float] = []
    let audioQueue = DispatchQueue(label: "com.swikar.audio.q", qos: .userInteractive)
    var solveCount: Int = 0

    var isScreenWatching = false
    var lastScreenText: String = ""
    var screenDebounceWorkItem: DispatchWorkItem?
    let visionQueue = DispatchQueue(label: "com.swikar.vision.diff", qos: .userInteractive)

    // ========================================================================
    // Lifecycle Initialization
    // ========================================================================
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let s = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let hudRect = NSRect(x: s.maxX - 560, y: s.maxY - 740, width: 540, height: 720)
        panel = SpatialPanel(rect: hudRect)
        panel.delegate = self
        panel.alphaValue = opacity

        // Visible window hosts ONLY the capture-protected AVSampleBufferDisplayLayer view
        protectedView = ProtectedHUDView(frame: panel.contentView!.bounds)
        protectedView.autoresizingMask = [.width, .height]
        protectedView.onContentClick = { [weak self] pt in self?.forwardContentClick(topLeftPoint: pt) }
        protectedView.onScroll = { [weak self] dx, dy in self?.forwardScroll(dx: dx, dy: dy) }
        panel.contentView?.addSubview(protectedView)
        updateBorder()

        // Off-screen WebKit engine (never ordered on screen -> zero WindowServer pixels to leak!)
        renderPanel = NSPanel(
            contentRect: NSRect(x: -20000, y: -20000, width: hudRect.width, height: hudRect.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        renderPanel.sharingType = .none
        renderPanel.ignoresMouseEvents = true
        renderPanel.isOpaque = false
        renderPanel.backgroundColor = .clear
        renderPanel.orderOut(nil)

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: renderPanel.contentView!.bounds, configuration: cfg)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        renderPanel.contentView?.addSubview(webView)

        setupHotkeys()
        renderIdleHUD()
        panel.orderFront(nil)

        // Automatically sync with MacBook Pro system theme (Daylight vs Night/Dark) and sunrise/sunset schedules
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            print("🌓 MacBook Pro Appearance Changed -> Auto-adjusting HUD theme...")
            self.updateBorder()
            if !self.isSolving && !self.isSessionRecording {
                self.renderIdleHUD()
            }
        }

        // Hands-Free Sentinel Boot: Auto-start audio tap (Mode strictly locked to Coding / DSA default)
        startAudioCapture()
        startScreenWatcher()
        let themeName = AppDelegate.isDaylightTheme() ? "Daylight (Light Glass)" : "Night (Dark Glass)"
        let activeModel = GeminiRESTEngine.resolvedPreferredModel()
        print("🚀 CortexGlass Online: Direct Gemini REST Engine ACTIVE (\(activeModel)). Mode: \(currentMode.label)")
        print("🛡️ Display Protection: AVSampleBufferDisplayLayer.preventsCapture = true + sharingType = .none (off-screen WKWebView)")
        print("🌓 Theme Engine: Synced with MacBook Pro System Appearance & Schedule -> \(themeName)")
        print("🖱️  Mouse Control: Drag top header to move, drag edges to resize, trackpad to scroll (Zero CoderPad Focus Loss)")
        print("⌨️  Hotkeys: Opt+S (Record), Opt+Return (Stop & Solve), Opt+Down/Up (Scroll), Opt+Left/Right (Move), Opt+[/] (Resize), Opt+I (Lock), Opt+O (Quit)")
    }

    func windowDidResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) == panel, let bounds = panel.contentView?.bounds else { return }
        if renderPanel != nil {
            renderPanel.setContentSize(bounds.size)
            webView.frame = NSRect(origin: .zero, size: bounds.size)
        }
        scheduleSnapshot(delay: 0.02)
    }

    // Dynamic Border Visual Feedback (drawn inside protected AVSampleBufferDisplayLayer frame):
    func updateBorder() {
        let isDaylight = AppDelegate.isDaylightTheme()
        let borderColor: CGColor
        let borderWidth: CGFloat
        if isSessionRecording {
            borderColor = isDaylight ?
                NSColor(red: 0.88, green: 0.20, blue: 0.15, alpha: 1.0).cgColor :
                NSColor(red: 0.95, green: 0.35, blue: 0.15, alpha: 1.0).cgColor // ACTIVE RECORDING
            borderWidth = 2.5
        } else if isSolving {
            borderColor = isDaylight ?
                NSColor(red: 0.85, green: 0.60, blue: 0.05, alpha: 1.0).cgColor :
                NSColor(red: 1.0, green: 0.78, blue: 0.15, alpha: 1.0).cgColor // SOLVING
            borderWidth = 2.5
        } else if !panel.isInteractive {
            // Locked click-through mode: subtle semi-transparent border
            borderColor = isDaylight ?
                NSColor(red: 0.60, green: 0.65, blue: 0.75, alpha: 0.45).cgColor :
                NSColor(red: 0.40, green: 0.45, blue: 0.55, alpha: 0.45).cgColor
            borderWidth = 1.5
        } else {
            // Default interactive mouse control: Mode color (Daylight Sky Blue, etc.)
            borderColor = currentMode.color
            borderWidth = 2.0
        }
        if protectedView != nil {
            protectedView.currentBorderColor = borderColor
            protectedView.currentBorderWidth = borderWidth
            protectedView.reCompositeCurrentFrame()
        }
        updatePulseTimer()
    }

    // Coalesced Retina Snapshot Pipeline -> Protected AVSampleBufferDisplayLayer
    func scheduleSnapshot(delay: TimeInterval = 0.016) {
        snapshotWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.performSnapshot()
        }
        snapshotWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func performSnapshot() {
        guard webView != nil, protectedView != nil else { return }
        guard !isSnapshotting else {
            needsAnotherSnapshot = true
            return
        }
        let targetSize = panel.contentView?.bounds.size ?? .zero
        guard targetSize.width > 1, targetSize.height > 1 else { return }
        if renderPanel.contentView?.bounds.size != targetSize {
            renderPanel.setContentSize(targetSize)
            webView.frame = NSRect(origin: .zero, size: targetSize)
        }

        isSnapshotting = true
        let snapCfg = WKSnapshotConfiguration()
        snapCfg.rect = NSRect(origin: .zero, size: targetSize)
        snapCfg.afterScreenUpdates = true
        webView.takeSnapshot(with: snapCfg) { [weak self] image, _ in
            guard let self = self else { return }
            self.isSnapshotting = false
            if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                self.protectedView.presentCGImage(cg)
            }
            if self.needsAnotherSnapshot {
                self.needsAnotherSnapshot = false
                self.performSnapshot()
            }
        }
    }

    private func updatePulseTimer() {
        let shouldPulse = isSessionRecording || isSolving
        if shouldPulse && pulseTimer == nil {
            pulseTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                self?.scheduleSnapshot(delay: 0)
            }
        } else if !shouldPulse && pulseTimer != nil {
            pulseTimer?.invalidate()
            pulseTimer = nil
        }
    }

    private func startStreamRefreshTimer() {
        streamRefreshTimer?.invalidate()
        streamRefreshTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            self?.scheduleSnapshot(delay: 0)
        }
    }

    private func stopStreamRefreshTimer() {
        streamRefreshTimer?.invalidate()
        streamRefreshTimer = nil
    }

    private func forwardScroll(dx: CGFloat, dy: CGFloat) {
        webView.evaluateJavaScript("window.scrollBy({left: \(dx), top: \(dy), behavior: 'auto'});") { [weak self] _, _ in
            self?.scheduleSnapshot(delay: 0.01)
        }
    }

    private func forwardContentClick(topLeftPoint pt: NSPoint) {
        let js = """
        (function() {
            const el = document.elementFromPoint(\(pt.x), \(pt.y));
            if (!el) return null;
            const btn = el.closest('.copy-btn, button, a');
            if (!btn) return null;
            if (btn.classList && btn.classList.contains('copy-btn')) {
                const text = window.__rawCopyText || (document.getElementById('code-snippet') ? document.getElementById('code-snippet').innerText : '');
                btn.click();
                return { kind: 'copy', text: text };
            }
            btn.click();
            return { kind: 'click', text: '' };
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self, let dict = result as? [String: Any], let kind = dict["kind"] as? String else { return }
            if kind == "copy", let text = dict["text"] as? String, !text.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                print("📋 Copied \(text.count) chars to clipboard (protected HUD).")
                self.scheduleSnapshot(delay: 0.02)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.65) { [weak self] in
                    self?.scheduleSnapshot(delay: 0)
                }
            } else {
                self.scheduleSnapshot(delay: 0.03)
            }
        }
    }

    // Option + I : Toggle mouse interactivity, dragging, and resizing (Zero CoderPad Focus Loss)
    func toggleInteractive() {
        panel.isInteractive.toggle()
        panel.ignoresMouseEvents = !panel.isInteractive
        updateBorder()
        print(panel.isInteractive ? "🖱️ Mouse Control ACTIVE (Zero Focus Theft: CoderPad remains 100% focused)" : "🔒 Locked Stealth Click-Through Active")
    }

    // Option + R : Reset session buffers, multi-turn history, and clear HUD
    func resetRound() {
        GeminiRESTEngine.shared.cancel()
        questionBuffer = ""
        isSessionRecording = false
        isSolving = false
        solveStartTime = nil
        solveCount = 0
        streamingBuffer = ""
        isAwaitingStreamDOM = false
        pendingFinalRender = nil
        conversationHistory.removeAll()
        audioQueue.sync {
            audioSamples.removeAll()
            preRollBuffer.removeAll()
            speechDuration = 0
            silenceDuration = 0
        }
        lastScreenText = ""
        screenDebounceWorkItem?.cancel()
        try? FileManager.default.removeItem(atPath: "/tmp/cortex_audio_stream.wav")

        stopStreamRefreshTimer()
        renderIdleHUD()
        print("🔄 Session context, conversation history, audio buffers, and screen caches cleanly purged.")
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
                return
            } else if !streamingBuffer.isEmpty {
                setStreamText(streamingBuffer)
            }
        }
        scheduleSnapshot(delay: 0.02)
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
            if preRollBuffer.count > 80000 {
                preRollBuffer.removeFirst(preRollBuffer.count - 80000)
            }
        }
    }

    nonisolated static func transcribeSamples(_ samples: [Float]) -> String {
        var pcm = Data()
        pcm.reserveCapacity(samples.count * 2)
        for s in samples {
            let iv = Int16(max(-1.0, min(1.0, s)) * 32767.0).littleEndian
            withUnsafeBytes(of: iv) { pcm.append(contentsOf: $0) }
        }

        let wav = makeWav(size: pcm.count) + pcm
        try? wav.write(to: URL(fileURLWithPath: "/tmp/cortex_audio_stream.wav"))

        let whisperPaths = [
            "/usr/local/bin/whisper-engine/whisper-cli",
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli"
        ]
        let whisperBin = whisperPaths.first { FileManager.default.fileExists(atPath: $0) } ?? "/opt/homebrew/bin/whisper-cli"

        let modelPaths = [
            "/usr/local/bin/whisper-engine/ggml-base.en.bin",
            "/opt/homebrew/share/whisper-cpp/models/ggml-base.en.bin"
        ]
        let modelBin = modelPaths.first { FileManager.default.fileExists(atPath: $0) } ?? "/usr/local/bin/whisper-engine/ggml-base.en.bin"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: whisperBin)
        p.arguments = ["-m", modelBin, "-f", "/tmp/cortex_audio_stream.wav", "--no-timestamps", "-nt", "-t", "8"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()

        guard (try? p.run()) != nil else { return "" }
        p.waitUntilExit()

        guard let txt = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) else { return "" }
        let cleaned = txt.replacingOccurrences(of: "[BLANK_AUDIO]", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased() == "you" || cleaned.lowercased() == "thank you" || cleaned.lowercased() == "." {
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

    func captureScreenContext() async -> ScreenSnapshot {
        guard CGPreflightScreenCaptureAccess() else {
            print("⚠️ Screen recording permission not yet granted in System Settings.")
            return ScreenSnapshot(ocrText: "", jpegData: nil, lineCount: 0)
        }

        // Guarantee 100% Zero HUD Self-Capture:
        // Temporarily set HUD alphaValue = 0 so macOS WindowServer renders ONLY the background/CoderPad
        let savedAlpha = await MainActor.run { () -> CGFloat in
            let current = self.panel.alphaValue
            self.panel.alphaValue = 0
            return current
        }

        do {
            // 25ms yield allows macOS WindowServer compositor to refresh backing framebuffer
            try? await Task.sleep(nanoseconds: 25_000_000)

            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = c.displays.first else {
                await MainActor.run { self.panel.alphaValue = savedAlpha }
                return ScreenSnapshot(ocrText: "", jpegData: nil, lineCount: 0)
            }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let f = SCContentFilter(display: d, excludingWindows: c.windows.filter { $0.owningApplication?.processID == myPID })

            let cfg = SCStreamConfiguration()
            cfg.width = Int(d.width)
            cfg.height = Int(d.height)
            cfg.showsCursor = false

            let img = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)

            // Immediately restore HUD window to exact prior alpha (preserves stealth Opt+Z state too)
            await MainActor.run {
                self.panel.alphaValue = savedAlpha
            }

            let jpegData = AppDelegate.encodeResizedJPEG(from: img)

            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: img, options: [:]).perform([req])

            let formatted = AppDelegate.formatSortedOCR(results: req.results ?? [])
            return ScreenSnapshot(ocrText: formatted.text, jpegData: jpegData, lineCount: formatted.lineCount)
        } catch {
            await MainActor.run {
                self.panel.alphaValue = savedAlpha
            }
            return ScreenSnapshot(ocrText: "", jpegData: nil, lineCount: 0)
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
            return ("📐 Scope & Capacity Estimates", "🏗️ Monospace ASCII Architecture", "⚖️ Subsystems & Trade-offs", "Copy Architecture", "architecture.txt")
        case .behavioral:
            return ("🎯 Situation & Task (20s Script)", "⚡ Leadership Actions Taken (40s Script)", "📈 Quantified Business Results (15s Script)", "Copy Notes", "snippet.txt")
        case .projectDeepDive:
            return ("🗣️ Direct Verbal Answer (Read Aloud)", "🧠 Core Concepts & Architectural Mechanisms", "📊 Practical Experience & Scale Hook", "Copy Notes", "snippet.txt")
        }
    }

    func buildSystemInstruction(mode: Mode) -> String {
        if mode == .coding {
            return """
            ROLE: Senior Software Engineer in a live technical coding interview on CoderPad.
            LANGUAGE: Always write Python 3 (matching the function signature shown on screen).
            STYLE: Write in clean first-person ("I"). Never output meta-commentary or dense essays.
            MULTI-TURN RULE: If prior turns exist in this conversation, treat the latest message as a follow-up amendment — remember your earlier solution, variable names, and trade-offs, and patch only what changed instead of rewriting unchanged working code.

            CRITICAL INSTRUCTION FOR "THOUGHT OUT LOUD":
            Format Section 1 as EXACTLY 3 clear bullet points (each starting with '- ', 1-2 punchy conversational sentences to speak aloud).

            ALWAYS OUTPUT EXACTLY THESE 3 MARKDOWN HEADERS:
            ### 1. THOUGHT OUT LOUD
            - **...:** ...
            - **...:** ...
            - **...:** ...

            ### 2. PYTHON IMPLEMENTATION
            ```python
            # Clean, minimal, production-grade Python 3 code (or targeted patch on follow-up).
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

        if mode == .projectDeepDive || mode == .behavioral {
            let vault = loadContextVault()
            if !vault.isEmpty {
                sys += "\n\nGROUND TRUTH CONTEXT (My technical career history, projects, and numbers):\n\(vault)"
            }
        }
        return sys
    }

    func buildUserPrompt(mode: Mode, spokenInput: String, screenContext: String, isFollowUp: Bool, hasImage: Bool) -> String {
        let spokenBlock = spokenInput.isEmpty
            ? "NO NEW SPOKEN AUDIO CAPTURED FOR THIS TURN (rely on the screen state and prior conversation)."
            : "\"\(spokenInput)\""
        let screenBlock = screenContext.isEmpty ? "(No OCR text detected)" : screenContext
        let visionNote = hasImage
            ? "\nNOTE: A live screenshot of the screen is attached alongside the OCR text. Inspect it directly for diagrams, whiteboard arrows, code indentation, highlighting, and error messages."
            : ""

        if mode == .coding {
            let label = isFollowUp ? "INTERVIEWER FOLLOW-UP QUERY" : "INTERVIEWER AUDIO"
            let bullets = isFollowUp
                ? """
                - **Follow-up Adaptation:** Directly address the new constraint and explain the algorithmic adjustment preserving optimal complexity.
                - **Targeted Patch:** Specify the exact function or lines to update without rewriting unchanged code.
                - **Discuss Aloud:** 1 natural collaborative check-in before updating.
                """
                : """
                - **Approach & Complexity:** Chosen optimal approach, why it is optimal, and target Big-O time and space.
                - **Mechanism & Edge Cases:** Core data structure/pointer logic and how boundaries, duplicates, or empty inputs are handled.
                - **Discuss Aloud:** 1 natural collaborative question confirming alignment before coding.
                """
            let codeHint = isFollowUp ? "# Only the modified function or patched lines" : "# Clean, minimal Python 3 solution matching CoderPad signature"
            return """
            \(isFollowUp ? "FOLLOW-UP AMENDMENT TO PREVIOUS CODING SOLUTION." : "NEW CODING PROBLEM.")
            \(label):
            \(spokenBlock)

            CURRENT SCREEN / CODERPAD OCR:
            \(screenBlock)\(visionNote)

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
                INTERVIEWER UPDATE: \(spokenBlock)
                CURRENT SCREEN CONTEXT:
                \(screenBlock)\(visionNote)

                OUTPUT EXACTLY:
                ### 1. ARCHITECTURAL SCOPE & AMENDMENT
                2 to 3 crisp first-person sentences directly answering the new constraint or question.

                ### 2. UPDATED ASCII ARCHITECTURE
                ```
                # Show ONLY the modified subsystem or updated data flow
                ```

                ### 3. TRADEOFFS & IMPACT
                - Latency / Throughput Impact: ...
                - Storage / Bottleneck / Failure Modes: ...
                - Cost & Operational Trade-offs: ...
                """
            }
            return """
            SYSTEM DESIGN SCENARIO: \(spokenBlock)
            SCREEN CONTEXT:
            \(screenBlock)\(visionNote)

            OUTPUT EXACTLY:
            ### 1. ARCHITECTURAL SCOPE & CAPACITY ESTIMATES
            2 to 3 sentences establishing core capacity estimates (QPS/TPS, read/write ratio, bandwidth, storage) and latency SLAs (p99 < 20ms).

            ### 2. MONOSPACE ASCII ARCHITECTURE
            ```
            [Client] --> [API Gateway / LB] --> [Microservices] --> [Datastore / Cache]
            ```

            ### 3. CORE SUBSYSTEMS & DISTRIBUTED TRADEOFFS
            - Storage & Sharding Keys: Partition key selection, hot-partition mitigation.
            - Caching Strategy: Cache-aside vs write-through, eviction policy, stampede mitigation.
            - Failure Modes & Resilience: Circuit breakers, idempotency, backpressure.
            """

        case .behavioral:
            if isFollowUp {
                return """
                FOLLOW-UP TO PREVIOUS BEHAVIORAL ANSWER.
                INTERVIEWER FOLLOW-UP: \(spokenBlock)
                SCREEN CONTEXT:
                \(screenBlock)\(visionNote)

                OUTPUT EXACTLY:
                ### 1. DIRECT FOLLOW-UP ANSWER (15s Script)
                Crisp first-person response addressing the exact follow-up.

                ### 2. CONCRETE ACTIONS & DECISIONS (30s Script)
                2 to 3 specific engineering decisions, trade-offs, or leadership actions I took.

                ### 3. OUTCOME & LESSON LEARNED (15s Script)
                Concrete result, metric, or what I would do differently today.
                """
            }
            return """
            LEADERSHIP & BEHAVIORAL QUERY: \(spokenBlock)
            SCREEN CONTEXT:
            \(screenBlock)\(visionNote)

            OUTPUT EXACTLY IN STRUCTURED STAR FORMAT:
            ### 1. SITUATION & TASK (20s Script)
            High-stakes business crisis or technical constraint.

            ### 2. LEADERSHIP ACTIONS TAKEN (40s Script)
            3 concrete engineering leadership actions I personally spearheaded.

            ### 3. QUANTIFIED BUSINESS RESULTS (15s Script)
            Concrete revenue protected, fraud loss reduction, or cost savings achieved.
            """

        case .projectDeepDive:
            return """
            \(isFollowUp ? "FOLLOW-UP TO PREVIOUS AI / ARCHITECTURE / PROJECT DISCUSSION." : "TECHNICAL / AI / ARCHITECTURAL QUERY.")
            INTERVIEWER QUERY: \(spokenBlock)
            SCREEN CONTEXT:
            \(screenBlock)\(visionNote)

            INSTRUCTIONS:
            - If theoretical/conceptual (Multi-Agent, ReAct loops, LangGraph/CrewAI, tool calling, RAG, vector similarity, fine-tuning vs prompting, latency/eval trade-offs): explain directly with depth and clarity.
            - If about a past project or system architecture: ground directly in my real-world metrics and stack from Ground Truth Context.

            OUTPUT EXACTLY:
            ### 1. DIRECT VERBAL ANSWER (Read Aloud)
            2 to 3 crisp, authoritative sentences to say aloud immediately.

            ### 2. CORE CONCEPTS & ARCHITECTURAL MECHANISMS
            3 to 4 concise bullet points covering under-the-hood mechanisms, key trade-offs, and production tools/frameworks.

            ### 3. PRACTICAL EXPERIENCE & SCALE HOOK
            1 to 2 punchy sentences sharing a practical takeaway, rule of thumb, or real-world metric from production experience.
            """
        }
    }

    // ========================================================================
    // 8. Session Recording & Execution State Machine
    // ========================================================================
    func startSessionRecording() {
        GeminiRESTEngine.shared.cancel()
        if audioStream == nil && CGPreflightScreenCaptureAccess() {
            startAudioCapture()
        }
        isSessionRecording = true
        isSolving = false
        audioQueue.sync {
            audioSamples = preRollBuffer
            preRollBuffer.removeAll()
            speechDuration = Double(audioSamples.count) / 16000.0
            silenceDuration = 0
        }

        Task { @MainActor in
            let baseline = await self.captureScreenContext()
            if !baseline.ocrText.isEmpty { self.lastScreenText = baseline.ocrText }
        }
        self.updateBorder()
        self.renderRecordingHUD()
        print("🎙️ Session Recording STARTED (Listening & Watching)...")
    }

    func stopSessionAndSolve() {
        let t0 = Date()
        let activeMode = self.currentMode
        let priorHistory = self.modeHistory(for: activeMode)
        let priorTurnCount = self.modeSolveCount(for: activeMode)
        let isFollowUp = priorTurnCount > 0

        self.solveStartTime = t0
        self.isSolving = true
        self.isSessionRecording = false
        self.pendingFinalRender = nil
        self.updateBorder()
        self.renderSolvingHUD()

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
            // Step 1: Simultaneously run Whisper on accumulated audio and capture screen OCR + JPEG
            async let whisperTask: (text: String, dur: Double) = Task.detached(priority: .userInitiated) { () -> (String, Double) in
                let tStart = Date()
                if samples.count >= 3200 {
                    let res = AppDelegate.transcribeSamples(samples)
                    return (res, Date().timeIntervalSince(tStart))
                } else {
                    return ("", 0.0)
                }
            }.value

            let tOcrStart = Date()
            async let screenTask: (snapshot: ScreenSnapshot, dur: Double) = {
                let res = await self.captureScreenContext()
                return (res, Date().timeIntervalSince(tOcrStart))
            }()

            let (whisperRes, screenRes) = await (whisperTask, screenTask)

            // Never reuse stale questionBuffer from a previous round when no new audio was captured
            let spoken = whisperRes.text
            self.questionBuffer = whisperRes.text
            if !spoken.isEmpty {
                print("⏱️ [\(String(format: "%.3f", Date().timeIntervalSince(t0)))s] Whisper Transcription: \"\(spoken)\" (took \(String(format: "%.3f", whisperRes.dur))s)")
            } else {
                print("⏱️ [\(String(format: "%.3f", Date().timeIntervalSince(t0)))s] Whisper: No new audio this turn (took \(String(format: "%.3f", whisperRes.dur))s)")
            }

            if !screenRes.snapshot.ocrText.isEmpty {
                self.lastScreenText = screenRes.snapshot.ocrText
            }
            let screenContext = screenRes.snapshot.ocrText.isEmpty ? self.lastScreenText : screenRes.snapshot.ocrText
            let imgBytes = screenRes.snapshot.jpegData?.count ?? 0
            print("⏱️ [\(String(format: "%.3f", Date().timeIntervalSince(t0)))s] Screen Capture & Vision OCR: \(screenRes.snapshot.lineCount) lines, JPEG \(imgBytes / 1024) KB (took \(String(format: "%.3f", screenRes.dur))s)")

            if spoken.isEmpty && screenContext.isEmpty && screenRes.snapshot.jpegData == nil {
                self.isSolving = false
                self.updateBorder()
                self.renderErrorHUD("No interviewer audio or screen content captured. Check Screen & System Audio permission or press Opt+S before speaking.")
                return
            }

            let systemInstruction = self.buildSystemInstruction(mode: activeMode)
            let userPrompt = self.buildUserPrompt(
                mode: activeMode,
                spokenInput: spoken,
                screenContext: screenContext,
                isFollowUp: isFollowUp,
                hasImage: screenRes.snapshot.jpegData != nil
            )
            // Compact text-only history summary for subsequent multi-turn requests (excludes base64 image)
            let compactScreen = screenContext.count > 4000 ? String(screenContext.prefix(4000)) + "\n...(truncated)" : screenContext
            let historyUserSummary = "INTERVIEWER: \(spoken.isEmpty ? "(no new audio)" : spoken)\nSCREEN OCR:\n\(compactScreen)"

            let prepTime = Date().timeIntervalSince(t0)
            print("⏱️ [\(String(format: "%.3f", prepTime))s] Local Context Ready (history turns: \(priorHistory.count)). Connecting to Gemini REST API...")

            self.streamingBuffer = ""
            self.renderStreamingHUDHeader(mode: activeMode, isFollowUp: isFollowUp, followUpNumber: priorTurnCount)
            self.startStreamRefreshTimer()

            // Step 2: Stream directly from Gemini REST API (gemini-helium default, thinkingLevel: LOW)
            GeminiRESTEngine.shared.streamCompletion(
                systemInstruction: systemInstruction,
                history: priorHistory,
                userText: userPrompt,
                imageData: screenRes.snapshot.jpegData,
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
                    self.stopStreamRefreshTimer()
                    self.appendConversationPair(mode: activeMode, userText: historyUserSummary, modelText: fullText)
                    self.solveCount = self.modeSolveCount(for: self.currentMode)
                    self.isSolving = false
                    self.updateBorder()

                    let finalize: () -> Void = {
                        self.finishStreamingCards(
                            mode: activeMode,
                            rawText: fullText,
                            modelName: modelName,
                            roundLabel: isFollowUp ? "Follow-Up #\(priorTurnCount)" : "Initial Problem"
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
                    self.stopStreamRefreshTimer()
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
    // 9. Auto-Adaptive System Theme Engine (Synced with MacBook Pro Appearance & Timing)
    // ========================================================================
    static func isDaylightTheme() -> Bool {
        // 1. Explicit user environment override (e.g., HUD_THEME=daylight or HUD_THEME=dark)
        if let env = ProcessInfo.processInfo.environment["HUD_THEME"]?.lowercased(), !env.isEmpty {
            if env == "daylight" || env == "light" { return true }
            if env == "dark" || env == "night" { return false }
        }

        // 2. macOS System Appearance (Matches System Settings -> Appearance: Light / Dark / Auto)
        // When Auto is enabled, macOS automatically flips AppleInterfaceStyle between Light (nil) and Dark at sunrise/sunset.
        if let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle"), style.lowercased().contains("dark") {
            return false // MacBook Pro is in Dark / Night mode
        }
        if NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return false // macOS effective appearance resolved to DarkAqua
        }

        // 3. Timing fallback: Daylight between 7:00 AM and 7:00 PM (19:00) local MacBook time
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 7 || hour >= 19 {
            return false // Night mode
        }

        return true // Daylight mode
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
        pre { background: var(--code-bg); border: 1px solid var(--code-border); border-radius: 8px; padding: 12px 14px; overflow-x: auto; font-family: 'SF Mono', Menlo, Monaco, Consolas, monospace; font-size: 12.5px; line-height: 1.5; color: var(--code-text); }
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

    func renderHUD(
        badge: String,
        pillHtml: String = "",
        body: String,
        footerLeft: String = "",
        footerRight: String = "",
        footerAlways: Bool = false,
        scripts: String = ""
    ) {
        let footerHtml = (footerAlways || !footerLeft.isEmpty || !footerRight.isEmpty) ? """
        <div class="footer">
            <span id="footer-left">\(footerLeft)</span>
            <span id="footer-right">\(footerRight)</span>
        </div>
        """ : ""
        let pillSlotHtml = pillHtml.isEmpty
            ? "<div id=\"status-pill-slot\" style=\"display:none;\"></div>"
            : "<div id=\"status-pill-slot\">\(pillHtml)</div>"

        let html = """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>\(baseCSS())</style></head><body>
        <div class="drag-bar"><div class="drag-handle"></div></div>
        <div class="header">
            <div class="brand">SPATIAL HUD</div>
            <div class="mode-badge" id="mode-badge">\(badge)</div>
            \(pillSlotHtml)
        </div>
        \(body)
        \(footerHtml)
        \(scripts)
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    func renderIdleHUD() {
        let preferredModel = GeminiRESTEngine.resolvedPreferredModel()
        let thinkingLabel: String
        if preferredModel.hasPrefix("gemini-2.5") {
            let budget = Int(ProcessInfo.processInfo.environment["GEMINI_THINKING_BUDGET"] ?? "512") ?? 512
            thinkingLabel = budget > 0 ? "Low Thinking" : "Sub-second"
        } else {
            let level = GeminiRESTEngine.normalizedThinkingLevel(for: preferredModel)
            thinkingLabel = "\(level.capitalized) Thinking"
        }
        let modelBadge = "\(preferredModel) • \(thinkingLabel)"
        let themeBadge = isDaylightTheme() ? "☀️ Daylight" : "🌙 Night"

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
                <span class="pill pill-ready">Active: \(currentMode.tag)</span>
            </div>
        </div>

        <div class="card" style="margin-bottom: 12px; padding: 14px 16px;">
            <div class="card-label label-speech"><span>INTERVIEW MODES (PRESS TO SWITCH)</span></div>
            <div style="display: flex; flex-direction: column; gap: 8px; font-size: 12px;">
                <div style="display: flex; align-items: baseline; gap: 8px;">
                    <span class="hk" style="min-width: 66px; text-align: center;">Opt + 1</span>
                    <div><strong style="color: var(--accent);">Coding / DSA</strong> <span style="color: var(--text-muted);">(Default)</span> — Thought Out Loud + Python 3 + Complexity</div>
                </div>
                <div style="display: flex; align-items: baseline; gap: 8px;">
                    <span class="hk" style="min-width: 66px; text-align: center;">Opt + 2</span>
                    <div><strong style="color: var(--accent);">System Design</strong> — Scope & Capacity + Monospace ASCII + Trade-offs</div>
                </div>
                <div style="display: flex; align-items: baseline; gap: 8px;">
                    <span class="hk" style="min-width: 66px; text-align: center;">Opt + 3</span>
                    <div><strong style="color: var(--accent);">Behavioral / Leadership</strong> — STAR Format (Situation, Actions, Quantified Results)</div>
                </div>
                <div style="display: flex; align-items: baseline; gap: 8px;">
                    <span class="hk" style="min-width: 66px; text-align: center;">Opt + 4</span>
                    <div><strong style="color: var(--accent);">AI Concepts & Projects</strong> — Multi-Agent, RAG, Theoretical AI & Past Projects</div>
                </div>
            </div>
        </div>

        <div class="card" style="margin-bottom: 12px; padding: 14px 16px;">
            <div class="card-label label-code"><span>RECORDING & SOLVING</span></div>
            <div style="display: flex; flex-direction: column; gap: 6px; font-size: 12px;">
                <div style="display: flex; align-items: baseline; gap: 8px;">
                    <span class="hk" style="min-width: 90px; text-align: center;">Opt + S</span>
                    <div><strong>Start Session Recording:</strong> Listens to interviewer voice + caches screen</div>
                </div>
                <div style="display: flex; align-items: baseline; gap: 8px;">
                    <span class="hk" style="min-width: 90px; text-align: center;">Opt + Return</span>
                    <div><strong>Stop & Solve:</strong> Parallel Whisper + Vision + Gemini REST streams answer</div>
                </div>
            </div>
        </div>

        <div class="card" style="padding: 14px 16px;">
            <div class="card-label label-complexity"><span>HUD SHORTCUTS & NAVIGATION</span></div>
            <div style="display: grid; grid-template-columns: 1fr 1fr; gap: 8px 14px; font-size: 11.5px; color: var(--text);">
                <div><span class="hk">Opt + -</span> / <span class="hk">=</span> : Opacity (20%-100%)</div>
                <div><span class="hk">Opt + [</span> / <span class="hk">]</span> : Scale (0.90x / 1.10x)</div>
                <div><span class="hk">Opt + &darr;</span> / <span class="hk">&uarr;</span> : Scroll Down / Up</div>
                <div><span class="hk">Opt + &larr;</span> / <span class="hk">&rarr;</span> : Nudge Left / Right</div>
                <div><span class="hk">Opt + 5</span> / <span class="hk">6</span> : Snap Left / Right Edge</div>
                <div><span class="hk">Opt + 7</span> / <span class="hk">8</span> : Snap Top-Left / Top-Right</div>
                <div><span class="hk">Opt + Z</span> : Stealth Toggle</div>
                <div><span class="hk">Opt + R</span> : Reset Session Buffer</div>
                <div><span class="hk">Opt + O</span> : Clean Quit App</div>
                <div><span class="hk">Mouse Drag</span> : Drag header to move</div>
            </div>
        </div>
        """
        renderHUD(
            badge: currentMode.tag,
            pillHtml: "<div class=\"pill pill-ready\">● READY</div>",
            body: body,
            footerLeft: "SpatialHUD Compositor (sharingType: none)",
            footerRight: "<span class=\"hk\">Opt + 1..4</span> Modes • <span class=\"hk\">Opt + S</span> Record • <span class=\"hk\">Opt + O</span> Quit"
        )
    }

    func renderRecordingHUD() {
        let body = """
        <div class="card" style="padding: 24px 16px; border-color: var(--rose-border); background: var(--rose-bg);">
            <div style="display: flex; align-items: center; gap: 12px; margin-bottom: 12px;">
                <span style="font-size: 24px;">🎙️</span>
                <div>
                    <div style="font-size: 14px; font-weight: 700; color: var(--text);">Listening to Interviewer Question...</div>
                    <div style="font-size: 11.5px; color: var(--text-muted);">Accumulating audio samples and caching screen context</div>
                </div>
            </div>
            <div style="font-size: 11.5px; color: var(--text); background: var(--card); border: 1px solid var(--border); padding: 8px 12px; border-radius: 6px;">
                Press <span class="hk">Opt + Return</span> when the interviewer finishes speaking to solve.
            </div>
        </div>
        """
        renderHUD(
            badge: currentMode.tag,
            pillHtml: "<div class=\"pill pill-rec\">🎙️ RECORDING...</div>",
            body: body,
            footerLeft: "5s pre-roll circular buffer engaged",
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

        let card2Header = isCodeMode ? """
        <div class="card-label label-code">
            <div style="display: flex; align-items: center; gap: 8px;">
                <span>\(meta.card2)</span>
                <span style="font-size: 9.5px; opacity: 0.65; font-weight: 500; font-family: 'SF Mono', monospace;">\(meta.codeSubBadge)</span>
            </div>
            <button class="copy-btn" onclick="copyCode()">\(meta.copyLabel)</button>
        </div>
        """ : "<div class=\"card-label label-code\"><span>\(meta.card2)</span></div>"

        let card3Padding = (mode == .coding) ? "10px 14px" : "12px 14px"

        let body = """
        <div class="speech-card" id="card-1">
            <div class="card-label label-speech"><span>\(meta.card1)</span></div>
            <div class="speech-text" id="card-1-body" style="color: var(--text-muted);">Streaming response...</div>
        </div>
        <div class="card" id="card-2" style="display: none;">
            \(card2Header)
            <div id="card-2-slot"></div>
        </div>
        <div class="card" id="card-3" style="display: none; padding: \(card3Padding); background: var(--green-bg); border-color: var(--green-border);">
            <div class="card-label label-complexity" style="margin-bottom: 4px;"><span>\(meta.card3)</span></div>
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

            function renderInlineJS(s) {
                let esc = escapeHtmlJS(s);
                esc = esc.replace(/\\*\\*([^*]+)\\*\\*/g, '<strong style="color: var(--accent); font-weight: 700;">$1</strong>');
                return esc.replace(/\\n/g, "<br>");
            }

            function formatSpeechJS(raw) {
                let text = raw.trim();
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

            function renderStreamProgress(raw) {
                const nearBottom = (document.body.scrollHeight - window.scrollY - window.innerHeight) < 180;
                const { speech, code, complexity } = parseSectionsJS(raw);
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
                        c2Slot.innerHTML = '<pre><code id="code-snippet">' + escapeHtmlJS(code) + "</code></pre>";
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
                const badge = document.getElementById("mode-badge");
                if (badge && payload.badge) badge.textContent = payload.badge;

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
            scripts: scripts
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

    func buildCardSlots(mode: Mode, rawText: String) -> (speechHtml: String, codeSlotHtml: String, complexitySlotHtml: String, rawCode: String) {
        let (speech, code, complexity) = parseSections(raw: rawText)
        let speechHtml = speech.isEmpty ? "" : formatSpeechParagraphHTML(speech)

        let codeSlotHtml: String
        if code.isEmpty {
            codeSlotHtml = ""
        } else if mode == .coding {
            let highlighted = PythonSyntaxHighlighter.highlight(code: code)
            codeSlotHtml = "<div class=\"code-container\" id=\"code-snippet\">\(highlighted)</div>"
        } else if mode == .systemDesign || code.contains("```") {
            codeSlotHtml = "<pre><code id=\"code-snippet\">\(escapeHtml(code))</code></pre>"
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

        return (speechHtml, codeSlotHtml, complexitySlotHtml, code)
    }

    func finishStreamingCards(mode: Mode, rawText: String, modelName: String, roundLabel: String) {
        let slots = buildCardSlots(mode: mode, rawText: rawText)
        let payload: [String: String] = [
            "badge": "\(mode.tag) • \(roundLabel)",
            "speechHtml": slots.speechHtml,
            "codeSlotHtml": slots.codeSlotHtml,
            "complexitySlotHtml": slots.complexitySlotHtml,
            "rawCode": slots.rawCode,
            "footerLeft": modelName,
            "footerRight": "<span class=\"hk\">Opt+Down/Up</span> Scroll • <span class=\"hk\">Opt+Left/Right</span> Move • <span class=\"hk\">Opt+[/]</span> Resize"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            renderFinalCards(mode: mode, rawText: rawText, modelName: modelName, roundLabel: roundLabel)
            return
        }
        webView.evaluateJavaScript("if (window.applyFinalCards) { window.applyFinalCards(\(jsonStr)); } else { 'MISSING'; }") { [weak self] res, err in
            guard let self = self else { return }
            if err != nil || (res as? String) == "MISSING" {
                self.renderFinalCards(mode: mode, rawText: rawText, modelName: modelName, roundLabel: roundLabel)
            } else {
                self.scheduleSnapshot(delay: 0.02)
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

        renderHUD(
            badge: "\(mode.tag) • \(roundLabel)",
            body: "\(speechHtml)\n\(codeHtml)\n\(complexityHtml)",
            footerLeft: modelName,
            footerRight: "<span class=\"hk\">Opt+Down/Up</span> Scroll • <span class=\"hk\">Opt+Left/Right</span> Move • <span class=\"hk\">Opt+[/]</span> Resize",
            scripts: scripts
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
        var text = rawSpeech.trimmingCharacters(in: .whitespacesAndNewlines)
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

        // Core Hotkeys (Strictly Single Option Chords - No Ctrl required):
        // Option + S           : Start Session Recording
        // Option + Return      : Stop Session & Solve
        // Option + 1           : Switch to Coding / DSA [DEFAULT]
        // Option + 2           : Switch to System Design
        // Option + 3           : Switch to Leadership & Behavioral
        // Option + 4           : Switch to Past Project Retrospective
        // Option + O           : Clean Quit Application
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
        // Option + 7           : Snap Top-Left Corner
        // Option + 8           : Snap Top-Right Corner
        let binds: [(UInt32, Int)] = [
            (1, kVK_ANSI_S), (2, kVK_Return), (3, kVK_ANSI_1), (4, kVK_ANSI_2), (5, kVK_ANSI_3), (6, kVK_ANSI_4),
            (7, kVK_ANSI_O), (8, kVK_ANSI_Z), (9, kVK_ANSI_I), (10, kVK_ANSI_R), (11, kVK_DownArrow), (12, kVK_UpArrow),
            (13, kVK_ANSI_LeftBracket), (14, kVK_ANSI_RightBracket), (15, kVK_ANSI_Minus), (16, kVK_ANSI_Equal),
            (17, kVK_LeftArrow), (18, kVK_RightArrow), (19, kVK_ANSI_H), (20, kVK_ANSI_L), (21, kVK_ANSI_K), (22, kVK_ANSI_J),
            (23, kVK_ANSI_U), (24, kVK_ANSI_D), (25, kVK_ANSI_5), (26, kVK_ANSI_6), (27, kVK_ANSI_7), (28, kVK_ANSI_8)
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
        case 3: switchMode(.coding)
        case 4: switchMode(.systemDesign)
        case 5: switchMode(.behavioral)
        case 6: switchMode(.projectDeepDive)
        case 7: cleanQuit()
        case 8: panel.alphaValue = panel.alphaValue > 0 ? 0 : opacity
        case 9: toggleInteractive()
        case 10: resetRound()
        case 11: forwardScroll(dx: 0, dy: 320)
        case 12: forwardScroll(dx: 0, dy: -320)
        case 13: scaleWindow(0.90) // Opt + [
        case 14: scaleWindow(1.10) // Opt + ]
        case 15: adjustOpacity(-0.10) // Opt + - : Decrease Opacity (more transparent / see-through)
        case 16: adjustOpacity(+0.10) // Opt + = : Increase Opacity (more solid / opaque)
        case 17, 19: moveWindow(dx: -60, dy: 0) // Opt + Left Arrow or Opt + H
        case 18, 20: moveWindow(dx: 60, dy: 0)  // Opt + Right Arrow or Opt + L
        case 21, 23: moveWindow(dx: 0, dy: 60)  // Opt + K or Opt + U (Up)
        case 22, 24: moveWindow(dx: 0, dy: -60) // Opt + J or Opt + D (Down)
        case 25: snapToEdge(.left)              // Opt + 5
        case 26: snapToEdge(.right)             // Opt + 6
        case 27: snapToCorner(.topLeft)         // Opt + 7
        case 28: snapToCorner(.topRight)        // Opt + 8
        default: break
        }
    }

    // Zero-Focus Opacity & Transparency Control (Read behind HUD)
    func adjustOpacity(_ delta: CGFloat) {
        opacity = min(1.0, max(0.20, opacity + delta))
        panel.alphaValue = opacity
        let pct = Int(opacity * 100)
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
        webView.evaluateJavaScript(js) { [weak self] _, _ in
            self?.scheduleSnapshot(delay: 0.02)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.55) { [weak self] in
                self?.scheduleSnapshot(delay: 0)
            }
        }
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

    enum ScreenCorner { case topLeft, topRight, bottomLeft, bottomRight }
    func snapToCorner(_ corner: ScreenCorner) {
        guard let s = NSScreen.main?.visibleFrame else { return }
        var f = panel.frame; let m: CGFloat = 20
        switch corner {
        case .topLeft:     f.origin = CGPoint(x: s.minX + m, y: s.maxY - f.height - m)
        case .topRight:    f.origin = CGPoint(x: s.maxX - f.width - m, y: s.maxY - f.height - m)
        case .bottomLeft:  f.origin = CGPoint(x: s.minX + m, y: s.minY + m)
        case .bottomRight: f.origin = CGPoint(x: s.maxX - f.width - m, y: s.minY + m)
        }
        panel.setFrame(f, display: true, animate: false)
    }

    func scaleWindow(_ d: CGFloat) {
        guard let s = NSScreen.main?.visibleFrame else { return }
        var f = panel.frame
        let nw = max(340, min(s.width * 0.80, f.width * d))
        let nh = max(380, min(s.height * 0.95, f.height * d))
        let newX = max(s.minX, min(s.maxX - nw, f.origin.x))
        let newY = max(s.minY, min(s.maxY - nh, f.maxY - nh))
        f.origin = CGPoint(x: newX, y: newY)
        f.size = CGSize(width: nw, height: nh)
        panel.setFrame(f, display: true, animate: false)
        if let bounds = panel.contentView?.bounds {
            renderPanel.setContentSize(bounds.size)
            webView.frame = NSRect(origin: .zero, size: bounds.size)
        }
        scheduleSnapshot(delay: 0.02)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
