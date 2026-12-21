#if os(macOS)
import AppKit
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

    public var nsImage: NSImage {
        NSImage(cgImage: cgImage, size: pointSize)
    }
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
        guard let res = await evalRaster("return await window.ZeroKitRaster.renderMath(args);", args: args),
              res["ok"] as? Bool == true,
              let w = res["width"] as? Double,
              let h = res["height"] as? Double,
              let cg = await snapshotPDF(widthPt: w, heightPt: h, scale: 3.0) else {
            finishJob(key: key, state: .failed("Invalid TeX"))
            return
        }
        let asset = ZeroKitRasterAsset(cgImage: cg, pointSize: CGSize(width: w, height: h), rawData: nil,
                                       suggestedName: "formula.png", localPath: nil)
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
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900), configuration: cfg)
            wv.setValue(false, forKey: "drawsBackground")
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
            webView.frame = NSRect(x: 0, y: 0, width: targetW, height: targetH)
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

    public static func encodePNG(_ image: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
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

/// Bridge controller for zoom buttons shared between SwiftUI bar and active AppKit/WKWebView stage.
@MainActor final class ZeroKitMediaStageCommands {
    var zoomBy: ((CGFloat) -> Void)?
    var resetZoom: (() -> Void)?
    var fitToViewport: (() -> Void)?
    var onZoomPercent: ((Int) -> Void)?
    var onKeyAction: ((String) -> Void)?
}

/// In-pane modal overlay for inspecting images and interactive Mermaid diagrams with ← / → paging.
@MainActor public struct ZeroKitPaneMediaModal: View {
    let items: [ZeroKitMediaModalItem]
    @Binding var selectedIndex: Int
    let isLocalOnThisMac: Bool
    let onClose: () -> Void

    @State private var zoomPercent: Int = 100
    @State private var copiedFeedback = false
    @State private var commands = ZeroKitMediaStageCommands()
    @State private var hostWindowBox = WeakWindowBox()
    @State private var keyMonitor: Any?
    @Environment(\.theme) private var theme

    public init(
        items: [ZeroKitMediaModalItem],
        selectedIndex: Binding<Int>,
        isLocalOnThisMac: Bool,
        onClose: @escaping () -> Void
    ) {
        self.items = items
        self._selectedIndex = selectedIndex
        self.isLocalOnThisMac = isLocalOnThisMac
        self.onClose = onClose
    }

    private var safeIndex: Int {
        guard !items.isEmpty else { return 0 }
        return max(0, min(items.count - 1, selectedIndex))
    }

    private var currentItem: ZeroKitMediaModalItem? {
        guard !items.isEmpty else { return nil }
        return items[safeIndex]
    }

    private var canGoPrev: Bool { safeIndex > 0 }
    private var canGoNext: Bool { safeIndex + 1 < items.count }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.black.opacity(0.62))
                .contentShape(Rectangle())
                .onTapGesture { onClose() }

            if let item = currentItem {
                VStack(spacing: 0) {
                    toolbar(for: item)
                    Divider().opacity(0.35)
                    ZStack {
                        stageView(for: item)
                            .id(item.id)
                        if items.count > 1 {
                            edgeNavigationArrows
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                    footerHint(for: item)
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(theme.appearance == .light
                              ? Color(white: 0.96, opacity: 0.96)
                              : Color(white: 0.11, opacity: 0.95))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(theme.color(.line), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.38), radius: 22, y: 10)
                .padding(18)
            }
        }
        .background(ModalWindowReader(box: hostWindowBox).allowsHitTesting(false))
        .onAppear {
            wireStageCallbacks()
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
        }
    }

    @ViewBuilder
    private func toolbar(for item: ZeroKitMediaModalItem) -> some View {
        HStack(spacing: 8) {
            if items.count > 1 {
                Text("\(safeIndex + 1) / \(items.count)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(theme.color(.secondary))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(theme.color(.code)))
            }
            Text(item.title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(theme.color(.text))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            Group {
                Button { commands.zoomBy?(1.0 / 1.25) } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .help("Zoom out")

                Text("\(zoomPercent)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.color(.secondary))
                    .frame(minWidth: 38, alignment: .center)

                Button { commands.zoomBy?(1.25) } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .help("Zoom in")

                Button("Fit") { commands.fitToViewport?() }
                    .font(.caption.weight(.medium))

                Button("100%") { commands.resetZoom?() }
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.color(.secondary))

            Divider().frame(height: 14)

            actions(for: item)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(theme.color(.secondary))
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func actions(for item: ZeroKitMediaModalItem) -> some View {
        switch item {
        case .image(_, let asset, _):
            Button(copiedFeedback ? "Copied" : "Copy Image") {
                NSPasteboard.yahui.clearContents()
                NSPasteboard.yahui.writeObjects([asset.nsImage])
                flashCopied()
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(copiedFeedback ? theme.color(.success) : theme.color(.text))

            Button("Save As…") {
                saveAsset(asset)
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(theme.color(.text))

            if isLocalOnThisMac, let p = asset.localPath, p.hasPrefix("/") {
                Button("Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.color(.link))
            }

        case .mermaid(_, let source, let previewAsset, _, _):
            Button(copiedFeedback ? "Copied" : "Copy Source") {
                NSPasteboard.yahui.clearContents()
                NSPasteboard.yahui.setString(source, forType: .string)
                flashCopied()
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(copiedFeedback ? theme.color(.success) : theme.color(.text))

            if let asset = previewAsset {
                Button("Copy PNG") {
                    NSPasteboard.yahui.clearContents()
                    NSPasteboard.yahui.writeObjects([asset.nsImage])
                    flashCopied()
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.color(.text))

                Button("Save PNG…") {
                    saveAsset(asset)
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.color(.text))
            }
        }
    }

    @ViewBuilder
    private func stageView(for item: ZeroKitMediaModalItem) -> some View {
        switch item {
        case .image(_, let asset, _):
            ZeroKitInteractiveImageStage(asset: asset, commands: commands, onBackdropClick: onClose)
        case .mermaid(_, let source, _, let isDark, _):
            ZeroKitInteractiveMermaidStage(source: source, isDark: isDark, commands: commands)
        }
    }

    private var edgeNavigationArrows: some View {
        HStack {
            Button {
                stepItem(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(canGoPrev ? theme.color(.text) : theme.color(.nativeTertiary))
                    .frame(width: 34, height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.ultraThinMaterial)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoPrev)
            .help("Previous (←)")

            Spacer()

            Button {
                stepItem(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(canGoNext ? theme.color(.text) : theme.color(.nativeTertiary))
                    .frame(width: 34, height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.ultraThinMaterial)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
            .help("Next (→)")
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func footerHint(for item: ZeroKitMediaModalItem) -> some View {
        let navHint = items.count > 1 ? "← / → Switch · " : ""
        let stageHint = switch item {
        case .mermaid:
            "Drag background to pan · Scroll to zoom · Drag text to select · Esc Close"
        case .image:
            "Drag to pan · Scroll/Pinch to zoom · Double-click to toggle Fit · Esc Close"
        }
        Text(navHint + stageHint)
            .font(.caption2)
            .foregroundStyle(theme.color(.secondary))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 6)
    }

    private func wireStageCallbacks() {
        commands.onZoomPercent = { pct in
            zoomPercent = pct
        }
        commands.onKeyAction = { key in
            switch key {
            case "escape": onClose()
            case "prev": stepItem(-1)
            case "next": stepItem(1)
            default: break
            }
        }
    }

    private func stepItem(_ delta: Int) {
        let next = safeIndex + delta
        guard items.indices.contains(next) else { return }
        selectedIndex = next
    }

    private func flashCopied() {
        copiedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            copiedFeedback = false
        }
    }

    private func saveAsset(_ asset: ZeroKitRasterAsset) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asset.suggestedName
        if panel.runModal() == .OK, let url = panel.url,
           let out = asset.rawData ?? ZeroKitRichBlockRasterizer.encodePNG(asset.cgImage) {
            try? out.write(to: url)
        }
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak hostWindowBox] event in
            if let expectedWin = hostWindowBox?.window, event.window !== expectedWin {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 53 && mods.isEmpty { // Escape
                Task { @MainActor in onClose() }
                return nil
            }
            if event.keyCode == 123 && mods.isEmpty && items.count > 1 { // Left arrow
                Task { @MainActor in stepItem(-1) }
                return nil
            }
            if event.keyCode == 124 && mods.isEmpty && items.count > 1 { // Right arrow
                Task { @MainActor in stepItem(1) }
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

@MainActor private final class WeakWindowBox {
    weak var window: NSWindow?
}

private struct ModalWindowReader: NSViewRepresentable {
    let box: WeakWindowBox
    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        DispatchQueue.main.async { box.window = v.window }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if box.window !== nsView.window {
            DispatchQueue.main.async { box.window = nsView.window }
        }
    }
}

/// Smooth GPU-backed AppKit image pan & zoom stage for the in-pane modal.
private struct ZeroKitInteractiveImageStage: NSViewRepresentable {
    let asset: ZeroKitRasterAsset
    let commands: ZeroKitMediaStageCommands
    let onBackdropClick: () -> Void

    func makeNSView(context: Context) -> ImageStageNSView {
        let v = ImageStageNSView(asset: asset, commands: commands, onBackdropClick: onBackdropClick)
        return v
    }

    func updateNSView(_ nsView: ImageStageNSView, context: Context) {
        nsView.onBackdropClick = onBackdropClick
        nsView.setAsset(asset)
    }

    @MainActor final class ImageStageNSView: NSView {
        private var asset: ZeroKitRasterAsset
        private let commands: ZeroKitMediaStageCommands
        var onBackdropClick: () -> Void
        private var scale: CGFloat = 1.0
        private var pan: CGPoint = .zero
        private var didInitialFit = false
        private var dragStart: CGPoint?
        private var dragOriginPan: CGPoint = .zero
        private var dragMoved = false

        init(asset: ZeroKitRasterAsset, commands: ZeroKitMediaStageCommands, onBackdropClick: @escaping () -> Void) {
            self.asset = asset
            self.commands = commands
            self.onBackdropClick = onBackdropClick
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = nil
            wireCommands()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func setAsset(_ newAsset: ZeroKitRasterAsset) {
            if newAsset.cgImage !== asset.cgImage {
                asset = newAsset
                didInitialFit = false
                fitToViewport()
            }
            wireCommands()
        }

        private func wireCommands() {
            commands.zoomBy = { [weak self] factor in self?.zoom(by: factor, around: nil) }
            commands.resetZoom = { [weak self] in self?.resetTo100() }
            commands.fitToViewport = { [weak self] in self?.fitToViewport() }
        }

        override func layout() {
            super.layout()
            if !didInitialFit && bounds.width > 20 && bounds.height > 20 {
                didInitialFit = true
                fitToViewport()
            }
        }

        private var fitScale: CGFloat {
            let pad: CGFloat = 36
            let w = max(1, asset.pointSize.width)
            let h = max(1, asset.pointSize.height)
            let sx = max(0.05, (bounds.width - pad) / w)
            let sy = max(0.05, (bounds.height - pad) / h)
            return min(1.0, min(sx, sy))
        }

        private func fitToViewport() {
            guard bounds.width > 20 && bounds.height > 20 else { return }
            scale = fitScale
            pan = .zero
            notifyZoom()
            needsDisplay = true
        }

        private func resetTo100() {
            scale = 1.0
            pan = .zero
            notifyZoom()
            needsDisplay = true
        }

        private func zoom(by factor: CGFloat, around viewPt: CGPoint?) {
            let next = max(0.15, min(10.0, scale * factor))
            if let pt = viewPt {
                let cx = bounds.midX + pan.x
                let cy = bounds.midY + pan.y
                let ratio = next / max(0.01, scale)
                pan.x = (pt.x - bounds.midX) - (pt.x - cx) * ratio
                pan.y = (pt.y - bounds.midY) - (pt.y - cy) * ratio
            }
            scale = next
            notifyZoom()
            needsDisplay = true
        }

        private func notifyZoom() {
            commands.onZoomPercent?(Int((scale * 100.0).rounded()))
        }

        private var imageDrawRect: CGRect {
            let w = asset.pointSize.width * scale
            let h = asset.pointSize.height * scale
            return CGRect(x: bounds.midX + pan.x - w * 0.5, y: bounds.midY + pan.y - h * 0.5, width: w, height: h)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            ctx.interpolationQuality = .high
            let r = imageDrawRect
            ctx.draw(asset.cgImage, in: r)
            ctx.restoreGState()
        }

        override func scrollWheel(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) {
                let dy = event.scrollingDeltaY
                let dx = event.scrollingDeltaX
                if scale > fitScale + 0.01 {
                    pan.x += dx
                    pan.y -= dy
                    needsDisplay = true
                    return
                }
            }
            let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12.0
            let factor = exp(raw / 220.0)
            zoom(by: factor, around: pt)
        }

        override func magnify(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            zoom(by: 1.0 + event.magnification, around: pt)
        }

        override func mouseDown(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            if event.clickCount == 2 && imageDrawRect.contains(pt) {
                if scale > fitScale + 0.05 { fitToViewport() } else {
                    scale = max(1.0, fitScale * 2.0)
                    pan = .zero
                    notifyZoom()
                    needsDisplay = true
                }
                return
            }
            dragStart = pt
            dragOriginPan = pan
            dragMoved = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = dragStart else { return }
            let pt = convert(event.locationInWindow, from: nil)
            let dx = pt.x - start.x
            let dy = pt.y - start.y
            if hypot(dx, dy) > 3 { dragMoved = true }
            pan = CGPoint(x: dragOriginPan.x + dx, y: dragOriginPan.y + dy)
            needsDisplay = true
        }

        override func mouseUp(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            let wasDrag = dragMoved
            dragStart = nil
            if !wasDrag && !imageDrawRect.contains(pt) {
                onBackdropClick()
            }
        }
    }
}

/// Interactive vector SVG Mermaid stage inside the pane modal (pan, cursor-centered wheel zoom, and selectable text).
private struct ZeroKitInteractiveMermaidStage: NSViewRepresentable {
    let source: String
    let isDark: Bool
    let commands: ZeroKitMediaStageCommands

    func makeCoordinator() -> Coordinator {
        Coordinator(commands: commands)
    }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.userContentController.add(context.coordinator, name: "mermaidModal")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = context.coordinator
        context.coordinator.webView = wv
        context.coordinator.pendingRender = (source, isDark)
        context.coordinator.wireCommands()
        if let url = Self.modalPageURL {
            wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.wireCommands()
        context.coordinator.renderIfNeeded(source: source, isDark: isDark)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "mermaidModal")
        coordinator.webView = nil
    }

    private static let modalPageURL: URL? = {
        if let r = Bundle.main.resourceURL {
            let packaged = r.appendingPathComponent("YahuiApp_ChatHost.bundle/Chat/zerokit-mermaid-modal.html")
            if FileManager.default.fileExists(atPath: packaged.path) { return packaged }
        }
        return Bundle.module.url(forResource: "Chat", withExtension: nil)?.appendingPathComponent("zerokit-mermaid-modal.html")
    }()

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let commands: ZeroKitMediaStageCommands
        var pageReady = false
        var pendingRender: (source: String, isDark: Bool)?
        var lastRendered: (source: String, isDark: Bool)?

        init(commands: ZeroKitMediaStageCommands) {
            self.commands = commands
        }

        func wireCommands() {
            commands.zoomBy = { [weak self] factor in
                self?.webView?.evaluateJavaScript("window.ZeroKitMermaidModal && window.ZeroKitMermaidModal.zoomBy(\(Double(factor)));")
            }
            commands.resetZoom = { [weak self] in
                self?.webView?.evaluateJavaScript("window.ZeroKitMermaidModal && window.ZeroKitMermaidModal.resetZoom();")
            }
            commands.fitToViewport = { [weak self] in
                self?.webView?.evaluateJavaScript("window.ZeroKitMermaidModal && window.ZeroKitMermaidModal.fitToViewport();")
            }
        }

        func renderIfNeeded(source: String, isDark: Bool) {
            if let last = lastRendered, last.source == source && last.isDark == isDark { return }
            pendingRender = (source, isDark)
            flushRender()
        }

        private func flushRender() {
            guard pageReady, let webView, let target = pendingRender else { return }
            lastRendered = target
            Task { @MainActor in
                _ = try? await webView.callAsyncJavaScript(
                    "return await window.ZeroKitMermaidModal.render(args);",
                    arguments: ["args": ["source": target.source, "isDark": target.isDark]],
                    in: nil,
                    contentWorld: .page
                )
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let url = navigationAction.request.url, url.isFileURL, url.lastPathComponent == "zerokit-mermaid-modal.html" {
                return .allow
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageReady = true
            flushRender()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let dict = message.body as? [String: Any], let type = dict["type"] as? String else { return }
            if type == "zoom", let z = dict["zoom"] as? Int {
                commands.onZoomPercent?(z)
            } else if type == "key", let key = dict["key"] as? String {
                commands.onKeyAction?(key)
            }
        }
    }
}
#endif
