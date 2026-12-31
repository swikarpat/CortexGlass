import Cocoa
import WebKit
import Carbon
import Vision
import ScreenCaptureKit
import CoreMedia
import CoreGraphics

// ============================================================================
// 1. Process Guard & Single-Instance Lock
// ============================================================================
let lock = open("/tmp/com.swikar.spatialvision.lock", O_CREAT | O_WRONLY, 0o600)
if lock == -1 || flock(lock, LOCK_EX | LOCK_NB) != 0 { exit(0) }

// ============================================================================
// 2. State Machine Definition
// ============================================================================
enum PillState {
    case idle
    case captured(Int)
    case analyzing(Int)
    case solutionReady
    case evaluating
    case diagnosticReady
    case error(String)

    var meta: (badge: String, sub: String, icon: String, color: NSColor) {
        let amber = NSColor(red: 0.98, green: 0.65, blue: 0.12, alpha: 0.95)
        let cyan = NSColor(red: 0.15, green: 0.85, blue: 0.95, alpha: 1.0)
        let green = NSColor(red: 0.10, green: 0.88, blue: 0.52, alpha: 1.0)
        switch self {
        case .idle:
            return ("READY", "[Opt+C Capture | Opt+S Solve]", "●", NSColor(white: 0.55, alpha: 0.90))
        case .captured(let n):
            let s = n == 1 ? "1 PAGE" : "\(n) PAGES"
            return ("CAPTURED \(s)", "[Scroll+Opt+C | Opt+S Solve]", "📸", cyan)
        case .analyzing(let n):
            let s = n == 1 ? "1 page" : "\(n) pages"
            return ("SOLVING...", "[OCR + \(s) -> Gemini]", "⚡", amber)
        case .solutionReady:
            return ("SOLUTION READY", "[Opt+T Fix | Opt+Z Hide]", "✅", green)
        case .evaluating:
            return ("DIAGNOSING...", "[Reading Console & Code]", "⚠️", amber)
        case .diagnosticReady:
            return ("FIX READY", "[Opt+Z Hide | Opt+R Reset]", "🛠️", cyan)
        case .error(let msg):
            return (msg.isEmpty ? "ERROR" : msg, "[Opt+R to Reset]", "❌", NSColor(red: 0.95, green: 0.20, blue: 0.20, alpha: 1.0))
        }
    }
}

// ============================================================================
// 3. Stealth Micro-HUD Status Pill (Top-Center)
// ============================================================================
class PillContentView: NSView {
    private let iconLabel = NSTextField(labelWithString: "●")
    private let titleLabel = NSTextField(labelWithString: "READY")
    private let hintLabel = NSTextField(labelWithString: "[Opt+C Capture | Opt+S Solve]")
    var currentState: PillState = .idle

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.masksToBounds = true
        layer?.borderWidth = 1.8
        layer?.backgroundColor = NSColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 0.92).cgColor
        for (lbl, f, r) in [
            (iconLabel, NSFont.systemFont(ofSize: 13, weight: .bold), NSRect(x: 10, y: 11, width: 24, height: 20)),
            (titleLabel, NSFont.monospacedSystemFont(ofSize: 11, weight: .heavy), NSRect(x: 36, y: 20, width: 230, height: 16)),
            (hintLabel, NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium), NSRect(x: 36, y: 6, width: 230, height: 14))
        ] {
            lbl.font = f
            lbl.frame = r
            addSubview(lbl)
        }
        iconLabel.alignment = .center
        titleLabel.textColor = .white
        hintLabel.textColor = NSColor(white: 0.72, alpha: 0.9)
        applyState(.idle)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyState(_ state: PillState) {
        currentState = state
        let m = state.meta
        iconLabel.stringValue = m.icon
        titleLabel.stringValue = m.badge
        titleLabel.textColor = (m.badge == "READY") ? NSColor(white: 0.90, alpha: 1) : m.color
        hintLabel.stringValue = m.sub
        layer?.borderColor = m.color.cgColor
    }
}

