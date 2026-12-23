#if os(macOS)
import AppKit
#endif
import AppState
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import WebKit

/// Rasterized vector or bitmap asset ready to upload into `TexturePool` and inspect in `ZeroKitLightboxWindow`.
public struct ZeroKitRasterAsset {
    public let cgImage: CGImage
    public let pointSize: CGSize
    public let rawData: Data?
    public let suggestedName: String
    public let localPath: String?
    /// Inline formulas: the box of the visible pixels, in points from the image's top left.
    public var inkRectPt: CGRect? = nil
    /// Inline formulas: the text baseline, in points from the image's top.
    public var baselinePt: CGFloat? = nil
}

/// Single lazy, auto-hibernating offscreen vector rasterizer for LaTeX math (KaTeX),
/// Mermaid diagrams (`vendor/mermaid.min.js`), and SVG images.
/// Starts with 0 WebViews in memory; hibernates and tears down the WebView after 20s idle.
@MainActor public final class ZeroKitRichBlockRasterizer: NSObject, WKNavigationDelegate {
    public static let shared = ZeroKitRichBlockRasterizer()

    public enum State {
        case loading
        case ready(ZeroKitRasterAsset)
        case failed(String)
    }

    private var webView: WKWebView?
    private var ready = false
    private var readyWaiters: [CheckedContinuation<Bool, Never>] = []
    private var states: [String: State] = [:]
    private var lruKeys: [String] = []
    private var waiters: [String: [() -> Void]] = [:]
    private var queue: [() async -> Void] = []
    private var pumping = false
    private var idleTimer: Timer?
    private var totalCachedBytes = 0
    private let maxCachedBytes = 96 * 1024 * 1024

    private static let rasterPageURL: URL? = {
        if let r = Bundle.main.resourceURL {
            let packaged = r.appendingPathComponent("YahuiApp_ChatHost.bundle/Chat/zerokit-raster.html")
            if FileManager.default.fileExists(atPath: packaged.path) { return packaged }
        }
        return Bundle.module.url(forResource: "Chat", withExtension: nil)?.appendingPathComponent("zerokit-raster.html")
    }()

    private override init() {
        super.init()
    }

    // MARK: - Public Request API

    public func mathState(
        tex: String,
        display: Bool,
        colorHex: String,
        fontSizePt: Float,
        onReady: @escaping () -> Void
    ) -> State {
        let roundedFont = Int(fontSizePt.rounded())
        let key = "math:\(display ? "D" : "I"):\(roundedFont):\(colorHex):\(tex)"
        return lookupOrEnqueue(key: key, onReady: onReady) { [weak self] in
            guard let self else { return }
            await self.runMathJob(key: key, tex: tex, display: display, colorHex: colorHex, fontSizePt: CGFloat(roundedFont))
        }
    }

    public func mermaidState(
        source: String,
        isDark: Bool,
        maxWidthPt: Float,
        onReady: @escaping () -> Void
    ) -> State {
        _ = maxWidthPt
        // Render at a fixed canonical canvas width once per theme+source and scale down smoothly via fittedImageSize.
        // Keying without width buckets avoids re-rasterizing in WKWebView on every pane/window resize step.
        let renderWidthPt = 1100
        let key = "mmd:\(isDark ? "D" : "L"):\(source)"
        return lookupOrEnqueue(key: key, onReady: onReady) { [weak self] in
            guard let self else { return }
            await self.runMermaidJob(key: key, source: source, isDark: isDark, maxWidthPt: CGFloat(renderWidthPt))
        }
    }

    public func rasterizeSvgData(_ data: Data, maxWidthPt: CGFloat = 800, scale: CGFloat = 2.5) async -> ZeroKitRasterAsset? {
        guard await ensureLoaded() else { return nil }
        bumpIdleTimer()
        let b64 = data.base64EncodedString()
        let args: [String: Any] = ["svgBase64": b64, "maxWidthPx": Double(maxWidthPt)]
        guard let res = await evalRaster("return await window.ZeroKitRaster.renderSvg(args);", args: args),
              res["ok"] as? Bool == true,
              let w = res["width"] as? Double,
              let h = res["height"] as? Double,
              let cg = await snapshotPDF(widthPt: w, heightPt: h, scale: scale) else {
            return nil
        }
        return ZeroKitRasterAsset(cgImage: cg, pointSize: CGSize(width: w, height: h), rawData: data,
                                  suggestedName: "image.svg", localPath: nil)
    }

