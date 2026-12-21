#if os(macOS)
import AppKit
import AppState
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import WebKit

extension ZeroKitRasterAsset {
    public var nsImage: NSImage {
        NSImage(cgImage: cgImage, size: pointSize)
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