class PillPanel: NSPanel {
    init(rect: NSRect) {
        super.init(contentRect: rect, styleMask: [.nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        sharingType = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hasShadow = false
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// ============================================================================
// 4. Stealth Right-Half Spatial Panel (Zero Focus Theft)
// ============================================================================
class SpatialPanel: NSPanel {
    var isInteractive = false

    init(rect: NSRect) {
        super.init(contentRect: rect, styleMask: [.nonactivatingPanel, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        sharingType = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        isMovableByWindowBackground = true
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 14
        contentView?.layer?.masksToBounds = true
        contentView?.layer?.borderWidth = 2.0
        contentView?.layer?.borderColor = NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
        contentView?.layer?.backgroundColor = NSColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 0.95).cgColor
    }

    // Never become Key/Main window so assessment browser tabs never trigger blur events.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// ============================================================================
// 5. Multi-Page Screen Capture (Stitched Vision OCR + Resized JPEGs)
// ============================================================================
struct CaptureBundle {
    let ocrText: String
    let jpegPages: [Data]
    let pageCount: Int
}

class SpatialOCRManager {
    static let shared = SpatialOCRManager()
    private let maxImages = 4
    private var accumulatedScreenLines: [String] = []
    private var capturedImages: [Data] = []
    private var lastImageHash: Int?

    var pageCount: Int { capturedImages.count }
    var ocrCharCount: Int { accumulatedScreenLines.reduce(0) { $0 + $1.count + 1 } }

    func reset() {
        accumulatedScreenLines.removeAll()
        capturedImages.removeAll()
        lastImageHash = nil
    }

    func currentBundle() -> CaptureBundle {
        CaptureBundle(
            ocrText: accumulatedScreenLines.joined(separator: "\n"),
            jpegPages: capturedImages,
            pageCount: max(1, capturedImages.count)
        )
    }

    private static func encodeResizedJPEG(from cgImage: CGImage, maxLongEdge: CGFloat = 1440, quality: CGFloat = 0.72) -> Data? {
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

    /// Captures the full desktop (excluding SpatialVision's own windows).
    /// When `preserveBuffer` is true (used by Opt+C and follow-up Opt+S/Opt+T),
    /// existing pages are NEVER auto-flushed even if scrolled past overlapping text.
    func captureAndStitch(preserveBuffer: Bool) async -> CaptureBundle? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { return nil }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let excluded = content.windows.filter { $0.owningApplication?.processID == myPID }

            let config = SCStreamConfiguration()
            config.width = Int(display.width)
            config.height = Int(display.height)
            config.showsCursor = false
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let jpegData = Self.encodeResizedJPEG(from: image)

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

            let sortedLines: [String] = (request.results ?? []).compactMap { obs -> (text: String, box: CGRect)? in
                guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { return nil }
                return (text, obs.boundingBox)
            }
            .sorted { $0.box.midY > $1.box.midY }
            .map { $0.text }

            let stitched = stitchScrollBuffer(incomingLines: sortedLines, preserveBuffer: preserveBuffer)

            if let jpeg = jpegData {
                let h = jpeg.hashValue
                if !preserveBuffer {
                    if capturedImages.isEmpty {
                        capturedImages = [jpeg]
                        lastImageHash = h
                    }
                } else if lastImageHash != h {
                    if capturedImages.count >= maxImages {
                        // Keep page 1 (title/problem statement) + latest (maxImages - 1) pages.
                        capturedImages.remove(at: 1)
                    }
                    capturedImages.append(jpeg)
                    lastImageHash = h
                }
            }

            if stitched.isEmpty && capturedImages.isEmpty { return nil }
            return CaptureBundle(
                ocrText: stitched,
                jpegPages: capturedImages,
                pageCount: max(1, capturedImages.count)
            )
        } catch {
            print("❌ Capture/OCR Error: \(error.localizedDescription)")
            return nil
        }
    }

    private func stitchScrollBuffer(incomingLines: [String], preserveBuffer: Bool) -> String {
        guard !incomingLines.isEmpty else { return accumulatedScreenLines.joined(separator: "\n") }
        if accumulatedScreenLines.isEmpty {
            accumulatedScreenLines = incomingLines
            return incomingLines.joined(separator: "\n")
        }

        if !preserveBuffer {
            let existing = Set(accumulatedScreenLines.joined(separator: " ").lowercased().components(separatedBy: .whitespacesAndNewlines))
            let incoming = Set(incomingLines.joined(separator: " ").lowercased().components(separatedBy: .whitespacesAndNewlines))
            let ratio = Double(existing.intersection(incoming).count) / Double(max(1, incoming.count))
            if ratio < 0.12 && incomingLines.count > 6 {
                print("🔄 Divergence detected: fresh context loaded. Flushing buffer.")
                accumulatedScreenLines = incomingLines
                capturedImages.removeAll()
                lastImageHash = nil
                return incomingLines.joined(separator: "\n")
            }
        }

        let maxMatch = min(accumulatedScreenLines.count, incomingLines.count, 12)
        var matchCount = 0
        for count in stride(from: maxMatch, through: 2, by: -1) {
            let buf = accumulatedScreenLines.suffix(count).map { $0.trimmingCharacters(in: .whitespaces) }
            let inc = incomingLines.prefix(count).map { $0.trimmingCharacters(in: .whitespaces) }
            if Array(buf) == Array(inc) {
                matchCount = count
                break
            }
        }

        let newLines = Array(incomingLines.dropFirst(matchCount))
        if newLines.isEmpty {
            return accumulatedScreenLines.joined(separator: "\n")
        }
        // Skip appending duplicate page if almost every incoming line already exists verbatim.
        let existingSet = Set(accumulatedScreenLines)
        let uniqueIncoming = newLines.filter { !existingSet.contains($0) }
        if !uniqueIncoming.isEmpty {
            if matchCount == 0 && preserveBuffer {
                accumulatedScreenLines.append("--- NEXT CAPTURED VIEW ---")
            }
            accumulatedScreenLines.append(contentsOf: newLines)
        }
        return accumulatedScreenLines.joined(separator: "\n")
    }
}

// ============================================================================
// 6. Direct Gemini REST Engine (7-Model Free-Tier Cascade + Thought Filtering)
// ============================================================================
struct GeminiAnswer {
    let text: String
    let model: String
    let elapsedSec: Double
}

class GeminiRESTClient {
    static let shared = GeminiRESTClient()

    private func resolveAPIKey() -> String? {
        if let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !envKey.isEmpty { return envKey }
        for p in ["~/.config/overlay/gemini_api_key.txt", "~/.config/overlay/api_key.txt"] {
            if let k = try? String(contentsOfFile: NSString(string: p).expandingTildeInPath, encoding: .utf8) {
                let cleaned = k.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    func requestSolution(bundle: CaptureBundle) async throws -> GeminiAnswer {
        let imgNote = bundle.jpegPages.isEmpty ? "" : "\nNOTE: \(bundle.jpegPages.count) live screenshot(s) are attached in scroll order (page 1 first). Inspect them directly for full problem text, superscripts (e.g. 10^5), diagrams, tree/graph edges, tables, sample cases, and exact starter function signatures."
        let prompt = """
        You are an expert software engineer helping me solve a coding assessment problem. I will read your answer and type it manually.

        STITCHED SCREEN / OCR CONTEXT (\(bundle.pageCount) page(s)):
        \(bundle.ocrText)\(imgNote)

        RULES:
        - Detect the exact programming language and starter signature from the screen (default to Python 3 if ambiguous).
        - Write straightforward, human-writable code — clear variable names, simple `for`/`if`/`else` steps, standard library tools (`dict`, `set`, `list`, `deque`, `heapq`, `Counter`), brief `#` (or `//`) comments on key steps. AVOID clever one-liners, nested comprehensions, walrus operators (`:=`), or unnecessary classes.
        - Keep optimal (or clean practical) time and space complexity matching the constraints.
        - Output the COMPLETE runnable function matching the starter signature (NO `if __name__ == '__main__':` boilerplate unless the screen has no starter function).

        OUTPUT EXACTLY THESE 3 SECTIONS:
        ### 1. APPROACH & EDGE CASES
        - **Approach:** 1 crisp sentence naming the algorithm / data structure and why it fits constraints.
        - **Key Steps:** 1-2 short lines summarizing the exact logic.
        - **Edge Cases:** Empty/small input, duplicates, negative/zero values, or integer bounds.

        ### 2. SOLUTION
        ```python
        # Complete, properly indented code matching the starter signature (change fence tag if another language).
        ```

        ### 3. COMPLEXITY
        Time: O(...) | Space: O(...) — 1 short phrase confirming it clears the problem constraints.
        """
        return try await executeGeminiRequest(prompt: prompt, images: bundle.jpegPages)
    }

    func requestDiagnosticAssistance(bundle: CaptureBundle, previousSolution: String) async throws -> GeminiAnswer {
        let imgNote = bundle.jpegPages.isEmpty ? "" : "\nNOTE: \(bundle.jpegPages.count) live screenshot(s) are attached. Inspect the latest screenshot directly for red error underlines, failing test output, expected vs actual diffs, tables, and indentation."
        let prevBlock = previousSolution.isEmpty ? "" : "\nPREVIOUSLY SHOWN SOLUTION:\n\(previousSolution)\n"
        let prompt = """
        You are an expert debugging partner for a live coding assessment. I will read your fix and edit my code manually.

        STITCHED SCREEN / ERROR CONTEXT (\(bundle.pageCount) page(s)):
        \(bundle.ocrText)\(imgNote)
        \(prevBlock)

        RULES:
        - Pinpoint the exact root cause (off-by-one, wrong return type/case, indentation, edge case, timeout, or constraint overflow).
        - Output the COMPLETE corrected function in the exact same language as the screen, clean and human-writable with brief comments.

        OUTPUT EXACTLY THESE 3 SECTIONS:
        ### 1. BUG DIAGNOSIS
        - **Root Cause:** 1-2 plain sentences naming the exact bug and failing test case.
        - **Why This Fixes It:** 1 short sentence explaining the fix.

        ### 2. CORRECTED CODE
        ```python
        # Complete corrected function matching the starter signature (change fence tag if another language).
        ```

        ### 3. EDGE CASES & COMPLEXITY
        Time: O(...) | Space: O(...) — plus 1-2 quick edge cases to double-check before clicking Run.
        """
        return try await executeGeminiRequest(prompt: prompt, images: bundle.jpegPages)
    }

    private func executeGeminiRequest(prompt: String, images: [Data]) async throws -> GeminiAnswer {
        guard let apiKey = resolveAPIKey() else {
            throw NSError(domain: "SpatialVision", code: 401, userInfo: [NSLocalizedDescriptionKey: "GEMINI_API_KEY missing"])
        }

        let defaultModels = [
            "gemini-3-flash-preview",
            "gemini-3.1-flash-lite",
            "gemini-3.5-flash-lite",
            "gemini-4-hydrogen",
            "gemini-helium",
            "gemini-3.6-flash",
            "gemini-3.8-flash"
        ]
        var models = defaultModels
        if let envModel = ProcessInfo.processInfo.environment["GEMINI_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envModel.isEmpty {
            models = [envModel] + defaultModels.filter { $0 != envModel }
        }

        var parts: [[String: Any]] = [["text": prompt]]
        for imgData in images where !imgData.isEmpty {
            parts.append([
                "inlineData": [
                    "mimeType": "image/jpeg",
                    "data": imgData.base64EncodedString()
                ]
            ])
        }

        let startTime = Date()
        var lastError: Error?

        for model in models {
            if Task.isCancelled { throw CancellationError() }
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 10.0

            var genConfig: [String: Any] = ["maxOutputTokens": 4096]
            if model.hasPrefix("gemini-2.5") {
                genConfig["temperature"] = 0.1
                genConfig["thinkingConfig"] = ["thinkingBudget": 0]
            } else {
                // Omit temperature on Gemini 3+/4; LOW thinking keeps latency low and avoids hangs.
                genConfig["thinkingConfig"] = ["thinkingLevel": "LOW"]
            }

            let body: [String: Any] = [
                "contents": [["parts": parts]],
                "generationConfig": genConfig
            ]

            do {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                let (data, response) = try await URLSession.shared.data(for: request)
                if Task.isCancelled { throw CancellationError() }
                guard let httpResp = response as? HTTPURLResponse else { continue }

                if httpResp.statusCode == 200 {
                    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let candidates = json["candidates"] as? [[String: Any]],
                          let content = candidates.first?["content"] as? [String: Any],
                          let respParts = content["parts"] as? [[String: Any]] else {
                        print("⚠️ Parse failure on '\(model)'. Failing over...")
                        lastError = NSError(domain: "SpatialVision", code: 502, userInfo: [NSLocalizedDescriptionKey: "Parse failure on \(model)"])
                        continue
                    }
                    // Strip thought parts so reasoning never pollutes the solution card.
                    let answerParts = respParts.filter { ($0["thought"] as? Bool) != true }
                    let text = answerParts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else {
                        print("⚠️ Empty non-thought response on '\(model)'. Failing over...")
                        lastError = NSError(domain: "SpatialVision", code: 502, userInfo: [NSLocalizedDescriptionKey: "Empty response on \(model)"])
                        continue
                    }
                    let elapsed = Date().timeIntervalSince(startTime)
                    print(String(format: "✅ Gemini responded via %@ in %.2fs (%d page image(s))", model, elapsed, images.count))
                    return GeminiAnswer(text: text, model: model, elapsedSec: elapsed)
                }

                let errBody = String((String(data: data, encoding: .utf8) ?? "HTTP \(httpResp.statusCode)").prefix(200))
                let err = NSError(domain: "SpatialVision", code: httpResp.statusCode, userInfo: [NSLocalizedDescriptionKey: "Gemini HTTP error (\(model)): \(errBody)"])
                if httpResp.statusCode == 429 || httpResp.statusCode == 404 || httpResp.statusCode == 503 || httpResp.statusCode == 400 {
                    print("⚠️ Gemini model '\(model)' returned HTTP \(httpResp.statusCode). Failing over...")
                    lastError = err
                    continue
                }
                throw err
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                print("⚠️ Gemini request failed on '\(model)': \(error.localizedDescription). Failing over...")
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "SpatialVision", code: 500, userInfo: [NSLocalizedDescriptionKey: "All Gemini models exhausted."])
    }
}

// ============================================================================
// 7. Native HTML Renderer (SpatialHUD-Style Cards + Syntax Highlighting)
// ============================================================================
struct ParsedAnswer {
    let sec1: String
    let codeLang: String
    let code: String
    let sec3: String
}

enum HUDRenderer {
    static func escapeHtml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func parseThreeSections(_ raw: String) -> ParsedAnswer {
        var sec1 = "", sec2 = "", sec3 = ""
        if let r1 = raw.range(of: "### 1."), let r2 = raw.range(of: "### 2.") {
            let s1Body = raw[r1.upperBound..<r2.lowerBound]
            if let nl = s1Body.firstIndex(of: "\n") { sec1 = String(s1Body[s1Body.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines) }
            if let r3 = raw.range(of: "### 3.") {
                let s2Body = raw[r2.upperBound..<r3.lowerBound]
                if let nl = s2Body.firstIndex(of: "\n") { sec2 = String(s2Body[s2Body.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines) }
                let s3Body = raw[r3.upperBound...]
                if let nl = s3Body.firstIndex(of: "\n") { sec3 = String(s3Body[s3Body.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines) }
            } else {
                let s2Body = raw[r2.upperBound...]
                if let nl = s2Body.firstIndex(of: "\n") { sec2 = String(s2Body[s2Body.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        } else {
            sec2 = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Extract fenced code block language + code body
        var lang = "python"
        var code = sec2
        if let openRange = sec2.range(of: "```") {
            let afterOpen = sec2[openRange.upperBound...]
            if let nl = afterOpen.firstIndex(of: "\n") {
                let tag = String(afterOpen[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !tag.isEmpty { lang = tag }
                let body = afterOpen[afterOpen.index(after: nl)...]
                if let closeRange = body.range(of: "```") {
                    code = String(body[..<closeRange.lowerBound]).trimmingCharacters(in: .newlines)
                } else {
                    code = String(body).trimmingCharacters(in: .newlines)
                }
            }
        }
        return ParsedAnswer(sec1: sec1, codeLang: lang, code: code, sec3: sec3)
    }

    private static func formatInlineMarkdown(_ raw: String) -> String {
        var s = escapeHtml(raw)
        // Inline code: `...`
        if let re = try? NSRegularExpression(pattern: "`([^`]+)`") {
            let ns = s as NSString
            let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let inner = ns.substring(with: m.range(at: 1))
                s = (s as NSString).replacingCharacters(in: m.range, with: "<code class=\"ic\">\(inner)</code>")
            }
        }
        // Bold: **...**
        if let re = try? NSRegularExpression(pattern: "\\*\\*([^*]+)\\*\\*") {
            let ns = s as NSString
            let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let inner = ns.substring(with: m.range(at: 1))
                s = (s as NSString).replacingCharacters(in: m.range, with: "<strong>\(inner)</strong>")
            }
        }
        return s
    }

    private static func formatBulletText(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var html = ""
        var inList = false
        for line in lines {
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                if !inList { html += "<ul>"; inList = true }
                html += "<li>\(formatInlineMarkdown(String(line.dropFirst(2))))</li>"
            } else {
                if inList { html += "</ul>"; inList = false }
                html += "<p>\(formatInlineMarkdown(line))</p>"
            }
        }
        if inList { html += "</ul>" }
        return html
    }

    private static let pyKeywords: Set<String> = [
        "def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or",
        "is", "None", "True", "False", "import", "from", "as", "try", "except", "finally", "with",
        "break", "continue", "pass", "lambda", "yield", "raise", "global", "nonlocal", "assert"
    ]
    private static let pyBuiltins: Set<String> = [
        "len", "range", "enumerate", "zip", "min", "max", "sum", "abs", "sorted", "reversed",
        "set", "dict", "list", "tuple", "str", "int", "float", "bool", "any", "all", "map",
        "filter", "append", "pop", "get", "items", "keys", "values", "deque", "Counter", "heapq"
    ]

    private static func highlightPythonLine(_ line: String) -> String {
        let chars = Array(line)
        var out = ""
        var i = 0
        while i < chars.count {
            let c = chars[i]
            // Comment to end of line
            if c == "#" {
                out += "<span class=\"c-cm\">\(escapeHtml(String(chars[i...])))</span>"
                break
            }
            // String literal
            if c == "\"" || c == "'" {
                let quote = c
                var j = i + 1
                while j < chars.count {
                    if chars[j] == "\\" && j + 1 < chars.count { j += 2; continue }
                    if chars[j] == quote { j += 1; break }
                    j += 1
                }
                out += "<span class=\"c-str\">\(escapeHtml(String(chars[i..<j])))</span>"
                i = j
                continue
            }
            // Number
            if c.isNumber {
                var j = i + 1
                while j < chars.count && (chars[j].isNumber || chars[j] == ".") { j += 1 }
                out += "<span class=\"c-num\">\(escapeHtml(String(chars[i..<j])))</span>"
                i = j
                continue
            }
            // Identifier / keyword / builtin
            if c.isLetter || c == "_" {
                var j = i + 1
                while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                let word = String(chars[i..<j])
                if pyKeywords.contains(word) {
                    out += "<span class=\"c-kw\">\(word)</span>"
                } else if pyBuiltins.contains(word) {
                    out += "<span class=\"c-bi\">\(word)</span>"
                } else {
                    out += word
                }
                i = j
                continue
            }
            out += escapeHtml(String(c))
            i += 1
        }
        return out
    }

    private static func renderCodeBlock(code: String, lang: String) -> String {
        let isPy = lang.contains("py")
        let lines = code.components(separatedBy: "\n")
        var rows = ""
        for (idx, line) in lines.enumerated() {
            let content = isPy ? highlightPythonLine(line) : escapeHtml(line)
            rows += "<div class=\"ln\"><span class=\"lno\">\(idx + 1)</span><span class=\"ltxt\">\(content.isEmpty ? " " : content)</span></div>"
        }
        return rows
    }

    private static func baseCSS() -> String {
        return """
        :root {
            --bg: rgba(11, 17, 32, 0.96);
            --card: rgba(20, 29, 47, 0.92);
            --border: rgba(71, 85, 105, 0.45);
            --text: #e2e8f0;
            --muted: #94a3b8;
            --accent: #38bdf8;
            --green: #34d399;
            --amber: #fbbf24;
            --rose: #fb7185;
            --code-bg: #0d1424;
        }
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body {
            background: var(--bg); color: var(--text);
            font-family: -apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif;
            font-size: 13.5px; line-height: 1.55; padding: 14px 16px 24px;
            overflow-x: hidden; overflow-y: auto;
            user-select: text; -webkit-user-select: text;
        }
        ::-webkit-scrollbar { width: 6px; }
        ::-webkit-scrollbar-thumb { background: rgba(148,163,184,0.35); border-radius: 3px; }
        .hdr {
            display: flex; align-items: center; justify-content: space-between;
            padding-bottom: 10px; margin-bottom: 12px;
            border-bottom: 1px solid var(--border);
        }
        .brand { font-weight: 800; font-size: 11px; letter-spacing: 1.2px; color: var(--accent); text-transform: uppercase; }
        .badges { display: flex; align-items: center; gap: 6px; }
        .badge {
            font-size: 10px; font-weight: 700; padding: 2px 8px; border-radius: 6px;
            background: rgba(56,189,248,0.14); color: var(--accent);
            border: 1px solid rgba(56,189,248,0.35);
        }
        .badge-ok { background: rgba(52,211,153,0.14); color: var(--green); border-color: rgba(52,211,153,0.35); }
        .badge-warn { background: rgba(251,191,36,0.14); color: var(--amber); border-color: rgba(251,191,36,0.35); }
        .badge-err { background: rgba(251,113,133,0.14); color: var(--rose); border-color: rgba(251,113,133,0.35); }
        .card {
            background: var(--card); border: 1px solid var(--border);
            border-radius: 10px; padding: 12px 14px; margin-bottom: 12px;
        }
        .label {
            display: flex; align-items: center; justify-content: space-between;
            font-size: 10.5px; font-weight: 800; letter-spacing: 0.7px;
            text-transform: uppercase; margin-bottom: 8px; color: var(--accent);
        }
        .label-green { color: var(--green); }
        .label-amber { color: var(--amber); }
        .label-rose { color: var(--rose); }
        ul { padding-left: 18px; }
        li { margin-bottom: 5px; }
        p { margin-bottom: 6px; }
        strong { color: #f8fafc; }
        .ic {
            font-family: 'SF Mono', Menlo, monospace; font-size: 12px;
            background: rgba(56,189,248,0.12); color: #bae6fd;
            padding: 1px 5px; border-radius: 4px;
        }
        .code-box {
            background: var(--code-bg); border: 1px solid var(--border);
            border-radius: 8px; padding: 10px 0; overflow-x: auto;
            font-family: 'SF Mono', Menlo, Monaco, monospace; font-size: 12.5px; line-height: 1.55;
        }
        .ln { display: flex; padding: 0 12px; }
        .lno { min-width: 28px; text-align: right; padding-right: 12px; color: #475569; user-select: none; font-size: 11px; }
        .ltxt { white-space: pre; flex: 1; color: #e2e8f0; }
        .c-kw { color: #c084fc; font-weight: 600; }
        .c-bi { color: #38bdf8; }
        .c-str { color: #86efac; }
        .c-num { color: #fbbf24; }
        .c-cm { color: #64748b; font-style: italic; }
        .copy-btn {
            font-size: 10px; font-weight: 700; padding: 3px 9px; border-radius: 5px;
            border: 1px solid var(--border); background: rgba(30,41,59,0.9);
            color: var(--text); cursor: pointer;
        }
        .copy-btn:hover { border-color: var(--accent); color: var(--accent); }
        .hk-grid { display: grid; grid-template-columns: 1fr; gap: 6px; font-size: 12.5px; color: #cbd5e1; }
        .hk {
            display: inline-block; min-width: 82px; font-family: 'SF Mono', Menlo, monospace;
            font-size: 11px; font-weight: 700; padding: 2px 7px; margin-right: 8px;
            border-radius: 5px; background: rgba(56,189,248,0.12); color: #7dd3fc;
            border: 1px solid rgba(56,189,248,0.3); text-align: center;
        }
        .muted { color: var(--muted); font-size: 12px; }
        """
    }

    private static func wrapPage(headerBadges: String, body: String) -> String {
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>\(baseCSS())</style></head>
        <body>
        <div class="hdr">
            <div class="brand">SPATIALVISION · ASSESSMENT HUD</div>
            <div class="badges">\(headerBadges)</div>
        </div>
        \(body)
        <script>
        function copyCode() {
            var el = document.getElementById('raw-code');
            if (!el) return;
            navigator.clipboard.writeText(el.textContent).then(function() {
                var b = document.getElementById('copy-btn');
                if (b) { b.textContent = 'Copied!'; setTimeout(function(){ b.textContent = 'Copy'; }, 1200); }
            });
        }
        </script>
        </body></html>
        """
    }

    static func readyHTML(pages: Int, chars: Int) -> String {
        let statusBadge = pages == 0
            ? "<span class=\"badge badge-ok\">READY</span>"
            : "<span class=\"badge badge-warn\">\(pages) PAGE\(pages == 1 ? "" : "S") STITCHED (\(chars) chars)</span>"
        let tip = pages == 0
            ? "<p class=\"muted\">Scroll to the top of a long prompt and tap <strong>Opt + C</strong>, scroll down and tap <strong>Opt + C</strong> again, then press <strong>Opt + S</strong>. Short 1-screen prompts can go straight to <strong>Opt + S</strong>.</p>"
            : "<p>Captured <strong>\(pages) page\(pages == 1 ? "" : "s")</strong> (\(chars) OCR chars). Scroll down and press <strong>Opt + C</strong> to add another page, or press <strong>Opt + S</strong> to solve.</p>"
        let body = """
        <div class="card">
            <div class="label label-green">● Assessment Mode — Manual Typing</div>
            \(tip)
        </div>
        <div class="card">
            <div class="label">Hotkeys</div>
            <div class="hk-grid">
                <div><span class="hk">Opt + C</span>Capture &amp; stitch current view (up to 4 pages)</div>
                <div><span class="hk">Opt + S</span>Solve (uses stitched pages + current screen)</div>
                <div><span class="hk">Opt + T</span>Diagnose failing tests / console drawer</div>
                <div><span class="hk">Opt + R</span>Reset pages &amp; clear (between Q1 → Q2 → Q3)</div>
                <div><span class="hk">Opt + Z</span>Show / hide window</div>
                <div><span class="hk">Opt + - / =</span>Opacity in 20% steps (20%–100%)</div>
                <div><span class="hk">Opt + [ / ]</span>Scale window (0.90x / 1.10x)</div>
                <div><span class="hk">Opt + ↑ / ↓</span>Scroll answer without leaving browser</div>
                <div><span class="hk">Opt + I</span>Toggle mouse click / drag (keeps browser focused)</div>
                <div><span class="hk">Opt + X</span>Cancel active request &amp; hide</div>
                <div><span class="hk">Opt + Q</span>Quit SpatialVision</div>
            </div>
        </div>
        """
        return wrapPage(headerBadges: statusBadge, body: body)
    }

    static func loadingHTML(title: String, detail: String) -> String {
        let badges = "<span class=\"badge badge-warn\">\(escapeHtml(title))</span>"
        let body = """
        <div class="card">
            <div class="label label-amber">⚡ \(escapeHtml(title))</div>
            <p class="muted">\(escapeHtml(detail))</p>
        </div>
        """
        return wrapPage(headerBadges: badges, body: body)
    }

    static func errorHTML(title: String, message: String) -> String {
        let badges = "<span class=\"badge badge-err\">\(escapeHtml(title))</span>"
        let body = """
        <div class="card">
            <div class="label label-rose">❌ \(escapeHtml(title))</div>
            <p>\(escapeHtml(message))</p>
            <p class="muted" style="margin-top:8px;">Press <strong>Opt + R</strong> to reset, or retry with <strong>Opt + S</strong> / <strong>Opt + T</strong>.</p>
        </div>
        """
        return wrapPage(headerBadges: badges, body: body)
    }

    static func answerHTML(answer: GeminiAnswer, isDiagnostic: Bool, pageCount: Int) -> (html: String, extractedCode: String) {
        let parsed = parseThreeSections(answer.text)
        let sec1Title = isDiagnostic ? "🐛 Bug Diagnosis" : "🧠 Approach &amp; Edge Cases"
        let sec2Title = isDiagnostic ? "🛠️ Corrected Code" : "💻 Solution"
        let sec3Title = isDiagnostic ? "⏱️ Edge Cases &amp; Complexity" : "⏱️ Complexity"
        let badgeLabel = isDiagnostic ? "DIAGNOSTIC" : "SOLUTION"
        let badgeClass = isDiagnostic ? "badge" : "badge badge-ok"
        let timeStr = String(format: "%.1fs", answer.elapsedSec)
        let badges = """
        <span class="\(badgeClass)">\(badgeLabel)</span>
        <span class="badge">\(escapeHtml(answer.model)) · \(timeStr) · \(pageCount)p</span>
        """
        let sec1Html = parsed.sec1.isEmpty ? "" : """
        <div class="card">
            <div class="label">\(sec1Title)</div>
            \(formatBulletText(parsed.sec1))
        </div>
        """
        let sec2Html = parsed.code.isEmpty ? "" : """
        <div class="card">
            <div class="label label-green">
                <span>\(sec2Title) <span style="opacity:0.65;font-weight:500;">(\(escapeHtml(parsed.codeLang)))</span></span>
                <button class="copy-btn" id="copy-btn" onclick="copyCode()">Copy</button>
            </div>
            <div class="code-box">\(renderCodeBlock(code: parsed.code, lang: parsed.codeLang))</div>
            <pre id="raw-code" style="display:none;">\(escapeHtml(parsed.code))</pre>
        </div>
        """
        let sec3Html = parsed.sec3.isEmpty ? "" : """
        <div class="card">
            <div class="label label-amber">\(sec3Title)</div>
            \(formatBulletText(parsed.sec3))
        </div>
        """
        return (wrapPage(headerBadges: badges, body: sec1Html + sec2Html + sec3Html), parsed.code)
    }
}

// ============================================================================
// 8. Global Hotkeys & Application Controller
// ============================================================================
class AppDelegate: NSObject, NSApplicationDelegate {
    var pillPanel: PillPanel!
    var pillView: PillContentView!
    var hudPanel: SpatialPanel!
    var hudWebView: WKWebView!
    var currentOpacity: CGFloat = 1.0
    var lastGeneratedCode = ""
    var activeTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let s = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let pillW: CGFloat = 278, pillH: CGFloat = 40
        pillPanel = PillPanel(rect: NSRect(x: s.midX - (pillW / 2), y: s.maxY - pillH - 8, width: pillW, height: pillH))
        pillView = PillContentView(frame: NSRect(x: 0, y: 0, width: pillW, height: pillH))
        pillPanel.contentView = pillView
        pillPanel.orderFront(nil)

        // Full right half of usable screen (matching SpatialHUD default geometry).
        let startX = floor(s.midX)
        let rightRect = NSRect(x: startX, y: s.minY, width: s.maxX - startX, height: s.height)
        hudPanel = SpatialPanel(rect: rightRect)
        hudPanel.setFrame(rightRect, display: true)
        hudPanel.alphaValue = currentOpacity

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        hudWebView = WKWebView(frame: hudPanel.contentView!.bounds, configuration: cfg)
        hudWebView.autoresizingMask = [.width, .height]
        hudWebView.setValue(false, forKey: "drawsBackground")
        hudPanel.contentView?.addSubview(hudWebView)
        hudWebView.loadHTMLString(HUDRenderer.readyHTML(pages: 0, chars: 0), baseURL: nil)
        hudPanel.orderFront(nil)

        setupHotkeys()
        print("🚀 SpatialVision Online (Answer-Only HUD + Opt+C Multi-Page Capture). Ready.")
    }

    func setupHotkeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { (_, theEvent, userData) -> OSStatus in
            guard let userData = userData, let theEvent = theEvent else { return OSStatus(eventNotHandledErr) }
            var hkID = EventHotKeyID()
            GetEventParameter(theEvent, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { delegate.handleHotkey(hkID.id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)

        let opt = UInt32(optionKey)
        let regHK: (Int, UInt32) -> Void = { key, id in
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), opt, EventHotKeyID(signature: OSType(0x5356), id: id), GetApplicationEventTarget(), 0, &ref)
        }

        let binds: [(UInt32, Int)] = [
            (1, kVK_ANSI_S),             // Option + S : Solve (uses stitched pages + current view)
            (2, kVK_ANSI_T),             // Option + T : Diagnose failing tests / console
            (3, kVK_ANSI_Z),             // Option + Z : Show / hide HUD window
            (4, kVK_ANSI_I),             // Option + I : Toggle mouse interactivity
            (5, kVK_ANSI_LeftBracket),   // Option + [ : Scale down (0.90x)
            (6, kVK_ANSI_RightBracket),  // Option + ] : Scale up (1.10x)
            (7, kVK_ANSI_Minus),         // Option + - : Opacity -20%
            (8, kVK_ANSI_Equal),         // Option + = : Opacity +20%
            (9, kVK_DownArrow),          // Option + Down : Scroll down (+350px)
            (10, kVK_UpArrow),           // Option + Up : Scroll up (-350px)
            (11, kVK_ANSI_R),            // Option + R : Reset pages & HUD
            (12, kVK_ANSI_X),            // Option + X : Cancel active request & hide
            (13, kVK_ANSI_Q),            // Option + Q : Clean quit
            (14, kVK_ANSI_C)             // Option + C : Capture & stitch page
        ]
        for (id, key) in binds { regHK(key, id) }

        // Swallow all remaining Option + key chords so stray symbols never leak into editors.
        let allCandidateKeys: [Int] = [
            kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
            kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
            kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
            kVK_ANSI_Y, kVK_ANSI_Z,
            kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7,
            kVK_ANSI_8, kVK_ANSI_9,
            kVK_ANSI_Equal, kVK_ANSI_Minus, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket,
            kVK_ANSI_Semicolon, kVK_ANSI_Slash, kVK_ANSI_Quote, kVK_ANSI_Comma, kVK_ANSI_Period,
            kVK_ANSI_Grave, kVK_ANSI_Backslash
        ]
        let activeSet = Set(binds.map { $0.1 })
        for code in allCandidateKeys where !activeSet.contains(code) {
            regHK(code, 9999)
        }
    }

    func handleHotkey(_ id: UInt32) {
        switch id {
        case 1:  triggerSolvePipeline()
        case 2:  triggerDiagnosticPipeline()
        case 3:  toggleHUDVisibility()
        case 4:  toggleHUDInteractivity()
        case 5:  scaleHUD(0.90)
        case 6:  scaleHUD(1.10)
        case 7:  adjustOpacity(-0.20)
        case 8:  adjustOpacity(+0.20)
        case 9:  scrollHUD(delta: 350)
        case 10: scrollHUD(delta: -350)
        case 11: resetAll()
        case 12: cancelAndHide()
        case 13: cleanQuit()
        case 14: triggerCapturePage()
        default: break
        }
    }

    func scrollHUD(delta: CGFloat) {
        let script = "window.scrollBy({top: \(Int(delta)), behavior: 'smooth'});"
        hudWebView.evaluateJavaScript(script, completionHandler: nil)
    }

    func scaleHUD(_ factor: CGFloat) {
        guard let screen = hudPanel.screen ?? NSScreen.main else { return }
        let s = screen.visibleFrame
        let f = hudPanel.frame
        let clampedW = min(s.width * 0.85, max(360, f.width * factor))
        let clampedH = min(s.height, max(380, f.height * factor))
        let newX = max(s.minX, min(s.maxX - clampedW, f.maxX - clampedW))
        let newY = max(s.minY, min(s.maxY - clampedH, f.maxY - clampedH))
        hudPanel.setFrame(NSRect(x: newX, y: newY, width: clampedW, height: clampedH), display: true, animate: false)
    }

    func adjustOpacity(_ delta: CGFloat) {
        currentOpacity = min(1.0, max(0.20, ((currentOpacity + delta) * 100).rounded() / 100.0))
        hudPanel.alphaValue = currentOpacity
        hudPanel.orderFront(nil)
        let pct = Int((currentOpacity * 100).rounded())
        let js = """
        (function() {
            var el = document.getElementById('hud-opacity-toast');
            if (!el) {
                el = document.createElement('div');
                el.id = 'hud-opacity-toast';
                el.style.cssText = 'position:fixed;bottom:16px;right:16px;background:rgba(15,23,42,0.92);color:#38bdf8;border:1px solid rgba(56,189,248,0.45);padding:5px 12px;border-radius:6px;font-size:11px;font-weight:700;font-family:-apple-system,sans-serif;z-index:99999;pointer-events:none;transition:opacity 0.25s ease;';
                document.body.appendChild(el);
            }
            el.textContent = 'OPACITY: \(pct)%';
            el.style.opacity = '1';
            clearTimeout(window.__opTimer);
            window.__opTimer = setTimeout(function() { el.style.opacity = '0'; }, 1200);
        })();
        """
        hudWebView.evaluateJavaScript(js, completionHandler: nil)
        print("🌓 SpatialVision Opacity: \(pct)%")
    }

    func toggleHUDVisibility() {
        let isVisible = hudPanel.alphaValue > 0.05
        if isVisible {
            hudPanel.alphaValue = 0.0
        } else {
            hudPanel.alphaValue = currentOpacity
            hudPanel.orderFront(nil)
        }
    }

    func toggleHUDInteractivity() {
        hudPanel.isInteractive.toggle()
        hudPanel.ignoresMouseEvents = !hudPanel.isInteractive
        if hudPanel.isInteractive {
            hudPanel.contentView?.layer?.borderColor = NSColor.white.cgColor
            hudPanel.contentView?.layer?.borderWidth = 2.5
        } else {
            hudPanel.contentView?.layer?.borderColor = NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
            hudPanel.contentView?.layer?.borderWidth = 2.0
        }
        print("🖱️ SpatialVision Interactivity: \(hudPanel.isInteractive ? "ON" : "OFF (Click-Through)")")
    }

    func triggerCapturePage() {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            guard let bundle = await SpatialOCRManager.shared.captureAndStitch(preserveBuffer: true) else {
                self.pillView.applyState(.error("OCR FAILED"))
                return
            }
            let totalKB = bundle.jpegPages.reduce(0) { $0 + $1.count } / 1024
            print("📸 Captured page \(bundle.pageCount) (\(bundle.ocrText.count) chars OCR, \(totalKB) KB JPEG total)")
            self.pillView.applyState(.captured(bundle.pageCount))
            self.hudWebView.loadHTMLString(
                HUDRenderer.readyHTML(pages: bundle.pageCount, chars: bundle.ocrText.count),
                baseURL: nil
            )
            self.hudPanel.alphaValue = self.currentOpacity
            self.hudPanel.orderFront(nil)
        }
    }

    func triggerSolvePipeline() {
        activeTask?.cancel()
        let hasPriorPages = SpatialOCRManager.shared.pageCount > 0
        pillView.applyState(.analyzing(max(1, SpatialOCRManager.shared.pageCount)))
        hudWebView.loadHTMLString(
            HUDRenderer.loadingHTML(
                title: "SOLVING",
                detail: hasPriorPages ? "Combining stitched pages + current screen and calling Gemini..." : "Capturing screen (OCR + JPEG) and calling Gemini..."
            ),
            baseURL: nil
        )
        hudPanel.alphaValue = currentOpacity
        hudPanel.orderFront(nil)

        activeTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            guard let bundle = await SpatialOCRManager.shared.captureAndStitch(preserveBuffer: hasPriorPages) else {
                self.pillView.applyState(.error("OCR FAILED"))
                self.hudWebView.loadHTMLString(HUDRenderer.errorHTML(title: "CAPTURE FAILED", message: "Could not read screen. Check Screen & System Audio Recording permission."), baseURL: nil)
                return
            }
            if Task.isCancelled { return }
            let totalKB = bundle.jpegPages.reduce(0) { $0 + $1.count } / 1024
            print("⚡ Solving \(bundle.pageCount) page(s) (\(bundle.ocrText.count) chars OCR, \(totalKB) KB JPEG)...")
            self.pillView.applyState(.analyzing(bundle.pageCount))

            do {
                let answer = try await GeminiRESTClient.shared.requestSolution(bundle: bundle)
                if Task.isCancelled { return }
                let rendered = HUDRenderer.answerHTML(answer: answer, isDiagnostic: false, pageCount: bundle.pageCount)
                if !rendered.extractedCode.isEmpty {
                    self.lastGeneratedCode = rendered.extractedCode
                }
                self.hudWebView.loadHTMLString(rendered.html, baseURL: nil)
                self.hudPanel.alphaValue = self.currentOpacity
                self.hudPanel.orderFront(nil)
                self.pillView.applyState(.solutionReady)
            } catch is CancellationError {
                return
            } catch {
                print("❌ Solve Error: \(error.localizedDescription)")
                let title = error.localizedDescription.contains("API_KEY") ? "NO API KEY" : "SOLVE ERROR"
                self.pillView.applyState(.error(title))
                self.hudWebView.loadHTMLString(HUDRenderer.errorHTML(title: title, message: error.localizedDescription), baseURL: nil)
            }
        }
    }

    func triggerDiagnosticPipeline() {
        activeTask?.cancel()
        pillView.applyState(.evaluating)
        hudWebView.loadHTMLString(
            HUDRenderer.loadingHTML(title: "DIAGNOSING", detail: "Reading test failure / console output and comparing with your solution..."),
            baseURL: nil
        )
        hudPanel.alphaValue = currentOpacity
        hudPanel.orderFront(nil)

        activeTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            guard let bundle = await SpatialOCRManager.shared.captureAndStitch(preserveBuffer: true) else {
                self.pillView.applyState(.error("OCR FAILED"))
                self.hudWebView.loadHTMLString(HUDRenderer.errorHTML(title: "CAPTURE FAILED", message: "Could not read screen."), baseURL: nil)
                return
            }
            if Task.isCancelled { return }
            let totalKB = bundle.jpegPages.reduce(0) { $0 + $1.count } / 1024
            print("🔍 Diagnosing console with \(bundle.pageCount) page(s) (\(bundle.ocrText.count) chars OCR, \(totalKB) KB JPEG)...")

            do {
                let answer = try await GeminiRESTClient.shared.requestDiagnosticAssistance(
                    bundle: bundle,
                    previousSolution: self.lastGeneratedCode
                )
                if Task.isCancelled { return }
                let rendered = HUDRenderer.answerHTML(answer: answer, isDiagnostic: true, pageCount: bundle.pageCount)
                if !rendered.extractedCode.isEmpty {
                    self.lastGeneratedCode = rendered.extractedCode
                }
                self.hudWebView.loadHTMLString(rendered.html, baseURL: nil)
                self.hudPanel.alphaValue = self.currentOpacity
                self.hudPanel.orderFront(nil)
                self.pillView.applyState(.diagnosticReady)
            } catch is CancellationError {
                return
            } catch {
                print("❌ Diagnostic Error: \(error.localizedDescription)")
                self.pillView.applyState(.error("DIAG ERROR"))
                self.hudWebView.loadHTMLString(HUDRenderer.errorHTML(title: "DIAG ERROR", message: error.localizedDescription), baseURL: nil)
            }
        }
    }

    func cancelAndHide() {
        activeTask?.cancel()
        activeTask = nil
        hudPanel.alphaValue = 0.0
        hudPanel.isInteractive = false
        hudPanel.ignoresMouseEvents = true
        let pages = SpatialOCRManager.shared.pageCount
        pillView.applyState(pages > 0 ? .captured(pages) : .idle)
        print("🛑 Cancelled active request & hid HUD.")
    }

    func resetAll() {
        activeTask?.cancel()
        activeTask = nil
        SpatialOCRManager.shared.reset()
        lastGeneratedCode = ""
        hudPanel.isInteractive = false
        hudPanel.ignoresMouseEvents = true
        hudPanel.contentView?.layer?.borderColor = NSColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
        hudPanel.contentView?.layer?.borderWidth = 2.0
        hudWebView.loadHTMLString(HUDRenderer.readyHTML(pages: 0, chars: 0), baseURL: nil)
        hudPanel.alphaValue = currentOpacity
        hudPanel.orderFront(nil)
        pillView.applyState(.idle)
        print("🔄 SpatialVision reset (ready for next question).")
    }

    func cleanQuit() {
        activeTask?.cancel()
        activeTask = nil
        close(lock)
        unlink("/tmp/com.swikar.spatialvision.lock")
        print("👋 SpatialVision Clean Quit.")
        exit(0)
    }
}

// ============================================================================
// 9. Application Entry Point
// ============================================================================
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