    private func lookupOrEnqueue(key: String, onReady: @escaping () -> Void, work: @escaping () async -> Void) -> State {
        if let existing = states[key] {
            if case .loading = existing {
                waiters[key, default: []].append(onReady)
            } else {
                touchLRU(key)
            }
            return existing
        }
        states[key] = .loading
        waiters[key] = [onReady]
        queue.append(work)
        pumpIfNeeded()
        return .loading
    }

    private func pumpIfNeeded() {
        guard !pumping else { return }
        pumping = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            while !self.queue.isEmpty {
                let job = self.queue.removeFirst()
                await job()
            }
            self.pumping = false
            self.bumpIdleTimer()
        }
    }

    private func finishJob(key: String, state: State, byteCost: Int = 0) {
        states[key] = state
        if case .ready = state {
            totalCachedBytes += byteCost
            touchLRU(key)
            while totalCachedBytes > maxCachedBytes, let victim = lruKeys.first {
                lruKeys.removeFirst()
                if case .ready(let asset) = states.removeValue(forKey: victim) {
                    totalCachedBytes = max(0, totalCachedBytes - asset.cgImage.width * asset.cgImage.height * 4)
                }
            }
        }
        let cbs = waiters.removeValue(forKey: key) ?? []
        for cb in cbs { cb() }
    }

    private func touchLRU(_ key: String) {
        lruKeys.removeAll { $0 == key }
        lruKeys.append(key)
    }

    // MARK: - Jobs

    private func runMathJob(key: String, tex: String, display: Bool, colorHex: String, fontSizePt: CGFloat) async {
        guard await ensureLoaded() else {
            finishJob(key: key, state: .failed("Rasterizer unavailable"))
            return
        }
        bumpIdleTimer()
        let args: [String: Any] = [
            "tex": tex,
            "display": display,
            "color": colorHex,
            "fontSizePx": Double(fontSizePt)
        ]
        guard let res = await evalRaster(display ? Self.renderMathScript : Self.renderInlineMathScript, args: args),
              res["ok"] as? Bool == true,
              let w = res["width"] as? Double,
              let h = res["height"] as? Double,
              let cg = await snapshotPDF(widthPt: w, heightPt: h, scale: 3.0) else {
            finishJob(key: key, state: .failed("Invalid TeX"))
            return
        }
        var asset = ZeroKitRasterAsset(cgImage: cg, pointSize: CGSize(width: w, height: h), rawData: nil,
                                       suggestedName: "formula.png", localPath: nil)
        if !display {
            // The image has padding around the formula; a line of text places the formula by what is drawn and
            // by its baseline, not by the image's box.
            asset.inkRectPt = Self.inkRect(of: cg, pointSize: asset.pointSize)
            asset.baselinePt = (res["baseline"] as? Double).map { CGFloat($0) }
        }
        finishJob(key: key, state: .ready(asset), byteCost: cg.width * cg.height * 4)
    }

    private func runMermaidJob(key: String, source: String, isDark: Bool, maxWidthPt: CGFloat) async {
        guard await ensureLoaded() else {
            finishJob(key: key, state: .failed("Rasterizer unavailable"))
            return
        }
        bumpIdleTimer()
        let args: [String: Any] = [
            "source": source,
            "isDark": isDark,
            "maxWidthPx": Double(maxWidthPt)
        ]
        guard let res = await evalRaster("return await window.ZeroKitRaster.renderMermaid(args);", args: args) else {
            finishJob(key: key, state: .failed("Mermaid evaluation failed"))
            return
        }
        guard res["ok"] as? Bool == true,
              let w = res["width"] as? Double,
              let h = res["height"] as? Double,
              let cg = await snapshotPDF(widthPt: w, heightPt: h, scale: 2.5) else {
            let msg = (res["error"] as? String) ?? "Mermaid syntax error"
            finishJob(key: key, state: .failed(msg))
            return
        }
        let asset = ZeroKitRasterAsset(cgImage: cg, pointSize: CGSize(width: w, height: h), rawData: nil,
                                       suggestedName: "diagram.png", localPath: nil)
        finishJob(key: key, state: .ready(asset), byteCost: cg.width * cg.height * 4)
    }

    // MARK: - Offscreen WKWebView Lifecycle

    private func ensureLoaded() async -> Bool {
        if ready && webView != nil { return true }
        if webView == nil {
            guard let url = Self.rasterPageURL else { return false }
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = .nonPersistent()
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: cfg)
            #if os(macOS)
            wv.setValue(false, forKey: "drawsBackground")
            #else
            wv.isOpaque = false
            #endif
            wv.navigationDelegate = self
            webView = wv
            ready = false
            wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        if ready { return true }
        return await withCheckedContinuation { cont in
            readyWaiters.append(cont)
        }
    }

    private func bumpIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 20.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.pumping else { return }
                self.hibernateWebView()
            }
        }
    }

    public func hibernateWebView() {
        idleTimer?.invalidate()
        idleTimer = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        ready = false
        for waiter in readyWaiters { waiter.resume(returning: false) }
        readyWaiters.removeAll()
    }

    private func evalRaster(_ script: String, args: [String: Any]) async -> [String: Any]? {
        guard let webView else { return nil }
        let val = try? await webView.callAsyncJavaScript(script, arguments: ["args": args], in: nil, contentWorld: .page)
        return val as? [String: Any]
    }

    private func snapshotPDF(widthPt: Double, heightPt: Double, scale: CGFloat) async -> CGImage? {
        guard let webView, widthPt > 1, heightPt > 1 else { return nil }
        let targetW = max(1200.0, widthPt + 32)
        let targetH = max(900.0, heightPt + 32)
        if abs(webView.frame.width - targetW) > 1 || abs(webView.frame.height - targetH) > 1 {
            webView.frame = CGRect(x: 0, y: 0, width: targetW, height: targetH)
        }
        let pdfConfig = WKPDFConfiguration()
        pdfConfig.rect = CGRect(x: 0, y: 0, width: widthPt, height: heightPt)
        let pdfData: Data? = await withCheckedContinuation { cont in
            webView.createPDF(configuration: pdfConfig) { result in
                cont.resume(returning: try? result.get())
            }
        }
        guard let pdfData,
              let provider = CGDataProvider(data: pdfData as CFData),
              let doc = CGPDFDocument(provider),
              let page = doc.page(at: 1) else {
            return nil
        }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }

        let maxDim = max(CGFloat(widthPt), CGFloat(heightPt))
        let safeScale = min(scale, 4096.0 / max(1, maxDim))
        let pxW = max(2, Int((CGFloat(widthPt) * safeScale).rounded(.up)))
        let pxH = max(2, Int((CGFloat(heightPt) * safeScale).rounded(.up)))
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.scaleBy(x: CGFloat(pxW) / box.width, y: CGFloat(pxH) / box.height)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = navigationAction.request.url, url.isFileURL, url.lastPathComponent == "zerokit-raster.html" {
            return .allow
        }
        return .cancel
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for w in waiters { w.resume(returning: true) }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        ready = false
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for w in waiters { w.resume(returning: false) }
    }

    // MARK: - Helpers

    private static let renderMathScript = "return await window.ZeroKitRaster.renderMath(args);"

    /// Renders an inline formula and also reports its baseline: a zero-size box set on the baseline of the
    /// formula's line, measured from the top of the page (the image starts there).
    private static let renderInlineMathScript = """
        const r = await window.ZeroKitRaster.renderMath(args);
        if (r && r.ok) {
          const stage = document.getElementById('stage');
          const probe = document.createElement('span');
          probe.style.cssText = 'display:inline-block;width:0;height:0;vertical-align:baseline';
          stage.appendChild(probe);
          r.baseline = probe.getBoundingClientRect().top + window.scrollY;
          probe.remove();
        }
        return r;
        """

    /// The box of the pixels that are not transparent, in points.
    static func inkRect(of image: CGImage, pointSize: CGSize) -> CGRect? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, pointSize.width > 0, pointSize.height > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let box: (Int, Int, Int, Int)? = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let px = raw.bindMemory(to: UInt8.self)
            var minX = w, minY = h, maxX = -1, maxY = -1
            for y in 0..<h {
                let row = y * w * 4
                for x in 0..<w where px[row + x * 4 + 3] > 16 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    maxY = y
                }
            }
            return maxX >= minX ? (minX, minY, maxX, maxY) : nil
        }
        guard let (minX, minY, maxX, maxY) = box else { return nil }
        let sx = pointSize.width / CGFloat(w)
        let sy = pointSize.height / CGFloat(h)
        return CGRect(x: CGFloat(minX) * sx, y: CGFloat(minY) * sy,
                      width: CGFloat(maxX - minX + 1) * sx, height: CGFloat(maxY - minY + 1) * sy)
    }

    public static func encodePNG(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Lightweight synchronous fallback text before KaTeX finishes rasterizing.
    public static func prettifyTeXFallback(_ tex: String) -> String {
        var s = tex
        let map: [(String, String)] = [
            ("\\rightarrow", "→"), ("\\to", "→"), ("\\leftarrow", "←"), ("\\Rightarrow", "⇒"),
            ("\\leftrightarrow", "↔"), ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠"),
            ("\\approx", "≈"), ("\\times", "×"), ("\\cdot", "·"), ("\\pm", "±"),
            ("\\infty", "∞"), ("\\partial", "∂"), ("\\nabla", "∇"), ("\\sum", "∑"),
            ("\\prod", "∏"), ("\\int", "∫"), ("\\sqrt", "√"), ("\\alpha", "α"),
            ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"), ("\\epsilon", "ε"),
            ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"), ("\\pi", "π"),
            ("\\sigma", "σ"), ("\\omega", "ω"), ("\\Delta", "Δ"), ("\\Sigma", "Σ"), ("\\Omega", "Ω")
        ]
        for (k, v) in map { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }
}

/// Asynchronous deduplicated image loader for `Block.image`, `ToolCall.images`, and local Markdown images.
@MainActor public final class ZeroKitImageStore {
    public static let shared = ZeroKitImageStore()

    public enum State {
        case loading
        case ready(ZeroKitRasterAsset)
        case failed(String)
    }

    private var states: [String: State] = [:]
    private var waiters: [String: [() -> Void]] = [:]

    private init() {}

    public func state(
        for source: ZeroKitMarkdown.ImageSource,
        machineId: String,
        paneId: String,
        session: ChatSession?,
        model: AppModel?,
        onReady: @escaping () -> Void
    ) -> State {
        let key = cacheKey(source: source, machineId: machineId, conversationId: session?.conversationId)
        if let existing = states[key] {
            if case .loading = existing {
                waiters[key, default: []].append(onReady)
            }
            return existing
        }

        states[key] = .loading
        waiters[key] = [onReady]

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.load(source: source, machineId: machineId, paneId: paneId, session: session, model: model)
            self.states[key] = result
            let cbs = self.waiters.removeValue(forKey: key) ?? []
            for cb in cbs { cb() }
        }
        return .loading
    }

    /// Forgets a failed load of `source`: the next `state(for:)` loads it again.
    public func forgetFailure(of source: ZeroKitMarkdown.ImageSource, machineId: String, conversationId: String?) {
        let key = cacheKey(source: source, machineId: machineId, conversationId: conversationId)
        if case .failed? = states[key] { states[key] = nil }
    }

    private func cacheKey(source: ZeroKitMarkdown.ImageSource, machineId: String, conversationId: String?) -> String {
        switch source {
        case .contentRef(let id, let ver, _, _, _):
            return "ref:\(machineId):\(conversationId ?? "-"):\(id):\(ver)"
        case .localPath(let path, _, _):
            return "path:\(machineId):\(conversationId ?? "-"):\(path)"
        case .remoteURL(let url, _, _):
            return "remote:\(url)"
        }
    }

    private func load(
        source: ZeroKitMarkdown.ImageSource,
        machineId: String,
        paneId: String,
        session: ChatSession?,
        model: AppModel?
    ) async -> State {
        switch source {
        case .remoteURL:
            return .failed("Remote image")

        case .localPath(let path, let declaredMime, let name):
            var data: Data?
            var mime = declaredMime
            if let sent = SentAttachments.shared.image(machineId: machineId, path: path), sent.full,
               let range = sent.dataUrl.range(of: ";base64,"),
               let decoded = Data(base64Encoded: String(sent.dataUrl[range.upperBound...])) {
                data = decoded
                mime = SvgImage.mime(dataUrl: sent.dataUrl) ?? mime
            } else if let model {
                let pane = model.catalog.catalog(machineId)?.pane(paneId)
                let res = await model.readMessageImage(
                    machineId: machineId,
                    path: path,
                    attachment: session?.isAttached(path) == true,
                    workspaceId: pane?.workspaceId,
                    terminalId: pane?.terminalId,
                    conversationId: session?.conversationId,
                    cap: 15 * 1024 * 1024
                )
                switch res {
                case .image(let d, let m):
                    data = d
                    mime = m ?? mime
                case .tooLarge:
                    return .failed("Image too large")
                case .failed(let code):
                    return .failed(code == "not_found" || code == "deleted" ? "No longer available" : "Image unavailable")
                }
            }
            guard let raw = data else { return .failed("Image unavailable") }
            return await decodeImageData(raw, mime: mime, name: name ?? (path as NSString).lastPathComponent, localPath: path)

        case .contentRef(let id, let version, let size, let mime, let name):
            guard let session else { return .failed("Image unavailable") }
            var buf = Data()
            var offset: UInt64 = 0
            do {
                while buf.count <= 15 * 1024 * 1024 {
                    let chunk = try await session.readContent(
                        id: id,
                        version: version,
                        size: size,
                        offset: offset,
                        maxBytes: max(min(size, 512 * 1024), 32 * 1024)
                    )
                    buf.append(chunk.data)
                    if chunk.eof || chunk.nextOffset <= offset { break }
                    offset = chunk.nextOffset
                }
            } catch {
                return .failed("Image unavailable")
            }
            return await decodeImageData(buf, mime: mime, name: name ?? "image.png", localPath: nil)
        }
    }

    private func decodeImageData(_ data: Data, mime: String?, name: String, localPath: String?) async -> State {
        if SvgImage.isSvg(mime: mime) || (mime == nil && name.lowercased().hasSuffix(".svg")) {
            if let asset = await ZeroKitRichBlockRasterizer.shared.rasterizeSvgData(data) {
                return .ready(ZeroKitRasterAsset(cgImage: asset.cgImage, pointSize: asset.pointSize,
                                                  rawData: data, suggestedName: name, localPath: localPath))
            }
            return .failed("Invalid SVG")
        }

        let decoded: CGImage? = await Task.detached(priority: .userInitiated) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
        }.value

        guard let cg = decoded else { return .failed("Unsupported image") }
        let ptSize = CGSize(width: max(1, CGFloat(cg.width) / 2.0), height: max(1, CGFloat(cg.height) / 2.0))
        return .ready(ZeroKitRasterAsset(cgImage: cg, pointSize: ptSize, rawData: data, suggestedName: name, localPath: localPath))
    }
}

/// A picture of the conversation for the touch viewer, which also shows an image loading, or why it failed with Retry.
public struct ZeroKitMediaEntry: Identifiable {
    public enum Kind {
        case image(ZeroKitMarkdown.ImageSource)
        case mermaid(source: String, preview: ZeroKitRasterAsset?, isDark: Bool)
    }

    public let id: String
    /// The image's alt text or name; "" for a tool call's image (its file's name once loaded).
    public let title: String
    public let kind: Kind
}

/// Item shown inside the in-pane `ZeroKitPaneMediaModal` viewer (supports ← / → paging).
public enum ZeroKitMediaModalItem: Identifiable {
    case image(id: String, asset: ZeroKitRasterAsset, title: String)
    case mermaid(id: String, source: String, previewAsset: ZeroKitRasterAsset?, isDark: Bool, title: String)

    public var id: String {
        switch self {
        case .image(let id, _, _), .mermaid(let id, _, _, _, _): return id
        }
    }

    public var title: String {
        switch self {
        case .image(_, _, let title), .mermaid(_, _, _, _, let title): return title
        }
    }
}
