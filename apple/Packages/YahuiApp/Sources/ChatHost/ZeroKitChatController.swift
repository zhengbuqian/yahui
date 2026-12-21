#if os(macOS)
import AppKit
import AppState
import CoreGraphics
import DesignSystem
import Metal
import QuartzCore
import SwiftUI
import ZeroKitCore
import ZeroKitMac
import simd

/// Retains one `ZeroKitChatController` per `(model, machineId, paneId)` so scroll position,
/// expanded work runs, and Metal glyph atlas state survive Web <-> ZeroKit toggles and tab switches.
@MainActor public final class ZeroKitChatRegistry {
    public static let shared = ZeroKitChatRegistry()
    private var controllers: [String: ZeroKitChatController] = [:]

    private func key(_ machineId: String, _ paneId: String, _ model: AppModel) -> String {
        "\(UInt(bitPattern: ObjectIdentifier(model).hashValue))/\(machineId)/\(paneId)"
    }

    public func controller(machineId: String, paneId: String, model: AppModel) -> ZeroKitChatController {
        let k = key(machineId, paneId, model)
        if let existing = controllers[k], existing.model === model {
            return existing
        }
        if let local = model.pendingPane(machineId, paneId)?.id, local != paneId,
           let pending = controllers[key(machineId, local, model)], pending.model === model {
            controllers.removeValue(forKey: key(machineId, local, model))
            pending.handOver(to: paneId)
            controllers[k] = pending
            return pending
        }
        prune(model: model)
        let created = ZeroKitChatController(machineId: machineId, paneId: paneId, model: model)
        controllers[k] = created
        return created
    }

    public func existing(machineId: String, paneId: String, model: AppModel? = nil) -> ZeroKitChatController? {
        controllers.values.first { $0.machineId == machineId && $0.paneId == paneId && (model == nil || $0.model === model) }
    }

    public func prune(model: AppModel) {
        for (k, c) in controllers {
            let gone = c.model == nil || (c.model === model && !model.paneHasChatPage(c.machineId, c.paneId))
            if gone {
                c.detach()
                controllers.removeValue(forKey: k)
            }
        }
    }

    public func remove(model: AppModel) {
        for (k, c) in controllers where c.model === model || c.model == nil {
            c.detach()
            controllers.removeValue(forKey: k)
        }
    }
}

/// Hosts `ZeroKitCanvasView` inside a Yahui glass plate without letting `ZeroKitCanvasView.applyBehindWindowMode()`
/// overwrite `MainWindow.isOpaque` or `MainWindow.backgroundColor`.
@MainActor public final class ZeroKitChatContainerView: NSView {
    public let canvasView: ZeroKitCanvasView
    private var preservedWindowOpaque: Bool?
    private var preservedWindowBackground: NSColor?
    private var endProgrammaticResizeWorkItem: DispatchWorkItem?

    public init(controller: ZeroKitChatController) throws {
        let view = try ZeroKitCanvasView(frame: .zero)
        view.behindWindowMode = .transparentOverlay
        view.followSystemAppearance = false
        view.controller = controller
        self.canvasView = view
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func viewDidMoveToWindow() {
        if let w = window {
            let prevOpaque = w.isOpaque
            let prevBg = w.backgroundColor
            preservedWindowOpaque = prevOpaque
            preservedWindowBackground = prevBg
            if canvasView.superview !== self {
                canvasView.frame = bounds
                addSubview(canvasView)
            }
            super.viewDidMoveToWindow()
            restoreWindowBackdrop(w, opaque: prevOpaque, background: prevBg)
        } else {
            super.viewDidMoveToWindow()
        }
    }

    public override func layout() {
        super.layout()
        if canvasView.frame != bounds {
            if window != nil && !inLiveResize && canvasView.frame.size != bounds.size {
                canvasView.isProgrammaticLiveResize = true
                endProgrammaticResizeWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if !self.inLiveResize {
                        self.canvasView.isProgrammaticLiveResize = false
                    }
                }
                endProgrammaticResizeWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
            }
            canvasView.frame = bounds
        }
        if let w = window, let op = preservedWindowOpaque {
            restoreWindowBackdrop(w, opaque: op, background: preservedWindowBackground)
        }
    }

    private func restoreWindowBackdrop(_ w: NSWindow, opaque: Bool, background: NSColor?) {
        if w.isOpaque != opaque { w.isOpaque = opaque }
        if w.backgroundColor != background { w.backgroundColor = background }
        if canvasView.metalLayer.isOpaque { canvasView.metalLayer.isOpaque = false }
        if canvasView.metalLayer.backgroundColor != nil { canvasView.metalLayer.backgroundColor = nil }
    }
}

/// Direct-to-Metal `ZeroKitPageController` rendering Yahui's `ChatSession` timeline at up to 120 Hz
/// with `0 Hz` idle suspension, `0.0 pt` scroll-anchor stability, GFM Markdown, syntax highlighting,
/// GPU-textured images, LaTeX math, and Mermaid diagrams.
@MainActor public final class ZeroKitChatController: ZeroKitPageController {
    public let machineId: String
    public private(set) var paneId: String
    public weak var model: AppModel?

    public let timeline = ZeroKitChatTimeline()
    public private(set) var session: ChatSession?
    private var observerId: UUID?
    private var launchJSON: String?
    private var launchAgentName: String?

    public var theme: Theme = Theme.system(for: .dark)
    public var messageWidth: MessageWidth = .standard
    public var zoomPercent: Int = 100
    public var paneMenu: (@MainActor () -> [NSMenuItem])?
    public var onComposerEvent: ((ZeroKitChatTimeline.HeaderState, [OutboxEntryValue], ComposerState) -> Void)?
    public var onPresentMediaModal: (([ZeroKitMediaModalItem], Int) -> Void)?

    public weak var canvasView: ZeroKitCanvasView?
    public weak var composerTextView: NSTextView?
    public var isMediaModalOpen: Bool = false
    private var texturePool: TexturePool?

    // Scroll, layout & animations
    public var scroll = ScrollAxisState()
    public var isAutoFollow: Bool = true
    public private(set) var maxAnchorDriftPt: Float = 0
    private var lastScrollWasPrecise: Bool = true
    private var scrollbarHoldRemaining: Float = 0
    public private(set) var scrollbarAlpha: Float = 0

    // Horizontal scroll zones (tables, code blocks, display math)
    private var horizontalOffsets: [String: Float] = [:]
    private var horizontalMaxOffsets: [String: Float] = [:]

    private struct RowAnim {
        var measuredHeight: Float
        var animatedHeight: Float
        var alpha: Float
    }

    private struct RowMeasureKey: Hashable {
        let rowID: String
        let revision: String
        let widthInt: Int
        let zoomPercent: Int
        let isExpanded: Bool
        let isDark: Bool
        let mermaidToggleGen: UInt64
        let assetGen: UInt64
    }

    private struct TableCacheKey: Hashable {
        let blockKey: String
        let widthInt: Int
        let zoomPercent: Int
        let isDark: Bool
        let assetGen: UInt64
        let headerCount: Int
        let rowCount: Int
    }

    private struct TextBlockWrapKey: Hashable {
        let blockKey: String
        let widthInt: Int
        let zoomPercent: Int
        let isDark: Bool
        let assetGen: UInt64
    }

    private struct CachedTextBlock {
        let heightPt: Float
        let lines: [WrappedInlineLine]
    }

    private struct CodeBlockCacheKey: Hashable {
        let zoneId: String
        let lineCount: Int
        let firstHash: Int
        let lastHash: Int
        let totalChars: Int
        let zoomPercent: Int
    }

    private struct CachedCodeBlock {
        let highlighted: [[ZeroKitCodeHighlighter.Span]]
        let maxLineW: Float
    }

    private var rowAnimById: [String: RowAnim] = [:]
    private var animatingRowIds: Set<String> = []
    private var rowHeightCache: [RowMeasureKey: Float] = [:]
    private var userBubbleCache: [RowMeasureKey: UserBubbleLayout] = [:]
    private var tableLayoutCache: [TableCacheKey: TableLayout] = [:]
    private var textBlockWrapCache: [TextBlockWrapKey: CachedTextBlock] = [:]
    private var codeBlockCache: [CodeBlockCacheKey: CachedCodeBlock] = [:]
    private var entryMetaCache: [String: (revision: String, plain: String, timeLabel: String?)] = [:]
    private var cachedRows: [ZeroKitChatTimeline.DisplayRow] = []
    private var rowTopY: [Float] = []
    private var totalContentH: Float = 0
    private var lastLayoutWidth: Float = -1
    private var lastZoomPercent: Int = -1
    private var lastThemeID: String = ""
    private var lastTimelineRev: UInt64 = 0
    private var mermaidToggleGen: UInt64 = 0
    private var assetGeneration: UInt64 = 0
    private var pendingAssetNotifyWorkItem: DispatchWorkItem?
    private var deferredReflowWorkItem: DispatchWorkItem?
    private var pendingDeferredRowIds: Set<String> = []
    private var lastViewportPt: CGSize = CGSize(width: 480, height: 400)
    private var lastPaletteSnapshot: ResolvedColors?
    private var lastViewportH: Float = 400
    private var lastAtlas: GlyphAtlas?
    private var anchoredRowID: String?
    private var anchoredRowScreenY: Float = 0
    private var pulseTime: Float = 0
    public private(set) var lastSceneBuildMs: Double = 0

    // Selection & scrollbar
    public let textSelection = NativeTextSelection()
    private var selectableTextZones: [CGRect] = []
    public private(set) var selectableLineRectsByBlockID: [String: [CGRect]] = [:]
    private var isSelectingText = false
    private var isDraggingScrollbar = false
    private var scrollbarGrabOffsetY: CGFloat = 0
    private var lastScrollbarTrack: CGRect = .zero
    private var lastScrollbarThumb: CGRect = .zero
    private var blockPlainTextByIndex: [Int: String] = [:]

    // Interactive targets registered per frame
    private var actionLinks: [String: String] = [:]
    private var actionHerdr: [String: String] = [:]
    private var copyCodeBodies: [String: String] = [:]
    private var mermaidToggleKeys: [String: String] = [:]
    private var latexCopyBodies: [String: String] = [:]
    private var mediaAssetsByHitId: [String: ZeroKitRasterAsset] = [:]
    private var mediaHitIds: Set<String> = []
    private struct PendingMediaPress {
        let hitId: String
        let startPt: CGPoint
        var didDrag: Bool
    }
    private var pendingMediaPress: PendingMediaPress?
    private var messageCopyBodies: [String: (text: String, time: String?)] = [:]
    private var pendingRequestActions: [String: (requestId: String, optionId: String)] = [:]
    private var interactiveHitIds: Set<String> = []
    private var lastHoverID: String?
    private var copiedButtonID: String?
    private var copiedButtonUntil: CFTimeInterval = 0

    public init(machineId: String, paneId: String, model: AppModel?) {
        self.machineId = machineId
        self.paneId = paneId
        self.model = model
    }

    func handOver(to newPaneId: String) {
        self.paneId = newPaneId
    }

    public func attach(session newSession: ChatSession?, launchJSON: String?) {
        let launchChanged = self.launchJSON != launchJSON
        self.launchJSON = launchJSON
        if launchChanged {
            self.launchAgentName = Self.parseLaunchAgent(launchJSON)
            requestRender()
        }

        if newSession !== session {
            if let old = session, let oid = observerId {
                old.removeObserver(oid)
            }
            observerId = nil
            session = newSession
            rowAnimById.removeAll()
            animatingRowIds.removeAll()
            invalidateMeasureCaches()
            horizontalOffsets.removeAll()
            horizontalMaxOffsets.removeAll()
            textSelection.clear()
            isAutoFollow = true
            scroll.snapTo(0)
            if let s = newSession {
                observerId = s.addObserver { [weak self] push in
                    self?.applyPush(push)
                }
            } else {
                timeline.apply(.reset)
                notifyComposer()
                requestRender()
            }
        }
    }

    public func detach() {
        if let s = session, let oid = observerId {
            s.removeObserver(oid)
        }
        observerId = nil
        session = nil
        invalidateMeasureCaches()
    }

    public func applyPush(_ push: ChatPush) {
        let wasNearBottom = isAutoFollow || (scroll.maxOffset - scroll.offset <= 24)
        captureScrollAnchor()
        timeline.apply(push)
        if case .reset = push {
            rowAnimById.removeAll()
            animatingRowIds.removeAll()
            invalidateMeasureCaches()
            horizontalOffsets.removeAll()
            textSelection.clear()
            isAutoFollow = true
        } else if wasNearBottom {
            isAutoFollow = true
        }
        notifyComposer()
        requestRender(immediateWake: true)
    }

    private func invalidateMeasureCaches() {
        pendingAssetNotifyWorkItem?.cancel()
        pendingAssetNotifyWorkItem = nil
        deferredReflowWorkItem?.cancel()
        deferredReflowWorkItem = nil
        pendingDeferredRowIds.removeAll()
        rowHeightCache.removeAll()
        userBubbleCache.removeAll()
        tableLayoutCache.removeAll()
        textBlockWrapCache.removeAll()
        codeBlockCache.removeAll()
        entryMetaCache.removeAll()
    }

    public func snapToLatest() {
        isAutoFollow = true
        scroll.animateTo(scroll.maxOffset)
        requestRender(immediateWake: true)
    }

    public func focusComposer() {
        guard !isMediaModalOpen, let tv = composerTextView, let w = tv.window else { return }
        if w.firstResponder !== tv {
            w.makeFirstResponder(tv)
        }
    }

    /// Focuses the composer when activating this pane from elsewhere without stealing
    /// active focus from inside the composer, transcript canvas, or split WebView.
    public func restoreFocusIfOutsidePane() {
        guard !isMediaModalOpen, let tv = composerTextView, let w = tv.window else { return }
        if let fr = w.firstResponder as? NSView {
            if fr === tv || fr.isDescendant(of: tv) || (canvasView != nil && (fr === canvasView || fr.isDescendant(of: canvasView!))) {
                return
            }
            if let web = ChatViewRegistry.shared.existing(machineId: machineId, paneId: paneId, model: model)?.webView,
               fr === web || fr.isDescendant(of: web) {
                return
            }
        }
        w.makeFirstResponder(tv)
    }

    private func flashScrollbar() {
        scrollbarHoldRemaining = 0.55
    }

    private func registerSelectableLine(_ line: SelectableLine, addsIBeamZone: Bool = true) {
        textSelection.register(line)
        selectableLineRectsByBlockID[line.blockID, default: []].append(line.rectPt)
        if addsIBeamZone {
            selectableTextZones.append(line.rectPt.insetBy(dx: -4, dy: -4))
        }
    }

    private func notifyComposer() {
        onComposerEvent?(timeline.header, timeline.outbox, timeline.composer)
    }

    public func requestRender(immediateWake: Bool = false) {
        canvasView?.requestRender(immediateWake: immediateWake)
    }

    private func resolveTexturePool() -> TexturePool? {
        if let existing = texturePool { return existing }
        guard let comp = canvasView?.compositor else { return nil }
        let pool = TexturePool(device: comp.device, commandQueue: comp.commandQueue, maxBudgetMB: 128)
        texturePool = pool
        return pool
    }

    private func texture(forKey key: String, asset: ZeroKitRasterAsset) -> MTLTexture? {
        guard let pool = resolveTexturePool() else { return nil }
        if let existing = pool.texture(forKey: key) { return existing }
        return pool.uploadCGImage(asset.cgImage, forKey: key, generateMipmaps: true)
    }

    private static func parseLaunchAgent(_ raw: String?) -> String? {
        guard let raw, let d = raw.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        return (obj["name"] as? String) ?? (obj["agent"] as? String)
    }

    // MARK: - ZeroKitPageController

    public func step(dt: Float, viewportPt: CGSize, now: CFTimeInterval) -> Bool {
        var active = false
        if scroll.step(dt: dt) {
            active = true
            clampScrollOverscroll()
            checkLoadEarlier()
            if !isAutoFollow && scroll.maxOffset > 0 && scroll.velocity > 0 && scroll.offset >= scroll.maxOffset - 4.0 {
                isAutoFollow = true
                anchoredRowID = nil
            }
        } else {
            clampScrollOverscroll()
        }

        if scrollbarHoldRemaining > 0 {
            scrollbarHoldRemaining = max(0, scrollbarHoldRemaining - max(0, dt))
        }
        let wantScrollbar: Float = (isDraggingScrollbar || scrollbarHoldRemaining > 0) && scroll.maxOffset > 2 ? 1.0 : 0.0
        if scrollbarHoldRemaining > 0 {
            active = true
        }
        if abs(scrollbarAlpha - wantScrollbar) > 0.008 {
            let rate: Float = wantScrollbar > scrollbarAlpha ? 24.0 : 6.5
            let k = 1.0 - expf(-max(0.001, dt) * rate)
            scrollbarAlpha += (wantScrollbar - scrollbarAlpha) * k
            if abs(scrollbarAlpha - wantScrollbar) <= 0.008 {
                scrollbarAlpha = wantScrollbar
            } else {
                active = true
            }
        } else {
            scrollbarAlpha = wantScrollbar
        }

        if !animatingRowIds.isEmpty {
            let heightK = 1.0 - expf(-max(0.001, dt) * 18.0)
            let alphaK = 1.0 - expf(-max(0.001, dt) * 14.0)
            var heightMoved = false
            var alphaMoved = false
            for id in Array(animatingRowIds) {
                guard var st = rowAnimById[id] else {
                    animatingRowIds.remove(id)
                    continue
                }
                let targetH = st.measuredHeight
                if st.animatedHeight < 0 {
                    st.animatedHeight = targetH
                    st.alpha = 1.0
                    rowAnimById[id] = st
                    animatingRowIds.remove(id)
                    heightMoved = true
                    continue
                }
                let diff = targetH - st.animatedHeight
                if abs(diff) > 0.3 {
                    st.animatedHeight += diff * heightK
                    heightMoved = true
                } else if st.animatedHeight != targetH {
                    st.animatedHeight = targetH
                    heightMoved = true
                }
                if st.alpha < 0.995 {
                    st.alpha += (1.0 - st.alpha) * alphaK
                    alphaMoved = true
                } else if st.alpha != 1.0 {
                    st.alpha = 1.0
                    alphaMoved = true
                }
                rowAnimById[id] = st
                if st.animatedHeight == targetH && st.alpha >= 1.0 {
                    animatingRowIds.remove(id)
                }
            }

            if heightMoved && lastLayoutWidth > 60 {
                updateAnimatedLayout(viewportPt: viewportPt)
                active = true
            } else if alphaMoved {
                active = true
            }
        }
        if isAutoFollow && abs(scroll.maxOffset - scroll.offset) > 0.4 {
            let k = 1.0 - expf(-max(0.001, dt) * 16.0)
            let next = scroll.offset + (scroll.maxOffset - scroll.offset) * k
            scroll.snapTo(abs(scroll.maxOffset - next) < 0.4 ? scroll.maxOffset : next)
            active = true
        }

        if !timeline.header.isWorking && !timeline.isLoadingEarlier {
            let hasLiveItem = cachedRows.contains { row in
                switch row.entry.kind {
                case .toolCall(_, _, let state, _, _, _, _, _, _, _, _, _):
                    return state == "running" || state == "preparing"
                case .assistantMessage(_, _, let streaming, _):
                    return streaming
                case .reasoning(_, _, _, _, let streaming, _):
                    return streaming
                default:
                    return false
                }
            }
            if hasLiveItem {
                pulseTime += dt
                active = true
            }
        } else {
            pulseTime += dt
            active = true
        }

        if copiedButtonID != nil {
            if now >= copiedButtonUntil {
                copiedButtonID = nil
                active = true
            } else {
                active = true
            }
        }

        return active
    }

    public func buildScene(
        ctx: RenderContext,
        viewportPt: CGSize,
        scale: Float,
        isLightMode: Bool,
        hoveredID: String?,
        focusedID: String?,
        pointerPt: CGPoint?
    ) {
        let buildStart = CACurrentMediaTime()
        lastAtlas = ctx.atlas
        lastViewportPt = viewportPt
        lastViewportH = max(40, Float(viewportPt.height))
        textSelection.beginFrame()
        selectableTextZones.removeAll(keepingCapacity: true)
        selectableLineRectsByBlockID.removeAll(keepingCapacity: true)
        actionLinks.removeAll(keepingCapacity: true)
        actionHerdr.removeAll(keepingCapacity: true)
        copyCodeBodies.removeAll(keepingCapacity: true)
        mermaidToggleKeys.removeAll(keepingCapacity: true)
        latexCopyBodies.removeAll(keepingCapacity: true)
        mediaAssetsByHitId.removeAll(keepingCapacity: true)
        mediaHitIds.removeAll(keepingCapacity: true)
        messageCopyBodies.removeAll(keepingCapacity: true)
        pendingRequestActions.removeAll(keepingCapacity: true)
        interactiveHitIds.removeAll(keepingCapacity: true)
        blockPlainTextByIndex.removeAll(keepingCapacity: true)
        horizontalMaxOffsets.removeAll(keepingCapacity: true)

        ctx.withLockedModernChrome {
            ctx.setBackdropAlpha(0.0)
            let vpRect = CGRect(origin: .zero, size: viewportPt)
            let colRect = columnRect(in: vpRect)
            let layoutWidth = Float(colRect.width)
            let palette = ResolvedColors(theme: theme, isLight: theme.appearance == .light)
            lastPaletteSnapshot = palette
            let zoom = Float(max(70, min(200, zoomPercent))) / 100.0

            recomputeLayoutIfNeeded(widthPt: layoutWidth, viewportPt: viewportPt, palette: palette, atlas: ctx.atlas)

            let clip = vpRect
            if cachedRows.isEmpty && timeline.outbox.isEmpty && timeline.header.requests.isEmpty {
                drawEmptyState(ctx: ctx, colRect: colRect, palette: palette, zoom: zoom, clip: clip)
            } else {
                drawTimeline(
                    ctx: ctx,
                    vpRect: vpRect,
                    colRect: colRect,
                    palette: palette,
                    zoom: zoom,
                    hoveredID: hoveredID
                )
            }

            drawTopStatusBadge(ctx: ctx, vpRect: vpRect, palette: palette)
            drawLatestPillIfNeeded(ctx: ctx, vpRect: vpRect, palette: palette, hoveredID: hoveredID)
            drawScrollbarIfNeeded(ctx: ctx, vpRect: vpRect, palette: palette)
        }
        lastSceneBuildMs = (CACurrentMediaTime() - buildStart) * 1000.0
    }

    // MARK: - Pointer, Scroll & Actions

    public func handleAction(id: String, pointPt: CGPoint, modifiers: KeyModifiers, clickCount: Int) {
        if id == "latest-pill" {
            snapToLatest()
            return
        }
        if id == "load-earlier" {
            session?.loadEarlier()
            requestRender(immediateWake: true)
            return
        }
        if let url = actionLinks[id] {
            openLink(url)
            return
        }
        if let addr = actionHerdr[id] {
            model?.openHerdrAddress(addr, machineId: machineId, paneId: paneId)
            return
        }
        if let code = copyCodeBodies[id] {
            NSPasteboard.yahui.clearContents()
            NSPasteboard.yahui.setString(code, forType: .string)
            copiedButtonID = id
            copiedButtonUntil = CACurrentMediaTime() + 1.2
            requestRender(immediateWake: true)
            return
        }
        if let mmdKey = mermaidToggleKeys[id] {
            captureScrollAnchor()
            mermaidToggleGen &+= 1
            timeline.toggleMermaidSource(mmdKey)
            requestRender(immediateWake: true)
            return
        }
        if id.hasPrefix("user-more:") {
            let itemId = String(id.dropFirst("user-more:".count))
            captureScrollAnchor()
            _ = timeline.toggleItemExpanded(itemId)
            requestRender(immediateWake: true)
            return
        }
        if mediaHitIds.contains(id) {
            openMediaModal(hitId: id)
            return
        }
        if let req = pendingRequestActions[id] {
            Task { @MainActor [weak self] in
                _ = await self?.session?.answer(requestId: req.requestId, optionId: req.optionId)
            }
            return
        }
        if id.hasPrefix("work:") {
            let workId = String(id.dropFirst("work:".count))
            captureScrollAnchor()
            let nowExpanded = timeline.toggleWorkExpanded(workId)
            if nowExpanded {
                timeline.setLoading(workId, loading: true)
                Task { @MainActor [weak self] in
                    _ = await self?.session?.loadItems(ids: [], runs: [workId], head: true, since: nil)
                    self?.timeline.setLoading(workId, loading: false)
                    self?.requestRender(immediateWake: true)
                }
            }
            requestRender(immediateWake: true)
            return
        }
        if id.hasPrefix("tool:") || id.hasPrefix("reason:") {
            let itemId = id.hasPrefix("tool:") ? String(id.dropFirst("tool:".count)) : String(id.dropFirst("reason:".count))
            captureScrollAnchor()
            let nowExpanded = timeline.toggleItemExpanded(itemId)
            if nowExpanded, let entry = timeline.itemsById[itemId], isHeadItem(entry) {
                timeline.setLoading(itemId, loading: true)
                Task { @MainActor [weak self] in
                    _ = await self?.session?.loadItems(ids: [itemId], runs: [], head: false, since: nil)
                    self?.timeline.setLoading(itemId, loading: false)
                    self?.requestRender(immediateWake: true)
                }
            }
            requestRender(immediateWake: true)
            return
        }
    }

    private func isHeadItem(_ entry: ZeroKitChatTimeline.Entry) -> Bool {
        switch entry.kind {
        case .toolCall(_, _, _, _, _, _, _, _, _, _, _, let head): return head
        case .reasoning(_, _, _, _, _, let head): return head
        default: return false
        }
    }

    private func openLink(_ raw: String) {
        guard let model else { return }
        let pane = model.catalog.catalog(machineId)?.pane(paneId)
        let source = LinkSource(machineId: machineId, workspaceId: pane?.workspaceId,
                                terminalId: pane?.terminalId, conversationId: session?.conversationId)
        Task { @MainActor in
            await model.openLink(raw, from: source)
        }
    }

    public func handlePointerDown(pointPt: CGPoint, clickCount: Int, modifiers: KeyModifiers) -> Bool {
        if lastScrollbarThumb.height > 1 && lastScrollbarThumb.insetBy(dx: -5, dy: -4).contains(pointPt) {
            isDraggingScrollbar = true
            scrollbarGrabOffsetY = pointPt.y - lastScrollbarThumb.minY
            isAutoFollow = false
            flashScrollbar()
            return true
        }
        if lastScrollbarTrack.height > 1 && lastScrollbarTrack.insetBy(dx: -4, dy: 0).contains(pointPt) {
            let ratio = max(0, min(1, Float((pointPt.y - lastScrollbarTrack.minY) / max(1, lastScrollbarTrack.height))))
            isAutoFollow = false
            flashScrollbar()
            scroll.animateTo(ratio * scroll.maxOffset)
            requestRender(immediateWake: true)
            return true
        }

        if let hit = canvasView?.lastScene?.hitTest(pointPt: pointPt) {
            if mediaHitIds.contains(hit.id), clickCount == 1 {
                pendingMediaPress = PendingMediaPress(hitId: hit.id, startPt: pointPt, didDrag: false)
                return true
            }
            if interactiveHitIds.contains(hit.id) {
                return false
            }
        }

        guard let atlas = lastAtlas else {
            textSelection.clear()
            return false
        }
        if clickCount >= 2, textSelection.selectWord(at: pointPt, atlas: atlas) != nil {
            isSelectingText = false
            requestRender()
            return true
        }
        if textSelection.beginDrag(at: pointPt, atlas: atlas) {
            isSelectingText = true
            requestRender()
            return true
        }
        textSelection.clear()
        requestRender()
        return false
    }

    public func handlePointerDrag(pointPt: CGPoint) {
        if var p = pendingMediaPress {
            if hypot(pointPt.x - p.startPt.x, pointPt.y - p.startPt.y) > 5.0 {
                p.didDrag = true
                pendingMediaPress = p
            }
            return
        }
        if isDraggingScrollbar {
            let travel = max(1, Float(lastScrollbarTrack.height - lastScrollbarThumb.height))
            let newThumbY = Float(pointPt.y - scrollbarGrabOffsetY - lastScrollbarTrack.minY)
            let frac = max(0, min(1, newThumbY / travel))
            isAutoFollow = (frac >= 0.995)
            flashScrollbar()
            scroll.snapTo(frac * scroll.maxOffset)
            captureScrollAnchor()
            checkLoadEarlier()
            requestRender(immediateWake: true)
            return
        }
        if isSelectingText, let atlas = lastAtlas {
            textSelection.updateDrag(at: pointPt, atlas: atlas)
            requestRender()
        }
    }

    public func handlePointerUp(pointPt: CGPoint) {
        if let p = pendingMediaPress {
            pendingMediaPress = nil
            if !p.didDrag {
                openMediaModal(hitId: p.hitId)
            }
            requestRender(immediateWake: true)
            return
        }
        isDraggingScrollbar = false
        if isSelectingText {
            isSelectingText = false
            textSelection.endDrag()
            requestRender()
        }
    }

    public func handleHover(id: String?, pointerPt: CGPoint?) {
        if id != lastHoverID {
            lastHoverID = id
            requestRender()
        }
    }

    public func horizontalScrollOffset(for zoneID: String) -> Float {
        horizontalOffsets[zoneID] ?? 0
    }

    private func clampScrollOverscroll() {
        if !lastScrollWasPrecise {
            scroll.velocity = max(-2200, min(2200, scroll.velocity))
            if scroll.offset <= 0 {
                scroll.offset = 0
                if scroll.velocity < 0 { scroll.velocity = 0 }
            }
            if scroll.offset >= scroll.maxOffset {
                scroll.offset = scroll.maxOffset
                if scroll.velocity > 0 { scroll.velocity = 0 }
            }
        } else {
            let maxElastic: Float = 44
            if scroll.offset < -maxElastic {
                scroll.offset = -maxElastic
                if scroll.velocity < 0 { scroll.velocity = 0 }
            } else if scroll.offset > scroll.maxOffset + maxElastic {
                scroll.offset = scroll.maxOffset + maxElastic
                if scroll.velocity > 0 { scroll.velocity = 0 }
            }
        }
    }

    public func handleVerticalScroll(deltaY: Float, isPrecise: Bool, began: Bool, ended: Bool, viewportPt: CGSize) {
        lastScrollWasPrecise = isPrecise
        let prevOffset = scroll.offset
        scroll.applyDelta(deltaY, isPreciseTrackpad: isPrecise, isGestureBegan: began, isGestureEnded: ended)
        clampScrollOverscroll()
        if !isPrecise || abs(deltaY) > 0.1 || began {
            flashScrollbar()
        }
        let movedUp = deltaY < -0.05 || scroll.offset < prevOffset - 0.05
        if movedUp {
            isAutoFollow = false
        } else if deltaY > 0.05 && scroll.offset >= scroll.maxOffset - 8.0 && scroll.maxOffset > 0 {
            isAutoFollow = true
        }
        captureScrollAnchor()
        checkLoadEarlier()
        requestRender(immediateWake: true)
    }

    public func handleHorizontalScroll(
        zoneID: String,
        deltaX: Float,
        isPrecise: Bool,
        began: Bool,
        ended: Bool,
        isMomentum: Bool,
        cancelled: Bool,
        viewportPt: CGSize
    ) {
        guard !cancelled else { return }
        let maxX = horizontalMaxOffsets[zoneID] ?? 0
        guard maxX > 1 else { return }
        let cur = horizontalOffsets[zoneID] ?? 0
        let next = max(0, min(maxX, cur + deltaX))
        if abs(next - cur) > 0.1 {
            horizontalOffsets[zoneID] = next
            requestRender(immediateWake: true)
        }
    }

    private func checkLoadEarlier() {
        if timeline.header.hasMore && !timeline.isLoadingEarlier && scroll.offset < 220 {
            session?.loadEarlier()
        }
    }

    public func preferredCursor(for hoveredID: String?, pointPt: CGPoint) -> NSCursor? {
        if isDraggingScrollbar { return .arrow }
        if isSelectingText { return .iBeam }
        if let hoveredID, interactiveHitIds.contains(hoveredID) {
            return .pointingHand
        }
        if selectableTextZones.contains(where: { $0.contains(pointPt) }) {
            return .iBeam
        }
        return .arrow
    }

    private func collectMediaModalItems() -> [ZeroKitMediaModalItem] {
        var items: [ZeroKitMediaModalItem] = []
        let isDark = theme.appearance != .light
        for row in cachedRows {
            let entry = row.entry
            switch entry.kind {
            case .userMessage(let blocks, _, _, _), .assistantMessage(let blocks, _, _, _):
                for (bIdx, b) in blocks.enumerated() {
                    switch b {
                    case .image(let source, let alt):
                        if case .remoteURL = source { continue }
                        if case .ready(let asset) = ZeroKitImageStore.shared.state(
                            for: source, machineId: machineId, paneId: paneId, session: session, model: model, onReady: {}
                        ) {
                            let id = "img:\(entry.id):\(bIdx)"
                            items.append(.image(id: id, asset: asset, title: alt.isEmpty ? asset.suggestedName : alt))
                        }
                    case .mermaid(let source):
                        let mmdState = ZeroKitRichBlockRasterizer.shared.mermaidState(
                            source: source, isDark: isDark, maxWidthPt: max(200, lastLayoutWidth - 24), onReady: {}
                        )
                        var preview: ZeroKitRasterAsset?
                        if case .ready(let asset) = mmdState {
                            preview = asset
                        }
                        let id = "mmd-zoom:\(entry.id):\(bIdx)"
                        items.append(.mermaid(id: id, source: source, previewAsset: preview, isDark: isDark, title: "Mermaid Diagram"))
                    default:
                        break
                    }
                }
            case .toolCall(_, _, _, _, _, _, _, _, let images, _, _, _):
                guard row.isExpanded else { continue }
                for (imgIdx, source) in images.enumerated() {
                    if case .remoteURL = source { continue }
                    if case .ready(let asset) = ZeroKitImageStore.shared.state(
                        for: source, machineId: machineId, paneId: paneId, session: session, model: model, onReady: {}
                    ) {
                        let id = "tool-img:\(entry.id):\(imgIdx)"
                        items.append(.image(id: id, asset: asset, title: asset.suggestedName))
                    }
                }
            default:
                break
            }
        }
        return items
    }

    public func openMediaModal(hitId: String) {
        let items = collectMediaModalItems()
        guard !items.isEmpty else { return }
        let idx = items.firstIndex(where: { $0.id == hitId }) ?? 0
        onPresentMediaModal?(items, idx)
    }

    public func canCopyReadOnlySelection() -> Bool {
        textSelection.hasSelection
    }

    @discardableResult
    public func copyReadOnlySelection() -> Bool {
        guard textSelection.hasSelection else { return false }
        let txt = textSelection.selectedText { [weak self] idx in
            self?.blockPlainTextByIndex[idx] ?? ""
        }
        guard !txt.isEmpty else { return false }
        NSPasteboard.yahui.clearContents()
        NSPasteboard.yahui.setString(txt, forType: .string)
        return true
    }

    public func contextMenu(at pointPt: CGPoint, hit: HitRegion?, defaultMenu: NSMenu?) -> NSMenu? {
        let menu = NSMenu(title: "Chat")
        if textSelection.hasSelection {
            let copySel = NSMenuItem(title: "Copy", action: #selector(ZeroKitCanvasView.copy(_:)), keyEquivalent: "")
            copySel.target = canvasView
            menu.addItem(copySel)
        }
        if let hit, let asset = mediaAssetsByHitId[hit.id] {
            let copyImg = NSMenuItem(title: "Copy Image", action: #selector(ZeroKitChatMenuTarget.copyImage(_:)), keyEquivalent: "")
            copyImg.target = menuTarget
            copyImg.representedObject = asset
            menu.addItem(copyImg)

            let saveImg = NSMenuItem(title: "Save Image As…", action: #selector(ZeroKitChatMenuTarget.saveImage(_:)), keyEquivalent: "")
            saveImg.target = menuTarget
            saveImg.representedObject = asset
            menu.addItem(saveImg)

            if model?.isThisMac(machineId) == true, let p = asset.localPath, p.hasPrefix("/") {
                let reveal = NSMenuItem(title: "Show in Finder", action: #selector(ZeroKitChatMenuTarget.revealFile(_:)), keyEquivalent: "")
                reveal.target = menuTarget
                reveal.representedObject = p
                menu.addItem(reveal)
            }
        }
        if let hit, let tex = latexCopyBodies[hit.id] {
            let copyTex = NSMenuItem(title: "Copy LaTeX", action: #selector(ZeroKitChatMenuTarget.copyMessage(_:)), keyEquivalent: "")
            copyTex.target = menuTarget
            copyTex.representedObject = tex
            menu.addItem(copyTex)
        }
        if let hit, let msg = messageCopyBodies[hit.id] {
            if let time = msg.time {
                let timeItem = NSMenuItem(title: time, action: nil, keyEquivalent: "")
                timeItem.isEnabled = false
                menu.addItem(timeItem)
                menu.addItem(.separator())
            }
            let copyMsg = NSMenuItem(title: textSelection.hasSelection ? "Copy Message" : "Copy",
                                     action: #selector(ZeroKitChatMenuTarget.copyMessage(_:)), keyEquivalent: "")
            copyMsg.target = menuTarget
            copyMsg.representedObject = msg.text
            menu.addItem(copyMsg)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let switchItem = NSMenuItem(title: "Switch to Web Chat",
                                    action: #selector(ZeroKitChatMenuTarget.switchToWeb(_:)), keyEquivalent: "")
        switchItem.target = menuTarget
        menu.addItem(switchItem)

        let compareTitle = (model?.chatRenderer(machineId, paneId) == .split) ? "Exit Side-by-Side Compare" : "Compare Web & ZeroKit Side by Side"
        let compareItem = NSMenuItem(title: compareTitle,
                                     action: #selector(ZeroKitChatMenuTarget.toggleSplitCompare(_:)), keyEquivalent: "")
        compareItem.target = menuTarget
        menu.addItem(compareItem)

        if let paneItems = paneMenu?(), !paneItems.isEmpty {
            menu.addItem(.separator())
            for item in paneItems { menu.addItem(item) }
        }
        return menu
    }

    private lazy var menuTarget = ZeroKitChatMenuTarget(controller: self)

    // MARK: - Layout & Scroll Anchor

    private func columnRect(in vpRect: CGRect) -> CGRect {
        let gutter = DesignTokens.Spacing.chatContentGutter
        let maxW = ChatColumn.maxWidth(messageWidth) ?? vpRect.width
        let targetW = min(vpRect.width, maxW)
        let innerW = max(180, targetW - 2 * gutter)
        let x = vpRect.minX + (vpRect.width - innerW) * 0.5
        return CGRect(x: x, y: vpRect.minY, width: innerW, height: vpRect.height)
    }

    public func captureScrollAnchor() {
        guard !isAutoFollow, !cachedRows.isEmpty, rowTopY.count == cachedRows.count else {
            anchoredRowID = nil
            return
        }
        let cur = scroll.offset
        for (i, row) in cachedRows.enumerated() {
            let top = rowTopY[i]
            let h = max(0, rowAnimById[row.id]?.animatedHeight ?? 40)
            if top + h >= cur + 4 {
                anchoredRowID = row.id
                anchoredRowScreenY = top - cur
                return
            }
        }
    }

    private func rowCacheKey(for row: ZeroKitChatTimeline.DisplayRow, widthInt: Int, isDark: Bool) -> RowMeasureKey {
        RowMeasureKey(
            rowID: row.id,
            revision: row.entry.revision,
            widthInt: widthInt,
            zoomPercent: zoomPercent,
            isExpanded: row.isExpanded,
            isDark: isDark,
            mermaidToggleGen: mermaidToggleGen,
            assetGen: assetGeneration
        )
    }

    private func isCheapFixedHeightRow(_ row: ZeroKitChatTimeline.DisplayRow) -> Bool {
        switch row.entry.kind {
        case .workRun, .statusEvent:
            return true
        case .toolCall, .reasoning:
            return !row.isExpanded
        case .userMessage, .assistantMessage:
            return false
        }
    }

    private func approximateCenterRowIndex(in rows: [ZeroKitChatTimeline.DisplayRow], anchorID: String?) -> Int {
        guard !rows.isEmpty else { return 0 }
        if isAutoFollow { return rows.count - 1 }
        if let anchorID, let idx = rows.firstIndex(where: { $0.id == anchorID }) {
            return idx
        }
        guard !rowTopY.isEmpty else { return rows.count - 1 }
        let targetY = scroll.offset + lastViewportH * 0.5
        var lo = 0
        var hi = min(rowTopY.count, rows.count) - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if rowTopY[mid] < targetY {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return max(0, min(rows.count - 1, lo))
    }

    private func shiftScrollPreservingMomentum(to desired: Float) {
        scroll.offset = max(0, min(scroll.maxOffset, desired))
    }

    private func recomputeLayoutIfNeeded(widthPt: Float, viewportPt: CGSize, palette: ResolvedColors, atlas: GlyphAtlas?) {
        let widthInt = max(180, Int(widthPt.rounded()))
        let quantizedW = Float(widthInt)
        let widthChanged = quantizedW != lastLayoutWidth
        let styleChanged = zoomPercent != lastZoomPercent || theme.id != lastThemeID
        let timelineChanged = timeline.revisionCounter != lastTimelineRev
        let needsMeasure = widthChanged || styleChanged || timelineChanged

        if needsMeasure {
            let prevWidth = lastLayoutWidth
            lastLayoutWidth = quantizedW
            lastZoomPercent = zoomPercent
            lastThemeID = theme.id
            lastTimelineRev = timeline.revisionCounter

            if rowHeightCache.count > 3000 { rowHeightCache.removeAll(keepingCapacity: true) }
            if userBubbleCache.count > 1000 { userBubbleCache.removeAll(keepingCapacity: true) }
            if tableLayoutCache.count > 600 { tableLayoutCache.removeAll(keepingCapacity: true) }
            if textBlockWrapCache.count > 4000 { textBlockWrapCache.removeAll(keepingCapacity: true) }
            if codeBlockCache.count > 600 { codeBlockCache.removeAll(keepingCapacity: true) }
            if entryMetaCache.count > 1000 { entryMetaCache.removeAll(keepingCapacity: true) }

            let oldAnchorID = anchoredRowID
            let oldAnchorIdx = oldAnchorID.flatMap { aid in cachedRows.firstIndex(where: { $0.id == aid }) }
            let oldScreenY = oldAnchorIdx.flatMap { idx in idx < rowTopY.count ? (rowTopY[idx] - scroll.offset) : nil }

            let previousRowCount = cachedRows.count
            let nextRows = timeline.visibleRows()
            let addedCount = max(0, nextRows.count - previousRowCount)
            let isBulkBatch = previousRowCount == 0 || addedCount > 8
            let zoom = Float(max(70, min(200, zoomPercent))) / 100.0
            let isDark = !palette.isLight
            let snapExistingHeights = widthChanged || styleChanged

            // During active resize/zoom/theme change or bulk history load (e.g. loadEarlier) on large timelines,
            // measure the viewport priority window + O(1) collapsed rows immediately, and defer offscreen work.
            let centerIdx = approximateCenterRowIndex(in: nextRows, anchorID: oldAnchorID)
            let deferOffscreen = (snapExistingHeights || isBulkBatch) && nextRows.count > 22
            let priorityLo = deferOffscreen ? max(0, centerIdx - 9) : 0
            let priorityHi = deferOffscreen ? min(max(0, nextRows.count - 1), centerIdx + 9) : max(0, nextRows.count - 1)

            cachedRows = nextRows
            var nextAnims: [String: RowAnim] = [:]
            nextAnims.reserveCapacity(nextRows.count)
            var nextPendingIds: Set<String> = []
            var nextAnimatingIds: Set<String> = []

            for (i, row) in nextRows.enumerated() {
                let key = rowCacheKey(for: row, widthInt: widthInt, isDark: isDark)
                let measured: Float
                if let cachedH = rowHeightCache[key] {
                    measured = cachedH
                } else if !deferOffscreen || (i >= priorityLo && i <= priorityHi) || isCheapFixedHeightRow(row) {
                    let h = measureRowHeight(row, widthPt: quantizedW, zoom: zoom, palette: palette, atlas: atlas)
                    rowHeightCache[key] = h
                    measured = h
                } else {
                    let prevH = rowAnimById[row.id]?.measuredHeight ?? 48
                    let ratio = (prevWidth > 60 && quantizedW > 60) ? (prevWidth / quantizedW) : 1.0
                    measured = max(26, min(6000, prevH * ratio))
                    nextPendingIds.insert(row.id)
                }

                if let prev = rowAnimById[row.id] {
                    let animH = snapExistingHeights ? measured : prev.animatedHeight
                    let alphaVal: Float = (snapExistingHeights || isBulkBatch) ? 1.0 : prev.alpha
                    nextAnims[row.id] = RowAnim(measuredHeight: measured, animatedHeight: animH, alpha: alphaVal)
                    if abs(animH - measured) > 0.3 || alphaVal < 0.995 {
                        nextAnimatingIds.insert(row.id)
                    }
                } else {
                    let initialAlpha: Float = (snapExistingHeights || isBulkBatch) ? 1.0 : 0.15
                    nextAnims[row.id] = RowAnim(measuredHeight: measured, animatedHeight: measured, alpha: initialAlpha)
                    if initialAlpha < 0.995 {
                        nextAnimatingIds.insert(row.id)
                    }
                }
            }
            rowAnimById = nextAnims
            animatingRowIds = nextAnimatingIds
            pendingDeferredRowIds = nextPendingIds
            if !nextPendingIds.isEmpty {
                scheduleDeferredReflow()
            } else {
                deferredReflowWorkItem?.cancel()
                deferredReflowWorkItem = nil
            }
            layoutRowOffsets(viewportPt: viewportPt)

            if isAutoFollow {
                scroll.snapTo(scroll.maxOffset)
            } else if let aid = oldAnchorID, let prevY = oldScreenY,
                      let newIdx = cachedRows.firstIndex(where: { $0.id == aid }) {
                let desired = max(0, min(scroll.maxOffset, rowTopY[newIdx] - prevY))
                shiftScrollPreservingMomentum(to: desired)
                let drift = abs((rowTopY[newIdx] - scroll.offset) - prevY)
                maxAnchorDriftPt = max(maxAnchorDriftPt, drift)
            }
        } else {
            layoutRowOffsets(viewportPt: viewportPt)
        }
    }

    private func scheduleDeferredReflow() {
        deferredReflowWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.completeDeferredReflow()
        }
        deferredReflowWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    private func completeDeferredReflow() {
        deferredReflowWorkItem = nil
        guard !pendingDeferredRowIds.isEmpty,
              let palette = lastPaletteSnapshot,
              lastLayoutWidth > 60 else { return }

        let atlas = lastAtlas
        let widthInt = max(180, Int(lastLayoutWidth.rounded()))
        let quantizedW = Float(widthInt)
        let zoom = Float(max(70, min(200, zoomPercent))) / 100.0
        let isDark = !palette.isLight

        captureScrollAnchor()
        let oldAnchorID = anchoredRowID
        let oldAnchorIdx = oldAnchorID.flatMap { aid in cachedRows.firstIndex(where: { $0.id == aid }) }
        let oldScreenY = oldAnchorIdx.flatMap { idx in idx < rowTopY.count ? (rowTopY[idx] - scroll.offset) : nil }

        var anyChanged = false
        for row in cachedRows where pendingDeferredRowIds.contains(row.id) {
            let key = rowCacheKey(for: row, widthInt: widthInt, isDark: isDark)
            let exactH: Float
            if let cachedH = rowHeightCache[key] {
                exactH = cachedH
            } else {
                let h = measureRowHeight(row, widthPt: quantizedW, zoom: zoom, palette: palette, atlas: atlas)
                rowHeightCache[key] = h
                exactH = h
            }
            if let prev = rowAnimById[row.id], abs(prev.measuredHeight - exactH) > 0.5 || abs(prev.animatedHeight - exactH) > 0.5 {
                rowAnimById[row.id] = RowAnim(measuredHeight: exactH, animatedHeight: exactH, alpha: 1.0)
                anyChanged = true
            }
        }
        pendingDeferredRowIds.removeAll()

        if anyChanged {
            layoutRowOffsets(viewportPt: lastViewportPt)
            if isAutoFollow {
                scroll.snapTo(scroll.maxOffset)
            } else if let aid = oldAnchorID, let prevY = oldScreenY,
                      let newIdx = cachedRows.firstIndex(where: { $0.id == aid }) {
                let desired = max(0, min(scroll.maxOffset, rowTopY[newIdx] - prevY))
                shiftScrollPreservingMomentum(to: desired)
            }
            requestRender(immediateWake: true)
        }
    }

    private func updateAnimatedLayout(viewportPt: CGSize) {
        let oldAnchorID = anchoredRowID
        let oldAnchorIdx = oldAnchorID.flatMap { aid in cachedRows.firstIndex(where: { $0.id == aid }) }
        let oldScreenY = oldAnchorIdx.flatMap { idx in idx < rowTopY.count ? (rowTopY[idx] - scroll.offset) : nil }

        layoutRowOffsets(viewportPt: viewportPt)
        if isAutoFollow {
            scroll.snapTo(scroll.maxOffset)
        } else if let idx = oldAnchorIdx, let prevY = oldScreenY {
            let desired = max(0, min(scroll.maxOffset, rowTopY[idx] - prevY))
            shiftScrollPreservingMomentum(to: desired)
        }
    }

    private func layoutRowOffsets(viewportPt: CGSize) {
        var curY: Float = 16
        let gap = Float(DesignTokens.Spacing.nodeGap)
        rowTopY = Array(repeating: 0, count: cachedRows.count)
        for (i, row) in cachedRows.enumerated() {
            rowTopY[i] = curY
            let h = max(0, rowAnimById[row.id]?.animatedHeight ?? 40)
            curY += h + gap
        }
        if !timeline.outbox.isEmpty {
            curY += Float(timeline.outbox.count) * 44 + 8
        }
        if !timeline.header.requests.isEmpty {
            curY += Float(timeline.header.requests.count) * 76 + 12
        }
        totalContentH = curY + 24
        scroll.updateExtents(content: totalContentH, viewport: max(40, Float(viewportPt.height)))
    }

    // MARK: - Measurement

    private func notifyAsyncAssetResolved() {
        guard pendingAssetNotifyWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingAssetNotifyWorkItem = nil
            self.assetGeneration &+= 1
            self.captureScrollAnchor()
            self.timeline.bumpLayoutRevision()
            self.requestRender(immediateWake: true)
        }
        pendingAssetNotifyWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.032, execute: item)
    }

    private struct UserBubbleLayout {
        let bubbleWidth: Float
        let bubbleHeight: Float
        let wrapWidthPt: Float
        let effectiveBlocks: [ZeroKitMarkdown.Block]
        let collapsedLines: [WrappedInlineLine]?
        let wrappedParagraphs: [[WrappedInlineLine]]?
        let toggleLabel: String?
    }

    private func computeUserBubbleLayout(
        entryId: String,
        revision: String,
        blocks: [ZeroKitMarkdown.Block],
        previewBlocks: [ZeroKitMarkdown.Block]?,
        totalLines: Int,
        attachments: [String],
        isExpanded: Bool,
        colWidth: Float,
        zoom: Float,
        palette: ResolvedColors,
        atlas: GlyphAtlas?
    ) -> UserBubbleLayout {
        let widthInt = max(180, Int(colWidth.rounded()))
        let cacheKey = RowMeasureKey(
            rowID: entryId,
            revision: revision,
            widthInt: widthInt,
            zoomPercent: zoomPercent,
            isExpanded: isExpanded,
            isDark: !palette.isLight,
            mermaidToggleGen: mermaidToggleGen,
            assetGen: assetGeneration
        )
        if let cached = userBubbleCache[cacheKey] {
            return cached
        }

        let maxOuterW = max(180, colWidth - 64)
        let maxTextW = max(120, maxOuterW - 32)
        let sz = CGFloat(13.5 * zoom)
        let lineH = 19.5 * zoom

        // Mirror Web Chat: collapse when logical lines > 20, or when soft-wrapped visual lines > 14.
        var paraWrapped: [[WrappedInlineLine]] = []
        var totalVisualLines = 0
        let allParagraphsOnly = blocks.allSatisfy { if case .paragraph = $0 { return true }; return false }
        if allParagraphsOnly {
            paraWrapped.reserveCapacity(blocks.count)
            for b in blocks {
                if case .paragraph(let inlines) = b {
                    let wl = wrapInlineNodes(inlines, widthPt: maxTextW, sizePt: sz, palette: palette, atlas: atlas, lineHeight: lineH)
                    totalVisualLines += wl.count
                    paraWrapped.append(wl)
                }
            }
        }

        let effectiveBlocks: [ZeroKitMarkdown.Block]
        let collapsedLines: [WrappedInlineLine]?
        let wrappedParagraphs: [[WrappedInlineLine]]?
        let toggleLabel: String?

        if previewBlocks != nil, totalLines > ZeroKitChatTimeline.userLongLines {
            if isExpanded {
                effectiveBlocks = blocks
                collapsedLines = nil
                wrappedParagraphs = allParagraphsOnly ? paraWrapped : nil
                toggleLabel = "Show less"
            } else {
                let eff = previewBlocks ?? blocks
                effectiveBlocks = eff
                collapsedLines = nil
                if eff.allSatisfy({ if case .paragraph = $0 { return true }; return false }) {
                    wrappedParagraphs = eff.compactMap { b -> [WrappedInlineLine]? in
                        guard case .paragraph(let inlines) = b else { return nil }
                        return wrapInlineNodes(inlines, widthPt: maxTextW, sizePt: sz, palette: palette, atlas: atlas, lineHeight: lineH)
                    }
                } else {
                    wrappedParagraphs = nil
                }
                let countStr = NumberFormatter.localizedString(from: NSNumber(value: totalLines), number: .decimal)
                toggleLabel = "Show all \(countStr) lines"
            }
        } else if allParagraphsOnly && totalVisualLines > 14 {
            if isExpanded {
                effectiveBlocks = blocks
                collapsedLines = nil
                wrappedParagraphs = paraWrapped
                toggleLabel = "Show less"
            } else {
                effectiveBlocks = blocks
                var flatPrefix: [WrappedInlineLine] = []
                flatPrefix.reserveCapacity(ZeroKitChatTimeline.userPreviewLines)
                outer: for wl in paraWrapped {
                    for line in wl {
                        flatPrefix.append(line)
                        if flatPrefix.count >= ZeroKitChatTimeline.userPreviewLines {
                            break outer
                        }
                    }
                }
                collapsedLines = flatPrefix
                wrappedParagraphs = nil
                toggleLabel = "Show more"
            }
        } else {
            effectiveBlocks = blocks
            collapsedLines = nil
            wrappedParagraphs = allParagraphsOnly ? paraWrapped : nil
            toggleLabel = nil
        }

        var usedW: Float = 0
        var contentH: Float = 0

        if let collapsedLines {
            for line in collapsedLines {
                usedW = max(usedW, line.widthPt)
                contentH += line.heightPt
            }
        } else if let wrappedParagraphs {
            for (bIdx, pLines) in wrappedParagraphs.enumerated() {
                var ph: Float = 3
                for line in pLines {
                    usedW = max(usedW, line.widthPt)
                    ph += line.heightPt
                }
                contentH += ph
                if bIdx + 1 < wrappedParagraphs.count { contentH += 2 }
            }
        } else {
            for (bIdx, b) in effectiveBlocks.enumerated() {
                contentH += measureMarkdownBlock(b, blockKey: "\(entryId):\(bIdx)", revision: revision, widthPt: maxTextW, zoom: zoom, palette: palette, atlas: atlas)
                usedW = max(usedW, measureBlockNaturalWidth(b, maxWidthPt: maxTextW, zoom: zoom, palette: palette, atlas: atlas))
                if bIdx + 1 < effectiveBlocks.count { contentH += 2 }
            }
        }

        if let toggleLabel {
            let tw = Float(atlas?.measureWidth(text: toggleLabel, role: .medium, sizePt: CGFloat(12 * zoom)) ?? CGFloat(toggleLabel.count) * 7)
            usedW = max(usedW, tw)
            contentH += 20 * zoom
        }
        if !attachments.isEmpty {
            let chip = "📎 " + attachments.joined(separator: ", ")
            let aw = Float(atlas?.measureWidth(text: chip, role: .regular, sizePt: CGFloat(11.5 * zoom)) ?? CGFloat(chip.count) * 7)
            usedW = max(usedW, min(maxTextW, aw))
            contentH += 24
        }

        let paddedUsedW = ceilf(usedW) + 4
        let bubbleW = min(maxOuterW, max(56, min(maxTextW, paddedUsedW) + 32))
        let bubbleH = max(38, contentH + 20)
        let result = UserBubbleLayout(
            bubbleWidth: bubbleW,
            bubbleHeight: bubbleH,
            wrapWidthPt: maxTextW,
            effectiveBlocks: effectiveBlocks,
            collapsedLines: collapsedLines,
            wrappedParagraphs: wrappedParagraphs,
            toggleLabel: toggleLabel
        )
        userBubbleCache[cacheKey] = result
        return result
    }

    private func measureBlockNaturalWidth(
        _ block: ZeroKitMarkdown.Block,
        maxWidthPt: Float,
        zoom: Float,
        palette: ResolvedColors,
        atlas: GlyphAtlas?
    ) -> Float {
        switch block {
        case .heading(let lvl, let inlines):
            let base: Float = switch lvl {
            case 1: 18.5
            case 2: 16.0
            case 3: 14.5
            default: 13.5
            }
            let sz = CGFloat(base * zoom)
            let styled = inlines.map { node -> ZeroKitMarkdown.InlineNode in
                if case .text(let s, var st) = node {
                    st.isBold = true
                    return .text(s, st)
                }
                return node
            }
            let lines = wrapInlineNodes(styled, widthPt: maxWidthPt, sizePt: sz, palette: palette, atlas: atlas, lineHeight: Float(sz) * 1.42)
            return lines.map(\.widthPt).max() ?? 40
        case .paragraph(let inlines):
            let sz = CGFloat(13.5 * zoom)
            let lines = wrapInlineNodes(inlines, widthPt: maxWidthPt, sizePt: sz, palette: palette, atlas: atlas, lineHeight: 19.5 * zoom)
            return lines.map(\.widthPt).max() ?? 40
        case .listItem(let indent, _, _, let inlines):
            let sz = CGFloat(13.5 * zoom)
            let ind = Float(min(5, indent)) * 18 + 20
            let lines = wrapInlineNodes(inlines, widthPt: max(100, maxWidthPt - ind), sizePt: sz, palette: palette, atlas: atlas, lineHeight: 19.5 * zoom)
            return min(maxWidthPt, (lines.map(\.widthPt).max() ?? 40) + ind)
        case .quote(let depth, let inlines):
            let sz = CGFloat(13.0 * zoom)
            let ind = Float(max(1, min(4, depth))) * 14
            let lines = wrapInlineNodes(inlines, widthPt: max(100, maxWidthPt - ind), sizePt: sz, palette: palette, atlas: atlas, lineHeight: 18.5 * zoom)
            return min(maxWidthPt, (lines.map(\.widthPt).max() ?? 40) + ind)
        case .codeBlock(_, let lines, _):
            let codeSz = CGFloat(12.0 * zoom)
            var mw: Float = 80
            for l in lines {
                let w = Float(atlas?.measureWidth(text: l, role: .mono, sizePt: codeSz) ?? CGFloat(l.count) * 7.2) + 28
                mw = max(mw, w)
            }
            return min(maxWidthPt, mw)
        case .table, .mermaid, .mathBlock, .image:
            return maxWidthPt
        case .thematicBreak:
            return 80
        }
    }

    private func measureRowHeight(
        _ row: ZeroKitChatTimeline.DisplayRow,
        widthPt: Float,
        zoom: Float,
        palette: ResolvedColors,
        atlas: GlyphAtlas?
    ) -> Float {
        let innerW = row.indented ? max(160, widthPt - 22) : widthPt
        switch row.entry.kind {
        case .userMessage(let blocks, let previewBlocks, let totalLines, let attachments):
            let layout = computeUserBubbleLayout(
                entryId: row.entry.id,
                revision: row.entry.revision,
                blocks: blocks,
                previewBlocks: previewBlocks,
                totalLines: totalLines,
                attachments: attachments,
                isExpanded: row.isExpanded,
                colWidth: innerW,
                zoom: zoom,
                palette: palette,
                atlas: atlas
            )
            return layout.bubbleHeight

        case .assistantMessage(let blocks, _, let streaming, _):
            var h: Float = 8
            for (bIdx, b) in blocks.enumerated() {
                h += measureMarkdownBlock(b, blockKey: "\(row.entry.id):\(bIdx)", revision: row.entry.revision, widthPt: innerW, zoom: zoom, palette: palette, atlas: atlas)
                if bIdx + 1 < blocks.count { h += 6 }
            }
            if blocks.isEmpty && streaming { h += 20 }
            return max(26, h + 6)

        case .workRun:
            return 34

        case .toolCall(_, _, _, _, let cmd, _, let outLines, let diffFiles, let images, let err, _, _):
            var h: Float = 36
            if row.isExpanded {
                if let cmd, !cmd.isEmpty {
                    h += 22
                }
                for df in diffFiles {
                    h += 22
                    let count = min(60, df.diffLines.count)
                    h += Float(count) * (15.5 * zoom) + 8
                }
                let outCount = min(40, outLines.count)
                if outCount > 0 {
                    h += Float(outCount) * (15.5 * zoom) + 12
                }
                for imgSrc in images {
                    h += measureImageHeight(source: imgSrc, maxWidthPt: innerW - 24) + 8
                }
                if err != nil {
                    h += 24
                }
                h += 8
            }
            return h

        case .reasoning(_, _, let lines, _, _, _):
            var h: Float = 32
            if row.isExpanded && !lines.isEmpty {
                let textW = max(120, innerW - 28)
                var wrappedCount = 0
                for line in lines.prefix(40) {
                    wrappedCount += wrapLines(line, role: .regular, sizePt: CGFloat(12.5 * zoom), maxWidthPt: textW, atlas: atlas).count
                }
                h += Float(wrappedCount) * (17.5 * zoom) + 10
            }
            return h

        case .statusEvent(_, _, let detail, _):
            return detail?.isEmpty == false ? 42 : 28
        }
    }

    private func measureImageHeight(source: ZeroKitMarkdown.ImageSource, maxWidthPt: Float) -> Float {
        if case .remoteURL = source { return 30 }
        let st = ZeroKitImageStore.shared.state(for: source, machineId: machineId, paneId: paneId, session: session, model: model) { [weak self] in
            self?.notifyAsyncAssetResolved()
        }
        switch st {
        case .loading:
            return 140
        case .failed:
            return 34
        case .ready(let asset):
            return Float(fittedImageSize(asset.pointSize, maxWidthPt: maxWidthPt, maxHeightPt: 320).height)
        }
    }

    private func fittedImageSize(_ ptSize: CGSize, maxWidthPt: Float, maxHeightPt: Float) -> CGSize {
        let maxW = max(80.0, CGFloat(maxWidthPt))
        let maxH = max(40.0, CGFloat(maxHeightPt))
        let srcW = max(1.0, ptSize.width)
        let srcH = max(1.0, ptSize.height)
        let scale = min(1.0, min(maxW / srcW, maxH / srcH))
        return CGSize(width: (srcW * scale).rounded(), height: (srcH * scale).rounded())
    }

    private func wrappedTextBlock(
        _ inlines: [ZeroKitMarkdown.InlineNode],
        blockCacheKey: String,
        widthPt: Float,
        sizePt: CGFloat,
        lineHeight: Float,
        extraHeight: Float,
        palette: ResolvedColors,
        atlas: GlyphAtlas?
    ) -> CachedTextBlock {
        let effW = max(80, widthPt)
        let key = TextBlockWrapKey(
            blockKey: blockCacheKey,
            widthInt: Int(effW.rounded()),
            zoomPercent: zoomPercent,
            isDark: !palette.isLight,
            assetGen: assetGeneration
        )
        if let cached = textBlockWrapCache[key] {
            return cached
        }
        let lines = wrapInlineNodes(inlines, widthPt: effW, sizePt: sizePt, palette: palette, atlas: atlas, lineHeight: lineHeight)
        let h = lines.reduce(Float(0)) { $0 + $1.heightPt } + extraHeight
        let result = CachedTextBlock(heightPt: h, lines: lines)
        textBlockWrapCache[key] = result
        return result
    }

    private func cachedEntryMeta(_ entry: ZeroKitChatTimeline.Entry) -> (plain: String, timeLabel: String?) {
        if let cached = entryMetaCache[entry.id], cached.revision == entry.revision {
            return (cached.plain, cached.timeLabel)
        }
        let plain = ZeroKitChatTimeline.plainText(for: entry)
        let timeLabel = MessageTimeText.menuTitle(entry.createdAt)
        entryMetaCache[entry.id] = (entry.revision, plain, timeLabel)
        return (plain, timeLabel)
    }

    private func measureMarkdownBlock(
        _ block: ZeroKitMarkdown.Block,
        blockKey: String,
        revision: String,
        widthPt: Float,
        zoom: Float,
        palette: ResolvedColors,
        atlas: GlyphAtlas?
    ) -> Float {
        let cacheKey = "\(blockKey)#\(revision)"
        switch block {
        case .heading(let lvl, let inlines):
            let base: Float = switch lvl {
            case 1: 18.5
            case 2: 16.0
            case 3: 14.5
            default: 13.5
            }
            let sz = CGFloat(base * zoom)
            let styledInlines = inlines.map { node -> ZeroKitMarkdown.InlineNode in
                if case .text(let s, var st) = node {
                    st.isBold = true
                    return .text(s, st)
                }
                return node
            }
            return wrappedTextBlock(styledInlines, blockCacheKey: cacheKey, widthPt: widthPt, sizePt: sz,
                                    lineHeight: Float(sz) * 1.42, extraHeight: 6, palette: palette, atlas: atlas).heightPt

        case .paragraph(let inlines):
            let sz = CGFloat(13.5 * zoom)
            return wrappedTextBlock(inlines, blockCacheKey: cacheKey, widthPt: widthPt, sizePt: sz,
                                    lineHeight: 19.5 * zoom, extraHeight: 3, palette: palette, atlas: atlas).heightPt

        case .listItem(let indent, _, _, let inlines):
            let sz = CGFloat(13.5 * zoom)
            let ind = Float(min(5, indent)) * 18 + 20
            return wrappedTextBlock(inlines, blockCacheKey: cacheKey, widthPt: max(100, widthPt - ind), sizePt: sz,
                                    lineHeight: 19.5 * zoom, extraHeight: 3, palette: palette, atlas: atlas).heightPt

        case .quote(let depth, let inlines):
            let sz = CGFloat(13.0 * zoom)
            let ind = Float(max(1, min(4, depth))) * 14
            return wrappedTextBlock(inlines, blockCacheKey: cacheKey, widthPt: max(100, widthPt - ind), sizePt: sz,
                                    lineHeight: 18.5 * zoom, extraHeight: 6, palette: palette, atlas: atlas).heightPt

        case .codeBlock(_, let lines, _):
            let codeH = Float(max(1, lines.count)) * (16.5 * zoom)
            return 28 + codeH + 12

        case .mermaid(let source):
            let showSource = timeline.mermaidShowSourceIds.contains(blockKey)
            let headerH: Float = 30
            let mmdState = ZeroKitRichBlockRasterizer.shared.mermaidState(
                source: source,
                isDark: !palette.isLight,
                maxWidthPt: max(200, widthPt - 24)
            ) { [weak self] in
                self?.notifyAsyncAssetResolved()
            }
            var diagramH: Float = 120
            switch mmdState {
            case .loading:
                diagramH = 72
            case .ready(let asset):
                let fit = fittedImageSize(asset.pointSize, maxWidthPt: max(120, widthPt - 24), maxHeightPt: 520)
                diagramH = Float(fit.height) + 16
            case .failed:
                let srcLines = source.components(separatedBy: "\n")
                diagramH = 26 + Float(max(1, srcLines.count)) * (16.5 * zoom) + 8
            }
            var sourceH: Float = 0
            if showSource, case .ready = mmdState {
                let srcLines = source.components(separatedBy: "\n")
                sourceH = Float(max(1, srcLines.count)) * (16.0 * zoom) + 16
            }
            return headerH + diagramH + sourceH + 8

        case .mathBlock(let tex):
            let st = ZeroKitRichBlockRasterizer.shared.mathState(
                tex: tex,
                display: true,
                colorHex: palette.textPrimaryHex,
                fontSizePt: 14.5 * zoom
            ) { [weak self] in
                self?.notifyAsyncAssetResolved()
            }
            switch st {
            case .ready(let asset):
                return Float(asset.pointSize.height) + 20
            default:
                return 38 * zoom
            }

        case .table(let headers, _, let rows):
            let layout = measureTableLayout(headers: headers, rows: rows, blockKey: cacheKey, availableWidth: widthPt, zoom: zoom, palette: palette, atlas: atlas)
            return layout.totalHeight + 8

        case .image(let source, _):
            return measureImageHeight(source: source, maxWidthPt: widthPt) + 6

        case .thematicBreak:
            return 14
        }
    }

    // MARK: - Drawing

    private func drawEmptyState(ctx: RenderContext, colRect: CGRect, palette: ResolvedColors, zoom: Float, clip: CGRect) {
        let midX = Float(colRect.midX)
        let midY = Float(colRect.midY) - 40
        let title: String
        let sub: String
        if let launchAgentName {
            title = "Starting \(launchAgentName)…"
            sub = "Waiting for the session to connect"
        } else if let closed = timeline.closedReason {
            title = "Conversation closed"
            sub = closed
        } else {
            title = timeline.header.title ?? "Ready"
            sub = [timeline.header.cwd, timeline.header.branch].compactMap { $0 }.joined(separator: " · ")
        }
        let tw = Float(ctx.atlas.measureWidth(text: title, role: .semibold, sizePt: CGFloat(16 * zoom)))
        ctx.drawText(title, xPt: midX - tw * 0.5, yPt: midY, role: .semibold, sizePt: CGFloat(16 * zoom),
                     color: palette.textPrimary, clipPt: clip, layer: .baseChrome)
        if !sub.isEmpty {
            let sw = Float(ctx.atlas.measureWidth(text: sub, role: .regular, sizePt: CGFloat(12.5 * zoom)))
            ctx.drawText(sub, xPt: midX - min(sw, Float(colRect.width)) * 0.5, yPt: midY + 26, role: .regular,
                         sizePt: CGFloat(12.5 * zoom), color: palette.textSecondary, maxWidthPt: colRect.width, clipPt: clip, layer: .baseChrome)
        }
    }

    private func drawTimeline(
        ctx: RenderContext,
        vpRect: CGRect,
        colRect: CGRect,
        palette: ResolvedColors,
        zoom: Float,
        hoveredID: String?
    ) {
        let curScroll = scroll.offset
        let topCull = Float(vpRect.minY) - 80
        let botCull = Float(vpRect.maxY) + 80

        if timeline.header.hasMore {
            let loadY = Float(vpRect.minY) + 8 - curScroll
            if loadY > topCull && loadY < 60 {
                let label = timeline.isLoadingEarlier ? "Loading earlier messages…" : "↑ Load earlier messages"
                let lw = Float(ctx.atlas.measureWidth(text: label, role: .medium, sizePt: 11.5)) + 20
                let pill = CGRect(x: colRect.midX - CGFloat(lw * 0.5), y: CGFloat(loadY), width: CGFloat(lw), height: 22)
                ctx.addRect(pill, radiusPt: 11, fill: palette.codeBg, border: palette.line, borderWidthPt: 0.75, clipPt: vpRect, layer: .cards)
                ctx.drawText(label, xPt: Float(pill.minX) + 10, yPt: Float(pill.minY) + 4, role: .medium, sizePt: 11.5,
                             color: palette.textSecondary, clipPt: vpRect, layer: .cards)
                if !timeline.isLoadingEarlier {
                    ctx.registerHit(HitRegion(id: "load-earlier", rectPt: pill, clipRectPt: vpRect, zOrder: 15, role: .button, label: label))
                    interactiveHitIds.insert("load-earlier")
                }
            }
        }

        for (i, row) in cachedRows.enumerated() {
            guard i < rowTopY.count else { break }
            let docY = rowTopY[i]
            let h = max(0, rowAnimById[row.id]?.animatedHeight ?? 40)
            let alpha = rowAnimById[row.id]?.alpha ?? 1.0
            let screenY = Float(vpRect.minY) + docY - curScroll
            if screenY + h < topCull || screenY > botCull { continue }

            let xInset: CGFloat = row.indented ? 22 : 0
            let rowRect = CGRect(x: colRect.minX + xInset, y: CGFloat(screenY), width: colRect.width - xInset, height: CGFloat(h))
            blockPlainTextByIndex[i] = cachedEntryMeta(row.entry).plain
            drawRow(
                row,
                index: i,
                rect: rowRect,
                alpha: alpha,
                ctx: ctx,
                clip: vpRect,
                palette: palette,
                zoom: zoom,
                hoveredID: hoveredID
            )
        }

        if textSelection.hasSelection {
            for selRect in textSelection.selectionRects(atlas: ctx.atlas) {
                let clipped = selRect.intersection(vpRect)
                if !clipped.isEmpty {
                    ctx.addRect(clipped, radiusPt: 2, fill: palette.selection, clipPt: vpRect, layer: .cardOverlays)
                }
            }
        }

        let lastRowEnd: Float
        if let lastTop = rowTopY.last, let lastId = cachedRows.last?.id {
            lastRowEnd = lastTop + (rowAnimById[lastId]?.animatedHeight ?? 40) + 10
        } else {
            lastRowEnd = 20
        }
        var footerY = Float(vpRect.minY) + lastRowEnd - curScroll

        for entry in timeline.outbox {
            let box = CGRect(x: colRect.minX, y: CGFloat(footerY), width: colRect.width, height: 36)
            if box.maxY >= CGFloat(topCull) && box.minY <= CGFloat(botCull) {
                drawOutboxRow(entry, rect: box, ctx: ctx, clip: vpRect, palette: palette, zoom: zoom)
            }
            footerY += 44
        }

        for req in timeline.header.requests {
            let card = CGRect(x: colRect.minX, y: CGFloat(footerY), width: colRect.width, height: 68)
            if card.maxY >= CGFloat(topCull) && card.minY <= CGFloat(botCull) {
                drawPendingRequest(req, rect: card, ctx: ctx, clip: vpRect, palette: palette, zoom: zoom, hoveredID: hoveredID)
            }
            footerY += 76
        }
    }

    private func drawRow(
        _ row: ZeroKitChatTimeline.DisplayRow,
        index: Int,
        rect: CGRect,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float,
        hoveredID: String?
    ) {
        let entry = row.entry
        let (plain, timeLabel) = cachedEntryMeta(entry)

        switch entry.kind {
        case .userMessage(let blocks, let previewBlocks, let totalLines, let attachments):
            let layout = computeUserBubbleLayout(
                entryId: entry.id,
                revision: entry.revision,
                blocks: blocks,
                previewBlocks: previewBlocks,
                totalLines: totalLines,
                attachments: attachments,
                isExpanded: row.isExpanded,
                colWidth: Float(rect.width),
                zoom: zoom,
                palette: palette,
                atlas: ctx.atlas
            )
            let maxBubbleW = CGFloat(layout.bubbleWidth)
            let bubbleX = rect.maxX - maxBubbleW
            let bubbleRect = CGRect(x: bubbleX, y: rect.minY, width: maxBubbleW, height: rect.height)
            ctx.addRect(bubbleRect, radiusPt: Float(DesignTokens.Radius.bubble), fill: palette.userBubble,
                        border: palette.line, borderWidthPt: 0.75, opacity: alpha, continuous: true, clipPt: clip, layer: .cards)
            let msgHitId = "msg:\(entry.id)"
            messageCopyBodies[msgHitId] = (plain, timeLabel)
            ctx.registerHit(HitRegion(id: msgHitId, rectPt: bubbleRect, clipRectPt: clip, zOrder: 1, role: .group, label: "User message"))

            var y = Float(bubbleRect.minY) + 10
            let textX = Float(bubbleRect.minX) + 16
            let textW = max(80, Float(bubbleRect.width) - 32)
            let bubbleClip = bubbleRect.intersection(clip)
            var lineOrd = 0
            if let collapsedLines = layout.collapsedLines {
                let sz = CGFloat(13.5 * zoom)
                for wLine in collapsedLines {
                    drawWrappedInlineLine(wLine, blockID: entry.id, blockIndex: index, lineOrd: &lineOrd,
                                          xPt: textX, yPt: y, sizePt: sz, alpha: alpha, ctx: ctx, clip: bubbleClip,
                                          palette: palette, hoveredID: hoveredID)
                    y += wLine.heightPt
                }
            } else if let wrappedParagraphs = layout.wrappedParagraphs {
                let sz = CGFloat(13.5 * zoom)
                for (bIdx, pLines) in wrappedParagraphs.enumerated() {
                    var cy = y
                    for wLine in pLines {
                        drawWrappedInlineLine(wLine, blockID: entry.id, blockIndex: index, lineOrd: &lineOrd,
                                              xPt: textX, yPt: cy, sizePt: sz, alpha: alpha, ctx: ctx, clip: bubbleClip,
                                              palette: palette, hoveredID: hoveredID)
                        cy += wLine.heightPt
                    }
                    y = cy + 3
                    if bIdx + 1 < wrappedParagraphs.count { y += 2 }
                }
            } else {
                for (bIdx, b) in layout.effectiveBlocks.enumerated() {
                    let blockDrawW: Float = switch b {
                    case .codeBlock, .thematicBreak: textW
                    default: layout.wrapWidthPt
                    }
                    y += drawMarkdownBlock(b, blockID: entry.id, blockSubKey: "\(entry.id):\(bIdx)", revision: entry.revision, blockIndex: index, lineOrd: &lineOrd,
                                           xPt: textX, yPt: y, widthPt: blockDrawW, alpha: alpha, ctx: ctx, clip: bubbleClip,
                                           palette: palette, zoom: zoom, hoveredID: hoveredID)
                    if bIdx + 1 < layout.effectiveBlocks.count { y += 2 }
                }
            }
            if let toggleLabel = layout.toggleLabel {
                let moreId = "user-more:\(entry.id)"
                let tSize = CGFloat(12 * zoom)
                let tw = ctx.drawText(toggleLabel, xPt: textX, yPt: y + 2, role: .medium, sizePt: tSize,
                                      color: palette.link, opacity: alpha, clipPt: bubbleClip, layer: .cards)
                let moreRect = CGRect(x: CGFloat(textX - 2), y: CGFloat(y), width: CGFloat(tw + 6), height: CGFloat(18 * zoom))
                ctx.registerHit(HitRegion(id: moreId, rectPt: moreRect, clipRectPt: bubbleClip, zOrder: 8, role: .button, label: toggleLabel))
                interactiveHitIds.insert(moreId)
                if hoveredID == moreId {
                    ctx.addRect(CGRect(x: CGFloat(textX), y: CGFloat(y + 16 * zoom), width: CGFloat(tw), height: 1),
                                fill: palette.link, opacity: alpha, clipPt: bubbleClip, layer: .cards)
                }
                y += 20 * zoom
            }
            if !attachments.isEmpty {
                let chip = attachments.joined(separator: ", ")
                ctx.drawText("📎 \(chip)", xPt: textX, yPt: y, role: .regular, sizePt: CGFloat(11.5 * zoom),
                             color: palette.textSecondary, opacity: alpha, maxWidthPt: CGFloat(textW), clipPt: bubbleClip, layer: .cards)
            }

        case .assistantMessage(let blocks, _, let streaming, let authorName):
            let msgHitId = "msg:\(entry.id)"
            messageCopyBodies[msgHitId] = (plain, timeLabel)
            ctx.registerHit(HitRegion(id: msgHitId, rectPt: rect, clipRectPt: clip, zOrder: 1, role: .group, label: "Assistant message"))

            var y = Float(rect.minY) + 6
            let textX = Float(rect.minX)
            let textW = Float(rect.width)
            if let authorName, !authorName.isEmpty {
                ctx.drawText(authorName, xPt: textX, yPt: y, role: .semibold, sizePt: CGFloat(11 * zoom),
                             color: palette.link, opacity: alpha, clipPt: clip, layer: .baseChrome)
                y += 16
            }
            var lineOrd = 0
            let clipTop = Float(clip.minY) - 80
            let clipBot = Float(clip.maxY) + 80
            for (bIdx, b) in blocks.enumerated() {
                let stableKey = "\(entry.id):\(bIdx)"
                let bh = measureMarkdownBlock(b, blockKey: stableKey, revision: entry.revision, widthPt: textW, zoom: zoom, palette: palette, atlas: ctx.atlas)
                if y + bh < clipTop || y > clipBot {
                    y += bh + (bIdx + 1 < blocks.count ? 6 : 0)
                    continue
                }
                y += drawMarkdownBlock(b, blockID: entry.id, blockSubKey: stableKey, revision: entry.revision, blockIndex: index, lineOrd: &lineOrd,
                                       xPt: textX, yPt: y, widthPt: textW, alpha: alpha, ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID)
                if bIdx + 1 < blocks.count { y += 6 }
            }
            if streaming {
                let pulse = 0.45 + 0.55 * abs(sinf(pulseTime * 5.0))
                ctx.addRect(CGRect(x: CGFloat(textX), y: CGFloat(y - 2), width: 7, height: 14), radiusPt: 3.5,
                            fill: palette.link, opacity: pulse * alpha, clipPt: clip, layer: .cards)
            }

        case .workRun(_, let tools, let reasoning, _, let files, let add, let rem):
            let hitId = "work:\(entry.id)"
            let isHover = hoveredID == hitId
            let fill = isHover ? palette.codeHover : palette.codeBg
            ctx.addRect(rect, radiusPt: Float(DesignTokens.Radius.tool), fill: fill, border: palette.line,
                        borderWidthPt: 0.75, opacity: alpha, continuous: true, clipPt: clip, layer: .cards)

            let chevron = row.isExpanded ? "chevron.down" : "chevron.right"
            _ = ctx.drawSymbol(chevron, centerXPt: Float(rect.minX) + 16, centerYPt: Float(rect.midY),
                               pointSize: 10.5, role: .semibold, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
            _ = ctx.drawSymbol("wrench.and.screwdriver", centerXPt: Float(rect.minX) + 34, centerYPt: Float(rect.midY),
                               pointSize: 11.5, role: .medium, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)

            var parts = ["\(tools) tool \(tools == 1 ? "call" : "calls")"]
            if reasoning > 0 { parts.append("\(reasoning) thinking") }
            if files > 0 { parts.append("\(files) \(files == 1 ? "file" : "files")") }
            if row.isLoading { parts.append("loading…") }
            let summary = parts.joined(separator: " · ")
            ctx.drawText(summary, xPt: Float(rect.minX) + 48, yPt: Float(rect.midY) - 8, role: .medium,
                         sizePt: CGFloat(12.5 * zoom), color: palette.textPrimary, opacity: alpha,
                         maxWidthPt: max(80, rect.width - 140), clipPt: clip, layer: .cards)

            if add > 0 || rem > 0 {
                let diffBadge = "+\(add) -\(rem)"
                let dw = Float(ctx.atlas.measureWidth(text: diffBadge, role: .monoMedium, sizePt: 11.5))
                ctx.drawText("+\(add)", xPt: Float(rect.maxX) - dw - 14, yPt: Float(rect.midY) - 7,
                             role: .monoMedium, sizePt: 11.5, color: palette.diffAddText, opacity: alpha, clipPt: clip, layer: .cards)
                let addW = Float(ctx.atlas.measureWidth(text: "+\(add) ", role: .monoMedium, sizePt: 11.5))
                ctx.drawText("-\(rem)", xPt: Float(rect.maxX) - dw - 14 + addW, yPt: Float(rect.midY) - 7,
                             role: .monoMedium, sizePt: 11.5, color: palette.diffRemoveText, opacity: alpha, clipPt: clip, layer: .cards)
            }

            ctx.registerHit(HitRegion(id: hitId, rectPt: rect, clipRectPt: clip, zOrder: 5, role: .toggle,
                                      label: summary, isSelected: row.isExpanded))
            interactiveHitIds.insert(hitId)

        case .toolCall(let name, _, let state, let summary, let cmd, let exitCode, let outLines, let diffFiles, let images, let err, let durMs, _):
            let hitId = "tool:\(entry.id)"
            let isHover = hoveredID == hitId
            let headerRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(36, rect.height))
            let cardFill = isHover ? palette.codeHover : palette.codeBg
            ctx.addRect(rect, radiusPt: Float(DesignTokens.Radius.tool), fill: cardFill, border: palette.line,
                        borderWidthPt: 0.75, opacity: alpha, continuous: true, clipPt: clip, layer: .cards)

            let statusColor: SIMD4<Float>
            let statusSymbol: String
            switch state {
            case "succeeded":
                statusColor = palette.success; statusSymbol = "checkmark.circle.fill"
            case "failed", "rejected":
                statusColor = palette.danger; statusSymbol = "xmark.circle.fill"
            case "running", "preparing":
                statusColor = palette.link; statusSymbol = "circle.dotted"
            default:
                statusColor = palette.textSecondary; statusSymbol = "circle"
            }
            _ = ctx.drawSymbol(statusSymbol, centerXPt: Float(headerRect.minX) + 16, centerYPt: Float(headerRect.midY),
                               pointSize: 12, role: .medium, color: statusColor, opacity: alpha, clipPt: clip, layer: .cards)
            let nameW = ctx.drawText(name, xPt: Float(headerRect.minX) + 30, yPt: Float(headerRect.midY) - 8,
                                     role: .semibold, sizePt: CGFloat(12.5 * zoom), color: palette.textPrimary,
                                     opacity: alpha, clipPt: clip, layer: .cards)
            let sumText = summary.isEmpty ? (cmd ?? "") : summary
            if !sumText.isEmpty {
                ctx.drawText(sumText, xPt: Float(headerRect.minX) + 38 + nameW, yPt: Float(headerRect.midY) - 7.5,
                             role: .mono, sizePt: CGFloat(11.5 * zoom), color: palette.textSecondary, opacity: alpha,
                             maxWidthPt: max(60, headerRect.width - CGFloat(nameW) - 110), clipPt: clip, layer: .cards)
            }
            if let durMs {
                let durStr = durMs >= 1000 ? String(format: "%.1fs", Double(durMs) / 1000.0) : "\(durMs)ms"
                let dw = Float(ctx.atlas.measureWidth(text: durStr, role: .mono, sizePt: 11))
                ctx.drawText(durStr, xPt: Float(headerRect.maxX) - dw - 28, yPt: Float(headerRect.midY) - 7,
                             role: .mono, sizePt: 11, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
            }
            let chev = row.isExpanded ? "chevron.down" : "chevron.right"
            _ = ctx.drawSymbol(chev, centerXPt: Float(headerRect.maxX) - 14, centerYPt: Float(headerRect.midY),
                               pointSize: 10, role: .semibold, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)

            ctx.registerHit(HitRegion(id: hitId, rectPt: headerRect, clipRectPt: clip, zOrder: 5, role: .toggle,
                                      label: "\(name) \(sumText)", isSelected: row.isExpanded))
            interactiveHitIds.insert(hitId)

            if row.isExpanded {
                var bodyY = Float(headerRect.maxY) + 4
                let bx = Float(rect.minX) + 12
                let bw = Float(rect.width) - 24
                let bodyClip = rect.intersection(clip)
                var lineOrd = 0
                if let cmd, !cmd.isEmpty {
                    let cmdLine = "$ \(cmd)" + (exitCode.map { "  (exit \($0))" } ?? "")
                    ctx.drawText(cmdLine, xPt: bx, yPt: bodyY, role: .monoMedium, sizePt: CGFloat(11.5 * zoom),
                                 color: palette.textPrimary, opacity: alpha, maxWidthPt: CGFloat(bw), clipPt: bodyClip, layer: .cards)
                    registerSelectableLine(SelectableLine(blockID: entry.id, blockIndex: index, lineOrdinal: lineOrd,
                                                          text: cmdLine, rectPt: CGRect(x: CGFloat(bx), y: CGFloat(bodyY), width: CGFloat(bw), height: CGFloat(17 * zoom)),
                                                          role: .monoMedium, sizePt: CGFloat(11.5 * zoom)))
                    lineOrd += 1
                    bodyY += 20
                }
                for df in diffFiles {
                    ctx.drawText("\(df.op) \(df.path)", xPt: bx, yPt: bodyY, role: .semibold, sizePt: CGFloat(11.5 * zoom),
                                 color: palette.link, opacity: alpha, maxWidthPt: CGFloat(bw), clipPt: bodyClip, layer: .cards)
                    bodyY += 20
                    for dl in df.diffLines.prefix(60) {
                        let isAdd = dl.hasPrefix("+") && !dl.hasPrefix("+++")
                        let isDel = dl.hasPrefix("-") && !dl.hasPrefix("---")
                        if isAdd || isDel {
                            let bg = isAdd ? palette.diffAddBg : palette.diffRemoveBg
                            ctx.addRect(CGRect(x: CGFloat(bx - 4), y: CGFloat(bodyY - 1), width: CGFloat(bw + 8), height: CGFloat(15.5 * zoom)),
                                        radiusPt: 2, fill: bg, opacity: alpha, clipPt: bodyClip, layer: .cards)
                        }
                        let fg = isAdd ? palette.diffAddText : isDel ? palette.diffRemoveText : palette.textSecondary
                        ctx.drawText(dl, xPt: bx, yPt: bodyY, role: .mono, sizePt: CGFloat(11 * zoom),
                                     color: fg, opacity: alpha, maxWidthPt: CGFloat(bw), clipPt: bodyClip, layer: .cards)
                        registerSelectableLine(SelectableLine(blockID: entry.id, blockIndex: index, lineOrdinal: lineOrd,
                                                              text: dl, rectPt: CGRect(x: CGFloat(bx), y: CGFloat(bodyY), width: CGFloat(bw), height: CGFloat(15.5 * zoom)),
                                                              role: .mono, sizePt: CGFloat(11 * zoom)))
                        lineOrd += 1
                        bodyY += 15.5 * zoom
                    }
                    bodyY += 6
                }
                for ol in outLines.prefix(40) {
                    ctx.drawText(ol, xPt: bx, yPt: bodyY, role: .mono, sizePt: CGFloat(11 * zoom),
                                 color: palette.textSecondary, opacity: alpha, maxWidthPt: CGFloat(bw), clipPt: bodyClip, layer: .cards)
                    registerSelectableLine(SelectableLine(blockID: entry.id, blockIndex: index, lineOrdinal: lineOrd,
                                                          text: ol, rectPt: CGRect(x: CGFloat(bx), y: CGFloat(bodyY), width: CGFloat(bw), height: CGFloat(15.5 * zoom)),
                                                          role: .mono, sizePt: CGFloat(11 * zoom)))
                    lineOrd += 1
                    bodyY += 15.5 * zoom
                }
                for (imgIdx, imgSrc) in images.enumerated() {
                    bodyY += drawImageBlock(source: imgSrc, alt: "Tool output image", hitId: "tool-img:\(entry.id):\(imgIdx)",
                                            xPt: bx, yPt: bodyY, widthPt: bw, alpha: alpha, ctx: ctx, clip: bodyClip, palette: palette, zoom: zoom)
                    bodyY += 6
                }
                if let err, !err.isEmpty {
                    ctx.drawText(err, xPt: bx, yPt: bodyY, role: .monoMedium, sizePt: CGFloat(11 * zoom),
                                 color: palette.danger, opacity: alpha, maxWidthPt: CGFloat(bw), clipPt: bodyClip, layer: .cards)
                }
            }

        case .reasoning(let subject, let vis, let lines, let durMs, _, _):
            let hitId = "reason:\(entry.id)"
            let headerRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(32, rect.height))
            let fill = hoveredID == hitId ? palette.codeHover : palette.codeBg.withAlpha(0.55)
            ctx.addRect(rect, radiusPt: Float(DesignTokens.Radius.tool), fill: fill, border: palette.line,
                        borderWidthPt: 0.5, opacity: alpha, continuous: true, clipPt: clip, layer: .cards)
            _ = ctx.drawSymbol("sparkles", centerXPt: Float(headerRect.minX) + 15, centerYPt: Float(headerRect.midY),
                               pointSize: 11, role: .medium, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
            let label = subject.map { "Thinking · \($0)" } ?? "Thinking (\(vis))"
            let durSuffix = durMs.map { " · \($0 / 1000)s" } ?? ""
            ctx.drawText(label + durSuffix, xPt: Float(headerRect.minX) + 28, yPt: Float(headerRect.midY) - 7.5,
                         role: .medium, sizePt: CGFloat(12 * zoom), color: palette.textSecondary, opacity: alpha,
                         maxWidthPt: max(80, headerRect.width - 56), clipPt: clip, layer: .cards)
            ctx.registerHit(HitRegion(id: hitId, rectPt: headerRect, clipRectPt: clip, zOrder: 5, role: .toggle,
                                      label: label, isSelected: row.isExpanded))
            interactiveHitIds.insert(hitId)

            if row.isExpanded && !lines.isEmpty {
                var ry = Float(headerRect.maxY) + 4
                let rx = Float(rect.minX) + 14
                let rw = Float(rect.width) - 28
                let bodyClip = rect.intersection(clip)
                var lineOrd = 0
                for rawLine in lines.prefix(40) {
                    let wrapped = wrapLines(rawLine, role: .regular, sizePt: CGFloat(12.5 * zoom), maxWidthPt: rw, atlas: ctx.atlas)
                    for wl in wrapped {
                        ctx.drawText(wl, xPt: rx, yPt: ry, role: .regular, sizePt: CGFloat(12.5 * zoom),
                                     color: palette.textSecondary, opacity: alpha, clipPt: bodyClip, layer: .cards)
                        registerSelectableLine(SelectableLine(blockID: entry.id, blockIndex: index, lineOrdinal: lineOrd,
                                                              text: wl, rectPt: CGRect(x: CGFloat(rx), y: CGFloat(ry), width: CGFloat(rw), height: CGFloat(17.5 * zoom)),
                                                              role: .regular, sizePt: CGFloat(12.5 * zoom)))
                        lineOrd += 1
                        ry += 17.5 * zoom
                    }
                }
            }

        case .statusEvent(let badge, let title, let detail, let isError):
            ctx.addRect(rect, radiusPt: 8, fill: palette.codeBg.withAlpha(0.5), border: palette.line, borderWidthPt: 0.5,
                        opacity: alpha, clipPt: clip, layer: .cards)
            let badgeColor = isError ? palette.danger : palette.textSecondary
            let bw = ctx.drawText(badge, xPt: Float(rect.minX) + 10, yPt: Float(rect.minY) + 6, role: .semibold,
                                  sizePt: CGFloat(11 * zoom), color: badgeColor, opacity: alpha, clipPt: clip, layer: .cards)
            ctx.drawText(title, xPt: Float(rect.minX) + 18 + bw, yPt: Float(rect.minY) + 6, role: .regular,
                         sizePt: CGFloat(11.5 * zoom), color: isError ? palette.danger : palette.textPrimary,
                         opacity: alpha, maxWidthPt: max(60, rect.width - CGFloat(bw) - 28), clipPt: clip, layer: .cards)
            if let detail, !detail.isEmpty {
                ctx.drawText(detail, xPt: Float(rect.minX) + 10, yPt: Float(rect.minY) + 22, role: .mono,
                             sizePt: CGFloat(10.5 * zoom), color: palette.textSecondary, opacity: alpha,
                             maxWidthPt: max(60, rect.width - 20), clipPt: clip, layer: .cards)
            }
        }
    }

    // MARK: - Markdown Block Rendering

    private func drawMarkdownBlock(
        _ block: ZeroKitMarkdown.Block,
        blockID: String,
        blockSubKey: String,
        revision: String,
        blockIndex: Int,
        lineOrd: inout Int,
        xPt: Float,
        yPt: Float,
        widthPt: Float,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float,
        hoveredID: String?
    ) -> Float {
        let blockCacheKey = "\(blockSubKey)#\(revision)"
        switch block {
        case .heading(let lvl, let inlines):
            let base: Float = switch lvl {
            case 1: 18.5
            case 2: 16.0
            case 3: 14.5
            default: 13.5
            }
            let sz = CGFloat(base * zoom)
            let styledInlines = inlines.map { node -> ZeroKitMarkdown.InlineNode in
                if case .text(let s, var st) = node {
                    st.isBold = true
                    return .text(s, st)
                }
                return node
            }
            let lines = wrappedTextBlock(styledInlines, blockCacheKey: blockCacheKey, widthPt: widthPt, sizePt: sz,
                                         lineHeight: Float(sz) * 1.42, extraHeight: 6, palette: palette, atlas: ctx.atlas).lines
            var cy = yPt + 2
            for line in lines {
                drawWrappedInlineLine(line, blockID: blockID, blockIndex: blockIndex, lineOrd: &lineOrd,
                                      xPt: xPt, yPt: cy, sizePt: sz, alpha: alpha, ctx: ctx, clip: clip, palette: palette, hoveredID: hoveredID)
                cy += line.heightPt
            }
            return (cy - yPt) + 4

        case .paragraph(let inlines):
            let sz = CGFloat(13.5 * zoom)
            let lines = wrappedTextBlock(inlines, blockCacheKey: blockCacheKey, widthPt: widthPt, sizePt: sz,
                                         lineHeight: 19.5 * zoom, extraHeight: 3, palette: palette, atlas: ctx.atlas).lines
            var cy = yPt
            for line in lines {
                drawWrappedInlineLine(line, blockID: blockID, blockIndex: blockIndex, lineOrd: &lineOrd,
                                      xPt: xPt, yPt: cy, sizePt: sz, alpha: alpha, ctx: ctx, clip: clip, palette: palette, hoveredID: hoveredID)
                cy += line.heightPt
            }
            return (cy - yPt) + 3

        case .listItem(let indent, let marker, let task, let inlines):
            let sz = CGFloat(13.5 * zoom)
            let ind = Float(min(5, indent)) * 18 + 20
            if let task {
                let sym = task == .checked ? "checkmark.square.fill" : "square"
                let col = task == .checked ? palette.link : palette.textSecondary
                _ = ctx.drawSymbol(sym, centerXPt: xPt + ind - 10, centerYPt: yPt + 9.5 * zoom, pointSize: 12.5 * CGFloat(zoom),
                                   role: .medium, color: col, opacity: alpha, clipPt: clip, layer: .cards)
            } else {
                ctx.drawText(marker, xPt: xPt + ind - 15, yPt: yPt + 1, role: .semibold, sizePt: sz,
                             color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
            }
            let lines = wrappedTextBlock(inlines, blockCacheKey: blockCacheKey, widthPt: max(100, widthPt - ind), sizePt: sz,
                                         lineHeight: 19.5 * zoom, extraHeight: 3, palette: palette, atlas: ctx.atlas).lines
            var cy = yPt
            for line in lines {
                drawWrappedInlineLine(line, blockID: blockID, blockIndex: blockIndex, lineOrd: &lineOrd,
                                      xPt: xPt + ind, yPt: cy, sizePt: sz, alpha: alpha, ctx: ctx, clip: clip, palette: palette, hoveredID: hoveredID)
                cy += line.heightPt
            }
            return (cy - yPt) + 3

        case .quote(let depth, let inlines):
            let sz = CGFloat(13.0 * zoom)
            let d = max(1, min(4, depth))
            let ind = Float(d) * 14
            let lines = wrappedTextBlock(inlines, blockCacheKey: blockCacheKey, widthPt: max(100, widthPt - ind), sizePt: sz,
                                         lineHeight: 18.5 * zoom, extraHeight: 6, palette: palette, atlas: ctx.atlas).lines
            let totalH = lines.reduce(Float(0)) { $0 + $1.heightPt }
            for barIdx in 0..<d {
                let bx = xPt + Float(barIdx) * 10 + 2
                ctx.addRect(CGRect(x: CGFloat(bx), y: CGFloat(yPt + 2), width: 2.5, height: CGFloat(max(8, totalH - 4))),
                            radiusPt: 1.25, fill: palette.line, opacity: alpha, clipPt: clip, layer: .cards)
            }
            var cy = yPt
            for line in lines {
                drawWrappedInlineLine(line, blockID: blockID, blockIndex: blockIndex, lineOrd: &lineOrd,
                                      xPt: xPt + ind, yPt: cy, sizePt: sz, alpha: alpha, ctx: ctx, clip: clip, palette: palette, hoveredID: hoveredID)
                cy += line.heightPt
            }
            return totalH + 6

        case .codeBlock(let language, let lines, _):
            return drawCodeBlock(language: language, lines: lines, zoneId: "code:\(blockSubKey)", blockID: blockID,
                                 blockIndex: blockIndex, lineOrd: &lineOrd, xPt: xPt, yPt: yPt, widthPt: widthPt,
                                 alpha: alpha, ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID)

        case .mermaid(let source):
            return drawMermaidBlock(source: source, blockKey: blockSubKey, blockID: blockID, blockIndex: blockIndex,
                                    lineOrd: &lineOrd, xPt: xPt, yPt: yPt, widthPt: widthPt, alpha: alpha,
                                    ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID)

        case .mathBlock(let tex):
            return drawMathBlock(tex: tex, blockKey: blockSubKey, blockID: blockID, blockIndex: blockIndex, lineOrd: &lineOrd,
                                 xPt: xPt, yPt: yPt, widthPt: widthPt, alpha: alpha, ctx: ctx, clip: clip, palette: palette, zoom: zoom)

        case .table(let headers, let alignments, let rows):
            return drawTableBlock(headers: headers, alignments: alignments, rows: rows, zoneId: "tbl:\(blockSubKey)",
                                  blockKey: blockCacheKey, blockID: blockID, blockIndex: blockIndex, lineOrd: &lineOrd,
                                  xPt: xPt, yPt: yPt, widthPt: widthPt, alpha: alpha, ctx: ctx, clip: clip, palette: palette,
                                  zoom: zoom, hoveredID: hoveredID)

        case .image(let source, let alt):
            return drawImageBlock(source: source, alt: alt, hitId: "img:\(blockSubKey)", xPt: xPt, yPt: yPt,
                                  widthPt: widthPt, alpha: alpha, ctx: ctx, clip: clip, palette: palette, zoom: zoom) + 6

        case .thematicBreak:
            ctx.addRect(CGRect(x: CGFloat(xPt), y: CGFloat(yPt + 6), width: CGFloat(widthPt), height: 1),
                        radiusPt: 0, fill: palette.line, opacity: alpha, clipPt: clip, layer: .cards)
            return 14
        }
    }

    private func drawCodeBlock(
        language: String?,
        lines: [String],
        zoneId: String,
        blockID: String,
        blockIndex: Int,
        lineOrd: inout Int,
        xPt: Float,
        yPt: Float,
        widthPt: Float,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float,
        hoveredID: String?
    ) -> Float {
        let codeSz = CGFloat(12.0 * zoom)
        let lh: Float = 16.5 * zoom
        let boxH = 28 + Float(max(1, lines.count)) * lh + 8
        let boxRect = CGRect(x: CGFloat(xPt), y: CGFloat(yPt + 2), width: CGFloat(widthPt), height: CGFloat(boxH - 4))
        ctx.addRect(boxRect, radiusPt: Float(DesignTokens.Radius.codeBlock), fill: palette.codeBg,
                    border: palette.line, borderWidthPt: 0.75, opacity: alpha, continuous: true, clipPt: clip, layer: .cards)

        let langLabel = (language?.isEmpty == false) ? language! : "code"
        ctx.drawText(langLabel, xPt: Float(boxRect.minX) + 12, yPt: Float(boxRect.minY) + 6,
                     role: .monoMedium, sizePt: 11, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)

        let copyId = "copy-code:\(zoneId)"
        let copied = copiedButtonID == copyId
        let copyLabel = copied ? "Copied" : "Copy"
        let cw = Float(ctx.atlas.measureWidth(text: copyLabel, role: .medium, sizePt: 11)) + 16
        let copyRect = CGRect(x: boxRect.maxX - CGFloat(cw) - 8, y: boxRect.minY + 4, width: CGFloat(cw), height: 18)
        let copyBg = hoveredID == copyId ? palette.codeHover : palette.codeBg
        ctx.addRect(copyRect, radiusPt: 5, fill: copyBg, border: palette.line, borderWidthPt: 0.5, opacity: alpha, clipPt: clip, layer: .cards)
        ctx.drawText(copyLabel, xPt: Float(copyRect.minX) + 8, yPt: Float(copyRect.minY) + 2.5,
                     role: .medium, sizePt: 11, color: copied ? palette.success : palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
        copyCodeBodies[copyId] = lines.joined(separator: "\n")
        ctx.registerHit(HitRegion(id: copyId, rectPt: copyRect, clipRectPt: clip, zOrder: 8, role: .button, label: "Copy code"))
        interactiveHitIds.insert(copyId)

        let totalChars = lines.reduce(0) { $0 + $1.count }
        let codeKey = CodeBlockCacheKey(
            zoneId: zoneId,
            lineCount: lines.count,
            firstHash: lines.first?.hashValue ?? 0,
            lastHash: lines.last?.hashValue ?? 0,
            totalChars: totalChars,
            zoomPercent: zoomPercent
        )
        let cachedCode: CachedCodeBlock
        if let existing = codeBlockCache[codeKey] {
            cachedCode = existing
        } else {
            let hl = ZeroKitCodeHighlighter.highlight(lines: lines, language: language)
            var mw: Float = 0
            for line in lines {
                let w = Float(ctx.atlas.measureWidth(text: line, role: .mono, sizePt: codeSz))
                if w > mw { mw = w }
            }
            let built = CachedCodeBlock(highlighted: hl, maxLineW: mw)
            codeBlockCache[codeKey] = built
            cachedCode = built
        }
        let availW = max(60, widthPt - 24)
        let maxScrollX = max(0, cachedCode.maxLineW - availW)
        if maxScrollX > 2 {
            horizontalMaxOffsets[zoneId] = maxScrollX
            ctx.registerScrollZone(id: zoneId, rectPt: boxRect, isHorizontal: true)
        }
        let scrollX = min(maxScrollX, horizontalOffsets[zoneId] ?? 0)

        var cy = Float(boxRect.minY) + 26
        let codeClip = CGRect(x: boxRect.minX + 8, y: boxRect.minY + 24, width: max(10, boxRect.width - 16), height: max(10, boxRect.height - 26)).intersection(clip)
        let codeMinY = Float(codeClip.minY) - 24
        let codeMaxY = Float(codeClip.maxY) + 24
        for (idx, spans) in cachedCode.highlighted.enumerated() {
            if cy + lh < codeMinY || cy > codeMaxY {
                lineOrd += 1
                cy += lh
                continue
            }
            var cx = Float(boxRect.minX) + 12 - scrollX
            for sp in spans {
                let col = syntaxColor(for: sp.role, palette: palette)
                let w = ctx.drawText(sp.text, xPt: cx, yPt: cy, role: .mono, sizePt: codeSz,
                                     color: col, opacity: alpha, clipPt: codeClip, layer: .cards)
                cx += w
            }
            let rawLine = idx < lines.count ? lines[idx] : ""
            registerSelectableLine(SelectableLine(blockID: blockID, blockIndex: blockIndex, lineOrdinal: lineOrd,
                                                  text: rawLine, rectPt: CGRect(x: boxRect.minX + 12, y: CGFloat(cy), width: boxRect.width - 24, height: CGFloat(lh)),
                                                  role: .mono, sizePt: codeSz))
            lineOrd += 1
            cy += lh
        }
        return boxH + 4
    }

    private func drawMermaidBlock(
        source: String,
        blockKey: String,
        blockID: String,
        blockIndex: Int,
        lineOrd: inout Int,
        xPt: Float,
        yPt: Float,
        widthPt: Float,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float,
        hoveredID: String?
    ) -> Float {
        let mmdState = ZeroKitRichBlockRasterizer.shared.mermaidState(
            source: source,
            isDark: !palette.isLight,
            maxWidthPt: max(200, widthPt - 24)
        ) { [weak self] in
            self?.notifyAsyncAssetResolved()
        }
        let showSource = timeline.mermaidShowSourceIds.contains(blockKey)

        var diagramH: Float = 72
        var readyAsset: ZeroKitRasterAsset?
        var errorMsg: String?
        switch mmdState {
        case .loading:
            diagramH = 72
        case .ready(let asset):
            readyAsset = asset
            let fit = fittedImageSize(asset.pointSize, maxWidthPt: max(120, widthPt - 24), maxHeightPt: 520)
            diagramH = Float(fit.height) + 16
        case .failed(let err):
            errorMsg = err
            let srcLines = source.components(separatedBy: "\n")
            diagramH = 26 + Float(max(1, srcLines.count)) * (16.5 * zoom) + 8
        }

        let srcLines = source.components(separatedBy: "\n")
        let sourceH: Float = (showSource && readyAsset != nil) ? (Float(max(1, srcLines.count)) * (16.0 * zoom) + 16) : 0
        let totalH = 30 + diagramH + sourceH + 4
        let cardRect = CGRect(x: CGFloat(xPt), y: CGFloat(yPt + 2), width: CGFloat(widthPt), height: CGFloat(totalH))
        ctx.addRect(cardRect, radiusPt: Float(DesignTokens.Radius.codeBlock), fill: palette.codeBg,
                    border: palette.line, borderWidthPt: 0.75, opacity: alpha, continuous: true, clipPt: clip, layer: .cards)

        ctx.drawText("Mermaid", xPt: Float(cardRect.minX) + 12, yPt: Float(cardRect.minY) + 7,
                     role: .monoMedium, sizePt: 11, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)

        // Top-right buttons: [Copy] and [Source/Diagram]
        let copyId = "copy-mmd:\(blockKey)"
        let copied = copiedButtonID == copyId
        let copyLabel = copied ? "Copied" : "Copy"
        let cw = Float(ctx.atlas.measureWidth(text: copyLabel, role: .medium, sizePt: 11)) + 14
        let copyRect = CGRect(x: cardRect.maxX - CGFloat(cw) - 8, y: cardRect.minY + 5, width: CGFloat(cw), height: 18)
        ctx.addRect(copyRect, radiusPt: 5, fill: hoveredID == copyId ? palette.codeHover : palette.codeBg,
                    border: palette.line, borderWidthPt: 0.5, opacity: alpha, clipPt: clip, layer: .cards)
        ctx.drawText(copyLabel, xPt: Float(copyRect.minX) + 7, yPt: Float(copyRect.minY) + 2.5,
                     role: .medium, sizePt: 11, color: copied ? palette.success : palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
        copyCodeBodies[copyId] = source
        ctx.registerHit(HitRegion(id: copyId, rectPt: copyRect, clipRectPt: clip, zOrder: 8, role: .button, label: "Copy Mermaid source"))
        interactiveHitIds.insert(copyId)

        if readyAsset != nil {
            let toggleId = "mmd-src:\(blockKey)"
            let tLabel = showSource ? "Hide Source" : "Source"
            let tw = Float(ctx.atlas.measureWidth(text: tLabel, role: .medium, sizePt: 11)) + 14
            let toggleRect = CGRect(x: copyRect.minX - CGFloat(tw) - 6, y: cardRect.minY + 5, width: CGFloat(tw), height: 18)
            ctx.addRect(toggleRect, radiusPt: 5, fill: hoveredID == toggleId ? palette.codeHover : palette.codeBg,
                        border: palette.line, borderWidthPt: 0.5, opacity: alpha, clipPt: clip, layer: .cards)
            ctx.drawText(tLabel, xPt: Float(toggleRect.minX) + 7, yPt: Float(toggleRect.minY) + 2.5,
                         role: .medium, sizePt: 11, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
            mermaidToggleKeys[toggleId] = blockKey
            ctx.registerHit(HitRegion(id: toggleId, rectPt: toggleRect, clipRectPt: clip, zOrder: 8, role: .button, label: tLabel))
            interactiveHitIds.insert(toggleId)
        }

        let bodyTop = Float(cardRect.minY) + 30
        if let asset = readyAsset {
            let fit = fittedImageSize(asset.pointSize, maxWidthPt: max(120, widthPt - 24), maxHeightPt: 520)
            let dest = CGRect(x: cardRect.midX - fit.width * 0.5, y: CGFloat(bodyTop + 6), width: fit.width, height: fit.height)
            let texKey = "mmd:\(palette.isLight ? "L" : "D"):\(source.hashValue)"
            if let tex = texture(forKey: texKey, asset: asset) {
                ctx.addIconSprite(dest, texture: tex, opacity: alpha, clipPt: clip, layer: .cards)
                let zoomId = "mmd-zoom:\(blockKey)"
                mediaAssetsByHitId[zoomId] = asset
                mediaHitIds.insert(zoomId)
                ctx.registerHit(HitRegion(id: zoomId, rectPt: dest, clipRectPt: clip, zOrder: 6, role: .image, label: "Open diagram viewer"))
                interactiveHitIds.insert(zoomId)
            }
            if showSource {
                var sy = bodyTop + diagramH + 6
                ctx.addRect(CGRect(x: cardRect.minX + 10, y: CGFloat(sy - 4), width: cardRect.width - 20, height: 0.75),
                            fill: palette.line, opacity: alpha, clipPt: clip, layer: .cards)
                let highlighted = ZeroKitCodeHighlighter.highlight(lines: srcLines, language: "mermaid")
                for spans in highlighted {
                    var sx = Float(cardRect.minX) + 12
                    for sp in spans {
                        sx += ctx.drawText(sp.text, xPt: sx, yPt: sy, role: .mono, sizePt: CGFloat(11.5 * zoom),
                                           color: syntaxColor(for: sp.role, palette: palette), opacity: alpha, clipPt: clip, layer: .cards)
                    }
                    sy += 16.0 * zoom
                }
            }
        } else if let errorMsg {
            ctx.drawText("Diagram fallback (\(errorMsg))", xPt: Float(cardRect.minX) + 12, yPt: bodyTop + 2,
                         role: .regular, sizePt: 11, color: palette.danger, opacity: alpha, clipPt: clip, layer: .cards)
            var sy = bodyTop + 22
            for line in srcLines {
                ctx.drawText(line, xPt: Float(cardRect.minX) + 12, yPt: sy, role: .mono, sizePt: CGFloat(11.5 * zoom),
                             color: palette.textPrimary, opacity: alpha, maxWidthPt: CGFloat(widthPt - 24), clipPt: clip, layer: .cards)
                sy += 16.5 * zoom
            }
        } else {
            ctx.drawText("Rendering Mermaid diagram…", xPt: Float(cardRect.minX) + 12, yPt: bodyTop + 24,
                         role: .regular, sizePt: 12, color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
        }

        registerSelectableLine(SelectableLine(blockID: blockID, blockIndex: blockIndex, lineOrdinal: lineOrd,
                                              text: source, rectPt: cardRect, role: .mono, sizePt: 12), addsIBeamZone: false)
        lineOrd += 1
        return totalH + 4
    }

    private func drawMathBlock(
        tex: String,
        blockKey: String,
        blockID: String,
        blockIndex: Int,
        lineOrd: inout Int,
        xPt: Float,
        yPt: Float,
        widthPt: Float,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float
    ) -> Float {
        let st = ZeroKitRichBlockRasterizer.shared.mathState(
            tex: tex,
            display: true,
            colorHex: palette.textPrimaryHex,
            fontSizePt: 14.5 * zoom
        ) { [weak self] in
            self?.notifyAsyncAssetResolved()
        }

        let boxH: Float
        let boxRect: CGRect
        switch st {
        case .ready(let asset):
            boxH = Float(asset.pointSize.height) + 16
            boxRect = CGRect(x: CGFloat(xPt), y: CGFloat(yPt + 2), width: CGFloat(widthPt), height: CGFloat(boxH))
            ctx.addRect(boxRect, radiusPt: 8, fill: palette.codeBg.withAlpha(0.45), border: palette.line.withAlpha(0.6),
                        borderWidthPt: 0.5, opacity: alpha, clipPt: clip, layer: .cards)

            let zoneId = "math:\(blockKey)"
            let contentW = Float(asset.pointSize.width)
            let availW = max(80, widthPt - 20)
            let maxScrollX = max(0, contentW - availW)
            if maxScrollX > 2 {
                horizontalMaxOffsets[zoneId] = maxScrollX
                ctx.registerScrollZone(id: zoneId, rectPt: boxRect, isHorizontal: true)
            }
            let scrollX = min(maxScrollX, horizontalOffsets[zoneId] ?? 0)
            let drawX = maxScrollX > 2 ? CGFloat(xPt + 10 - scrollX) : (boxRect.midX - asset.pointSize.width * 0.5)
            let dest = CGRect(x: drawX, y: boxRect.minY + 8, width: asset.pointSize.width, height: asset.pointSize.height)
            let mathClip = boxRect.insetBy(dx: 6, dy: 2).intersection(clip)
            let texKey = "math:D:\(Int((14.5 * zoom).rounded())):\(palette.textPrimaryHex):\(tex.hashValue)"
            if let mtlTex = texture(forKey: texKey, asset: asset) {
                ctx.addIconSprite(dest, texture: mtlTex, opacity: alpha, clipPt: mathClip, layer: .cards)
            }
        default:
            boxH = 34 * zoom
            boxRect = CGRect(x: CGFloat(xPt), y: CGFloat(yPt + 2), width: CGFloat(widthPt), height: CGFloat(boxH))
            ctx.addRect(boxRect, radiusPt: 8, fill: palette.codeBg.withAlpha(0.45), border: palette.line.withAlpha(0.6),
                        borderWidthPt: 0.5, opacity: alpha, clipPt: clip, layer: .cards)
            let fallback = ZeroKitRichBlockRasterizer.prettifyTeXFallback(tex)
            ctx.drawText(fallback, xPt: xPt + 12, yPt: Float(boxRect.midY) - 7, role: .serifMedium,
                         sizePt: CGFloat(13.5 * zoom), color: palette.textPrimary, opacity: alpha,
                         maxWidthPt: CGFloat(widthPt - 24), clipPt: clip, layer: .cards)
        }

        let hitId = "latex:\(blockKey)"
        latexCopyBodies[hitId] = "$$\n\(tex)\n$$"
        ctx.registerHit(HitRegion(id: hitId, rectPt: boxRect, clipRectPt: clip, zOrder: 4, role: .group, label: "Math formula"))
        registerSelectableLine(SelectableLine(blockID: blockID, blockIndex: blockIndex, lineOrdinal: lineOrd,
                                              text: "$$\(tex)$$", rectPt: boxRect, role: .mono, sizePt: 12))
        lineOrd += 1
        return boxH + 6
    }

    private func drawImageBlock(
        source: ZeroKitMarkdown.ImageSource,
        alt: String,
        hitId: String,
        xPt: Float,
        yPt: Float,
        widthPt: Float,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float
    ) -> Float {
        if case .remoteURL(let url, let host, _) = source {
            let label = "Image: \(host.isEmpty ? url : host)"
            let w = Float(ctx.atlas.measureWidth(text: label, role: .medium, sizePt: 12)) + 26
            let pill = CGRect(x: CGFloat(xPt), y: CGFloat(yPt), width: CGFloat(min(widthPt, w)), height: 26)
            ctx.addRect(pill, radiusPt: 7, fill: palette.codeBg, border: palette.line, borderWidthPt: 0.75, opacity: alpha, clipPt: clip, layer: .cards)
            _ = ctx.drawSymbol("photo", centerXPt: Float(pill.minX) + 13, centerYPt: Float(pill.midY), pointSize: 11,
                               role: .medium, color: palette.link, opacity: alpha, clipPt: clip, layer: .cards)
            ctx.drawText(label, xPt: Float(pill.minX) + 24, yPt: Float(pill.midY) - 7, role: .medium, sizePt: 12,
                         color: palette.link, opacity: alpha, maxWidthPt: max(40, pill.width - 30), clipPt: clip, layer: .cards)
            actionLinks[hitId] = url
            ctx.registerHit(HitRegion(id: hitId, rectPt: pill, clipRectPt: clip, zOrder: 6, role: .link, label: label))
            interactiveHitIds.insert(hitId)
            return 30
        }

        let st = ZeroKitImageStore.shared.state(for: source, machineId: machineId, paneId: paneId, session: session, model: model) { [weak self] in
            self?.notifyAsyncAssetResolved()
        }

        switch st {
        case .loading:
            let box = CGRect(x: CGFloat(xPt), y: CGFloat(yPt), width: min(280, CGFloat(widthPt)), height: 140)
            ctx.addRect(box, radiusPt: Float(DesignTokens.Radius.image), fill: palette.codeBg, border: palette.line,
                        borderWidthPt: 0.75, opacity: alpha, clipPt: clip, layer: .cards)
            ctx.drawText("Loading image…", xPt: Float(box.minX) + 12, yPt: Float(box.midY) - 7, role: .regular, sizePt: 12,
                         color: palette.textSecondary, opacity: alpha, clipPt: clip, layer: .cards)
            return 140

        case .failed(let reason):
            let box = CGRect(x: CGFloat(xPt), y: CGFloat(yPt), width: min(280, CGFloat(widthPt)), height: 30)
            ctx.addRect(box, radiusPt: 6, fill: palette.codeBg, border: palette.line, borderWidthPt: 0.5, opacity: alpha, clipPt: clip, layer: .cards)
            ctx.drawText("\(alt.isEmpty ? "Image" : alt) · \(reason)", xPt: Float(box.minX) + 10, yPt: Float(box.midY) - 7,
                         role: .regular, sizePt: 11.5, color: palette.textSecondary, opacity: alpha, maxWidthPt: box.width - 20, clipPt: clip, layer: .cards)
            return 34

        case .ready(let asset):
            let fit = fittedImageSize(asset.pointSize, maxWidthPt: widthPt, maxHeightPt: 320)
            let rect = CGRect(x: CGFloat(xPt), y: CGFloat(yPt), width: fit.width, height: fit.height)
            let texKey = "img:\(asset.suggestedName):\(asset.cgImage.width)x\(asset.cgImage.height):\(source.hashValue)"
            if let tex = texture(forKey: texKey, asset: asset) {
                ctx.addCard(
                    rect,
                    radiusPt: Float(DesignTokens.Radius.image),
                    border: palette.line,
                    borderWidthPt: 0.75,
                    tint: .zero,
                    shadowStrength: 0.15,
                    rgbaTexture: tex,
                    uvRectOverride: SIMD4<Float>(0, 0, 1, 1),
                    opacity: alpha,
                    clipPt: clip,
                    layer: .cards
                )
            }
            mediaAssetsByHitId[hitId] = asset
            mediaHitIds.insert(hitId)
            ctx.registerHit(HitRegion(id: hitId, rectPt: rect, clipRectPt: clip, zOrder: 6, role: .image, label: alt.isEmpty ? "Image" : alt))
            interactiveHitIds.insert(hitId)
            return Float(fit.height)
        }
    }

    // MARK: - GFM Table Layout & Rendering

    private struct TableLayout {
        let colWidths: [Float]
        let rowHeights: [Float]
        let headerHeight: Float
        let totalWidth: Float
        let totalHeight: Float
        let wrappedHeaders: [[WrappedInlineLine]]
        let wrappedRows: [[[WrappedInlineLine]]]
    }

    private func measureTableLayout(
        headers: [[ZeroKitMarkdown.InlineNode]],
        rows: [[[ZeroKitMarkdown.InlineNode]]],
        blockKey: String,
        availableWidth: Float,
        zoom: Float,
        palette: ResolvedColors,
        atlas: GlyphAtlas?
    ) -> TableLayout {
        let widthInt = max(120, Int(availableWidth.rounded()))
        let cacheKey = TableCacheKey(
            blockKey: blockKey,
            widthInt: widthInt,
            zoomPercent: zoomPercent,
            isDark: !palette.isLight,
            assetGen: assetGeneration,
            headerCount: headers.count,
            rowCount: rows.count
        )
        if let cached = tableLayoutCache[cacheKey] {
            return cached
        }

        let cols = max(1, headers.count)
        let sz = CGFloat(12.5 * zoom)
        var colWidths = Array(repeating: Float(64), count: cols)

        func naturalWidth(_ nodes: [ZeroKitMarkdown.InlineNode], bold: Bool) -> Float {
            var w: Float = 0
            for n in nodes {
                switch n {
                case .text(let s, var st):
                    if bold { st.isBold = true }
                    w += measureInlineTextWidth(s, style: st, sizePt: sz, atlas: atlas, leadingIcon: st.target.flatMap(linkLeadingIcon(for:)))
                case .inlineMath(let tex, _):
                    let m = measureInlineMath(tex: tex, raw: tex, sizePt: sz, palette: palette)
                    w += m.width
                case .inlineLocalImage(_, let alt):
                    w += Float(atlas?.measureWidth(text: alt.isEmpty ? "image" : alt, role: .medium, sizePt: sz) ?? 48)
                }
            }
            return w
        }

        for c in 0..<cols {
            colWidths[c] = max(colWidths[c], min(280, naturalWidth(headers[c], bold: true) + 20))
        }
        for r in rows {
            for c in 0..<min(cols, r.count) {
                colWidths[c] = max(colWidths[c], min(300, naturalWidth(r[c], bold: false) + 20))
            }
        }

        var totalW = colWidths.reduce(0, +)
        if totalW < availableWidth && cols > 0 {
            let extra = (availableWidth - totalW) / Float(cols)
            for c in 0..<cols { colWidths[c] += extra }
            totalW = availableWidth
        }

        func wrapCell(_ nodes: [ZeroKitMarkdown.InlineNode], colW: Float, bold: Bool) -> ([WrappedInlineLine], Float) {
            let styled = bold ? nodes.map { n -> ZeroKitMarkdown.InlineNode in
                if case .text(let s, var st) = n { st.isBold = true; return .text(s, st) }
                return n
            } : nodes
            let wrapped = wrapInlineNodes(styled, widthPt: max(40, colW - 18), sizePt: sz, palette: palette, atlas: atlas, lineHeight: 17.5 * zoom)
            let h = max(28, wrapped.reduce(0) { $0 + $1.heightPt } + 12)
            return (wrapped, h)
        }

        var headerH: Float = 30
        var wrappedHeaders: [[WrappedInlineLine]] = []
        wrappedHeaders.reserveCapacity(cols)
        for c in 0..<cols {
            let (wrapped, ch) = wrapCell(headers[c], colW: colWidths[c], bold: true)
            wrappedHeaders.append(wrapped)
            headerH = max(headerH, ch)
        }
        var rowHeights: [Float] = []
        rowHeights.reserveCapacity(rows.count)
        var wrappedRows: [[[WrappedInlineLine]]] = []
        wrappedRows.reserveCapacity(rows.count)
        for r in rows {
            var rh: Float = 28
            var rowCells: [[WrappedInlineLine]] = []
            rowCells.reserveCapacity(cols)
            for c in 0..<min(cols, r.count) {
                let (wrapped, ch) = wrapCell(r[c], colW: colWidths[c], bold: false)
                rowCells.append(wrapped)
                rh = max(rh, ch)
            }
            wrappedRows.append(rowCells)
            rowHeights.append(rh)
        }
        let totalH = headerH + rowHeights.reduce(0, +)
        let result = TableLayout(
            colWidths: colWidths,
            rowHeights: rowHeights,
            headerHeight: headerH,
            totalWidth: totalW,
            totalHeight: totalH,
            wrappedHeaders: wrappedHeaders,
            wrappedRows: wrappedRows
        )
        tableLayoutCache[cacheKey] = result
        return result
    }

    private func drawTableBlock(
        headers: [[ZeroKitMarkdown.InlineNode]],
        alignments: [ZeroKitMarkdown.TableAlignment],
        rows: [[[ZeroKitMarkdown.InlineNode]]],
        zoneId: String,
        blockKey: String,
        blockID: String,
        blockIndex: Int,
        lineOrd: inout Int,
        xPt: Float,
        yPt: Float,
        widthPt: Float,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float,
        hoveredID: String?
    ) -> Float {
        let layout = measureTableLayout(headers: headers, rows: rows, blockKey: blockKey, availableWidth: widthPt, zoom: zoom, palette: palette, atlas: ctx.atlas)
        let boxW = min(widthPt, layout.totalWidth)
        let tableRect = CGRect(x: CGFloat(xPt), y: CGFloat(yPt + 2), width: CGFloat(boxW), height: CGFloat(layout.totalHeight))
        ctx.addRect(tableRect, radiusPt: Float(DesignTokens.Radius.codeBlock), fill: palette.codeBg.withAlpha(0.28),
                    border: palette.line, borderWidthPt: 0.75, opacity: alpha, continuous: true, clipPt: clip, layer: .cards)

        let maxScrollX = max(0, layout.totalWidth - widthPt)
        if maxScrollX > 2 {
            horizontalMaxOffsets[zoneId] = maxScrollX
            ctx.registerScrollZone(id: zoneId, rectPt: tableRect, isHorizontal: true)
        }
        let scrollX = min(maxScrollX, horizontalOffsets[zoneId] ?? 0)
        let tableClip = tableRect.insetBy(dx: 1, dy: 1).intersection(clip)
        let sz = CGFloat(12.5 * zoom)

        // Header background
        let headerRect = CGRect(x: tableRect.minX, y: tableRect.minY, width: tableRect.width, height: CGFloat(layout.headerHeight))
        ctx.addRect(headerRect, radiusPt: 0, fill: palette.codeBg, opacity: alpha, clipPt: tableClip, layer: .cards)

        func drawWrappedCells(_ cells: [[WrappedInlineLine]], rowY: Float, rowH: Float) {
            var cx = xPt - scrollX
            for c in 0..<layout.colWidths.count {
                let cw = layout.colWidths[c]
                if c > 0 {
                    ctx.addRect(CGRect(x: CGFloat(cx), y: CGFloat(rowY), width: 0.75, height: CGFloat(rowH)),
                                fill: palette.line, opacity: alpha, clipPt: tableClip, layer: .cards)
                }
                if c < cells.count {
                    let wrapped = cells[c]
                    var cellY = rowY + 6
                    let align = c < alignments.count ? alignments[c] : .leading
                    for wLine in wrapped {
                        let padX: Float = switch align {
                        case .leading: 9
                        case .center: max(9, (cw - wLine.widthPt) * 0.5)
                        case .trailing: max(9, cw - wLine.widthPt - 9)
                        }
                        drawWrappedInlineLine(wLine, blockID: blockID, blockIndex: blockIndex, lineOrd: &lineOrd,
                                              xPt: cx + padX, yPt: cellY, sizePt: sz, alpha: alpha, ctx: ctx, clip: tableClip, palette: palette, hoveredID: hoveredID)
                        cellY += wLine.heightPt
                    }
                }
                cx += cw
            }
        }

        drawWrappedCells(layout.wrappedHeaders, rowY: Float(tableRect.minY), rowH: layout.headerHeight)
        var ry = Float(tableRect.minY) + layout.headerHeight
        ctx.addRect(CGRect(x: tableRect.minX, y: CGFloat(ry), width: tableRect.width, height: 0.75),
                    fill: palette.line, opacity: alpha, clipPt: tableClip, layer: .cards)
        for (rIdx, wrappedRow) in layout.wrappedRows.enumerated() {
            let rh = layout.rowHeights[rIdx]
            if rIdx > 0 {
                ctx.addRect(CGRect(x: tableRect.minX, y: CGFloat(ry), width: tableRect.width, height: 0.75),
                            fill: palette.line, opacity: alpha, clipPt: tableClip, layer: .cards)
            }
            drawWrappedCells(wrappedRow, rowY: ry, rowH: rh)
            ry += rh
        }

        return layout.totalHeight + 8
    }

    // MARK: - Inline Wrapping & Drawing

    private enum InlineSegment {
        case text(String, ZeroKitMarkdown.InlineStyle, Float, leadingIcon: String?, coalesced: Bool)
        case math(tex: String, raw: String, asset: ZeroKitRasterAsset?, widthPt: Float, heightPt: Float)
    }

    private struct WrappedInlineLine {
        let segments: [InlineSegment]
        let widthPt: Float
        let heightPt: Float
    }

    private func linkLeadingIcon(for target: ZeroKitMarkdown.InlineTarget) -> String {
        switch target {
        case .herdr:
            return "rectangle.split.2x1"
        case .remoteImage:
            return "photo"
        case .link(let url):
            switch ZeroKitMarkdown.classifyLink(url) {
            case .web?: return "globe"
            case .local?: return "display"
            case nil: return "display"
            }
        }
    }

    private func leadingIconAdvance(icon: String?, fontSize: CGFloat) -> Float {
        guard icon != nil else { return 0 }
        return Float(max(9.5, fontSize * 0.88)) + 3.5
    }

    private func measureInlineTextWidth(
        _ text: String,
        style: ZeroKitMarkdown.InlineStyle,
        sizePt: CGFloat,
        atlas: GlyphAtlas?,
        leadingIcon: String? = nil
    ) -> Float {
        let (role, sz, inset) = fontMetrics(for: style, baseSize: sizePt)
        let w = Float(atlas?.measureWidth(text: text, role: role, sizePt: sz) ?? CGFloat(text.count) * 7.2)
        return w + inset * 2 + leadingIconAdvance(icon: leadingIcon, fontSize: sz)
    }

    private func fontMetrics(for style: ZeroKitMarkdown.InlineStyle, baseSize: CGFloat) -> (FontRole, CGFloat, Float) {
        if style.isCode {
            return (.monoMedium, max(10, baseSize - 1.5), 4)
        }
        if case .remoteImage = style.target {
            return (.medium, max(10, baseSize - 1.0), 6)
        }
        if style.isBold && style.isItalic {
            return (.bold, baseSize, 0)
        }
        if style.isBold {
            return (.semibold, baseSize, 0)
        }
        if style.isItalic {
            return (.italic, baseSize, 0)
        }
        if style.target != nil {
            return (.medium, baseSize, 0)
        }
        return (.regular, baseSize, 0)
    }

    private func measureInlineMath(tex: String, raw: String, sizePt: CGFloat, palette: ResolvedColors) -> (asset: ZeroKitRasterAsset?, width: Float, height: Float) {
        let st = ZeroKitRichBlockRasterizer.shared.mathState(
            tex: tex,
            display: false,
            colorHex: palette.textPrimaryHex,
            fontSizePt: Float(sizePt)
        ) { [weak self] in
            self?.notifyAsyncAssetResolved()
        }
        if case .ready(let asset) = st {
            return (asset, Float(asset.pointSize.width) + 4, Float(asset.pointSize.height) + 2)
        }
        let fallback = ZeroKitRichBlockRasterizer.prettifyTeXFallback(tex)
        let w = Float(lastAtlas?.measureWidth(text: fallback, role: .serifMedium, sizePt: sizePt) ?? CGFloat(fallback.count) * 7.2) + 8
        return (nil, w, Float(sizePt) * 1.4)
    }

    private func splitWrapUnits(_ text: String, isCode: Bool) -> [String] {
        var out: [String] = []
        var cur = ""
        for ch in text {
            cur.append(ch)
            let isCJK = ch.unicodeScalars.first.map {
                (0x4E00...0x9FFF).contains($0.value) ||
                (0x3400...0x4DBF).contains($0.value) ||
                (0x3000...0x303F).contains($0.value) ||
                (0xFF00...0xFFEF).contains($0.value)
            } ?? false
            let isCodeSep = isCode && "/:;,-_?&=\\.".contains(ch)
            if ch == " " || ch == "\t" || isCJK || isCodeSep {
                out.append(cur)
                cur.removeAll(keepingCapacity: true)
            }
        }
        if !cur.isEmpty {
            out.append(cur)
        }
        return out
    }

    private func sliceStringToFit(
        _ str: String,
        style: ZeroKitMarkdown.InlineStyle,
        maxWidth: Float,
        sizePt: CGFloat,
        atlas: GlyphAtlas?,
        leadingIcon: String?
    ) -> [(String, Float, String?)] {
        guard !str.isEmpty else { return [] }
        let chars = Array(str)
        var pieces: [(String, Float, String?)] = []
        var startIdx = 0
        var icon = leadingIcon
        while startIdx < chars.count {
            let remainingStr = String(chars[startIdx...])
            let fullW = measureInlineTextWidth(remainingStr, style: style, sizePt: sizePt, atlas: atlas, leadingIcon: icon)
            if fullW <= maxWidth {
                pieces.append((remainingStr, fullW, icon))
                break
            }
            var bestIdx = startIdx + 1
            var bestW = measureInlineTextWidth(String(chars[startIdx..<bestIdx]), style: style, sizePt: sizePt, atlas: atlas, leadingIcon: icon)
            var lo = startIdx + 2
            var hi = chars.count
            while lo <= hi {
                let mid = (lo + hi) / 2
                let w = measureInlineTextWidth(String(chars[startIdx..<mid]), style: style, sizePt: sizePt, atlas: atlas, leadingIcon: icon)
                if w <= maxWidth {
                    bestIdx = mid
                    bestW = w
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            let chunk = String(chars[startIdx..<bestIdx])
            pieces.append((chunk, bestW, icon))
            icon = nil
            startIdx = bestIdx
        }
        return pieces
    }

    private func makeFinalizedLine(segments: [InlineSegment], heightPt: Float, sizePt: CGFloat, atlas: GlyphAtlas?) -> WrappedInlineLine {
        guard let atlas else {
            let w = segments.reduce(Float(0)) { acc, seg in
                switch seg {
                case .text(_, _, let sw, _, _): return acc + sw
                case .math(_, _, _, let mw, _): return acc + mw
                }
            }
            return WrappedInlineLine(segments: segments, widthPt: w, heightPt: heightPt)
        }
        var fixed: [InlineSegment] = []
        fixed.reserveCapacity(segments.count)
        var totalW: Float = 0
        for seg in segments {
            switch seg {
            case .text(let str, let st, let sw, let icon, let coalesced):
                let exactW = coalesced
                    ? measureInlineTextWidth(str, style: st, sizePt: sizePt, atlas: atlas, leadingIcon: icon)
                    : sw
                fixed.append(.text(str, st, exactW, leadingIcon: icon, coalesced: false))
                totalW += exactW
            case .math(_, _, _, let mw, _):
                fixed.append(seg)
                totalW += mw
            }
        }
        return WrappedInlineLine(segments: fixed, widthPt: totalW, heightPt: heightPt)
    }

    private func appendInlinePiece(
        _ text: String,
        style: ZeroKitMarkdown.InlineStyle,
        leadingIcon: String?,
        width: Float,
        lineHeight: Float,
        into curSegs: inout [InlineSegment],
        curW: inout Float,
        curH: inout Float,
        maxW: Float,
        sizePt: CGFloat,
        atlas: GlyphAtlas?,
        lines: inout [WrappedInlineLine]
    ) {
        if !curSegs.isEmpty && curW + width > maxW {
            lines.append(makeFinalizedLine(segments: curSegs, heightPt: curH, sizePt: sizePt, atlas: atlas))
            curSegs.removeAll(keepingCapacity: true)
            curW = 0
            curH = lineHeight
        }
        if width > maxW {
            let sliced = sliceStringToFit(text, style: style, maxWidth: maxW, sizePt: sizePt, atlas: atlas, leadingIcon: leadingIcon)
            for (sIdx, piece) in sliced.enumerated() {
                if sIdx > 0 || (!curSegs.isEmpty && curW + piece.1 > maxW) {
                    if !curSegs.isEmpty {
                        lines.append(makeFinalizedLine(segments: curSegs, heightPt: curH, sizePt: sizePt, atlas: atlas))
                    }
                    curSegs.removeAll(keepingCapacity: true)
                    curW = 0
                    curH = lineHeight
                }
                curSegs.append(.text(piece.0, style, piece.1, leadingIcon: piece.2, coalesced: false))
                curW += piece.1
            }
            return
        }
        // Coalesce consecutive same-style spans in O(1) without O(L^2) CoreText line re-creation.
        if let last = curSegs.last, case .text(let prevStr, let prevStyle, let prevW, let prevIcon, _) = last,
           prevStyle == style && leadingIcon == nil {
            let (_, _, inset) = fontMetrics(for: style, baseSize: sizePt)
            let estCombW = max(prevW, prevW + width - inset * 2)
            let lineWWithoutLast = curW - prevW
            if curSegs.count == 1 || (lineWWithoutLast + estCombW) <= maxW {
                let bothAsciiCode = style.isCode
                    && prevStr.utf8.allSatisfy({ $0 < 128 })
                    && text.utf8.allSatisfy({ $0 < 128 })
                curSegs[curSegs.count - 1] = .text(prevStr + text, style, estCombW, leadingIcon: prevIcon, coalesced: !bothAsciiCode)
                curW = lineWWithoutLast + estCombW
                return
            }
        }
        curSegs.append(.text(text, style, width, leadingIcon: leadingIcon, coalesced: false))
        curW += width
    }

    private func fitPrefixUnits(_ units: [String], startIndex: Int, style: ZeroKitMarkdown.InlineStyle, maxWidth: Float, sizePt: CGFloat, atlas: GlyphAtlas?) -> (endIndex: Int, text: String, width: Float) {
        var lo = startIndex + 1
        var hi = units.count
        var bestEnd = startIndex
        var bestText = ""
        var bestW: Float = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            let cand = units[startIndex..<mid].joined()
            let w = measureInlineTextWidth(cand, style: style, sizePt: sizePt, atlas: atlas, leadingIcon: nil)
            if w <= maxWidth {
                bestEnd = mid
                bestText = cand
                bestW = w
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return (bestEnd, bestText, bestW)
    }

    private func wrapInlineNodes(
        _ nodes: [ZeroKitMarkdown.InlineNode],
        widthPt: Float,
        sizePt: CGFloat,
        palette: ResolvedColors,
        atlas: GlyphAtlas?,
        lineHeight: Float
    ) -> [WrappedInlineLine] {
        let maxW = max(80, widthPt)
        var lines: [WrappedInlineLine] = []
        var curSegs: [InlineSegment] = []
        var curW: Float = 0
        var curH: Float = lineHeight

        for node in nodes {
            switch node {
            case .text(let s, let style):
                guard !s.isEmpty else { continue }
                let icon = style.target.flatMap(linkLeadingIcon(for:))
                let minEstW = Float(s.utf16.count) * Float(sizePt) * 0.44
                let fullW: Float? = (!s.contains("\n") && minEstW <= maxW)
                    ? measureInlineTextWidth(s, style: style, sizePt: sizePt, atlas: atlas, leadingIcon: icon)
                    : nil
                if let fullW, (curW + fullW <= maxW || (curW > 0 && fullW <= maxW * 0.72)) {
                    appendInlinePiece(s, style: style, leadingIcon: icon, width: fullW, lineHeight: lineHeight,
                                      into: &curSegs, curW: &curW, curH: &curH, maxW: maxW, sizePt: sizePt, atlas: atlas, lines: &lines)
                } else if style.isCode || style.target != nil {
                    let units = splitWrapUnits(s, isCode: true)
                    var pendingIcon = icon
                    for u in units {
                        let uw = measureInlineTextWidth(u, style: style, sizePt: sizePt, atlas: atlas, leadingIcon: pendingIcon)
                        appendInlinePiece(u, style: style, leadingIcon: pendingIcon, width: uw, lineHeight: lineHeight,
                                          into: &curSegs, curW: &curW, curH: &curH, maxW: maxW, sizePt: sizePt, atlas: atlas, lines: &lines)
                        pendingIcon = nil
                    }
                } else if let atlas, !s.contains("\n") {
                    var rest = s
                    if !curSegs.isEmpty {
                        let remW = maxW - curW
                        if remW >= 40 {
                            let units = splitWrapUnits(s, isCode: false)
                            let fit = fitPrefixUnits(units, startIndex: 0, style: style, maxWidth: remW, sizePt: sizePt, atlas: atlas)
                            if fit.endIndex > 0 {
                                appendInlinePiece(fit.text, style: style, leadingIcon: nil, width: fit.width, lineHeight: lineHeight,
                                                  into: &curSegs, curW: &curW, curH: &curH, maxW: maxW, sizePt: sizePt, atlas: atlas, lines: &lines)
                                rest = units[fit.endIndex...].joined()
                            }
                        }
                        if !rest.isEmpty && !curSegs.isEmpty {
                            lines.append(makeFinalizedLine(segments: curSegs, heightPt: curH, sizePt: sizePt, atlas: atlas))
                            curSegs.removeAll(keepingCapacity: true)
                            curW = 0
                            curH = lineHeight
                        }
                    }
                    if !rest.isEmpty {
                        let (role, sz, _) = fontMetrics(for: style, baseSize: sizePt)
                        let wrappedTexts = atlas.wrapLines(text: rest, role: role, sizePt: sz, maxWidthPt: CGFloat(maxW)).map(\.text)
                        if wrappedTexts.isEmpty {
                            let rw = Float(atlas.measureWidth(text: rest, role: role, sizePt: sz))
                            appendInlinePiece(rest, style: style, leadingIcon: nil, width: rw, lineHeight: lineHeight,
                                              into: &curSegs, curW: &curW, curH: &curH, maxW: maxW, sizePt: sizePt, atlas: atlas, lines: &lines)
                        } else {
                            for (wIdx, wText) in wrappedTexts.enumerated() {
                                let lw = Float(atlas.measureWidth(text: wText, role: role, sizePt: sz))
                                if wIdx + 1 < wrappedTexts.count {
                                    lines.append(WrappedInlineLine(segments: [.text(wText, style, lw, leadingIcon: nil, coalesced: false)], widthPt: lw, heightPt: max(curH, lineHeight)))
                                    curSegs.removeAll(keepingCapacity: true)
                                    curW = 0
                                    curH = lineHeight
                                } else if !wText.isEmpty {
                                    curSegs.append(.text(wText, style, lw, leadingIcon: nil, coalesced: false))
                                    curW = lw
                                }
                            }
                        }
                    }
                } else {
                    let units = splitWrapUnits(s, isCode: false)
                    for u in units {
                        let uw = measureInlineTextWidth(u, style: style, sizePt: sizePt, atlas: atlas, leadingIcon: nil)
                        appendInlinePiece(u, style: style, leadingIcon: nil, width: uw, lineHeight: lineHeight,
                                          into: &curSegs, curW: &curW, curH: &curH, maxW: maxW, sizePt: sizePt, atlas: atlas, lines: &lines)
                    }
                }

            case .inlineMath(let tex, let raw):
                let m = measureInlineMath(tex: tex, raw: raw, sizePt: sizePt, palette: palette)
                let ah = max(lineHeight, m.height + 4)
                if !curSegs.isEmpty && curW + m.width > maxW {
                    lines.append(makeFinalizedLine(segments: curSegs, heightPt: curH, sizePt: sizePt, atlas: atlas))
                    curSegs = []
                    curW = 0
                    curH = lineHeight
                }
                curSegs.append(.math(tex: tex, raw: raw, asset: m.asset, widthPt: m.width, heightPt: m.height))
                curW += m.width
                curH = max(curH, ah)

            case .inlineLocalImage(let path, let alt):
                let label = alt.isEmpty ? (path as NSString).lastPathComponent : alt
                var st = ZeroKitMarkdown.InlineStyle()
                st.target = .link(url: path)
                let icon = "display"
                let w = measureInlineTextWidth(label, style: st, sizePt: sizePt, atlas: atlas, leadingIcon: icon)
                appendInlinePiece(label, style: st, leadingIcon: icon, width: w, lineHeight: lineHeight,
                                  into: &curSegs, curW: &curW, curH: &curH, maxW: maxW, sizePt: sizePt, atlas: atlas, lines: &lines)
            }
        }

        if !curSegs.isEmpty {
            lines.append(makeFinalizedLine(segments: curSegs, heightPt: curH, sizePt: sizePt, atlas: atlas))
        }
        return lines.isEmpty ? [WrappedInlineLine(segments: [], widthPt: 0, heightPt: lineHeight)] : lines
    }

    private func drawWrappedInlineLine(
        _ line: WrappedInlineLine,
        blockID: String,
        blockIndex: Int,
        lineOrd: inout Int,
        xPt: Float,
        yPt: Float,
        sizePt: CGFloat,
        alpha: Float,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        hoveredID: String?
    ) {
        var cx = xPt
        var selRuns: [SelectableRun] = []
        var fullPlain = ""

        for (idx, seg) in line.segments.enumerated() {
            switch seg {
            case .text(let str, let style, let totalW, let leadingIcon, _):
                let (role, sz, inset) = fontMetrics(for: style, baseSize: sizePt)
                let col: SIMD4<Float> = style.target != nil ? palette.link : (style.isStrikethrough ? palette.textSecondary : palette.textPrimary)

                if style.isCode {
                    let chipRect = CGRect(x: CGFloat(cx), y: CGFloat(yPt + 1), width: CGFloat(totalW), height: CGFloat(line.heightPt - 3))
                    ctx.addRect(chipRect, radiusPt: Float(DesignTokens.Radius.inlineCode), fill: palette.codeBg,
                                border: palette.line, borderWidthPt: 0.5, opacity: alpha, clipPt: clip, layer: .cards)
                } else if case .remoteImage = style.target {
                    let chipRect = CGRect(x: CGFloat(cx), y: CGFloat(yPt + 1), width: CGFloat(totalW), height: CGFloat(line.heightPt - 3))
                    ctx.addRect(chipRect, radiusPt: 6, fill: palette.codeBg, border: palette.line, borderWidthPt: 0.6,
                                opacity: alpha, clipPt: clip, layer: .cards)
                }

                if let target = style.target {
                    let linkRect = CGRect(x: CGFloat(cx), y: CGFloat(yPt), width: CGFloat(totalW), height: CGFloat(line.heightPt))
                    let hitId: String
                    switch target {
                    case .link(let url), .remoteImage(let url, _, _):
                        hitId = "link:\(blockID):\(lineOrd):\(idx)"
                        actionLinks[hitId] = url
                    case .herdr(let addr):
                        hitId = "herdr:\(blockID):\(lineOrd):\(idx)"
                        actionHerdr[hitId] = addr
                    }
                    ctx.registerHit(HitRegion(id: hitId, rectPt: linkRect, clipRectPt: clip, zOrder: 6, role: .link, label: str))
                    interactiveHitIds.insert(hitId)
                    let isHov = hoveredID == hitId
                    ctx.addRect(CGRect(x: CGFloat(cx), y: CGFloat(yPt + line.heightPt - 2), width: CGFloat(totalW), height: isHov ? 1.15 : 0.8),
                                fill: palette.link.withAlpha(isHov ? 1.0 : 0.55), opacity: alpha, clipPt: clip, layer: .cards)
                }

                let iconAdv = leadingIconAdvance(icon: leadingIcon, fontSize: sz)
                if let leadingIcon {
                    let symSz = max(9.5, sz * 0.82)
                    _ = ctx.drawSymbol(
                        leadingIcon,
                        centerXPt: cx + inset + Float(symSz) * 0.5,
                        centerYPt: yPt + line.heightPt * 0.48,
                        pointSize: symSz,
                        role: .medium,
                        color: col,
                        opacity: alpha,
                        clipPt: clip,
                        layer: .cards
                    )
                }

                let textY = yPt + max(1, (line.heightPt - Float(sz) * 1.25) * 0.4)
                ctx.drawText(str, xPt: cx + inset + iconAdv, yPt: textY, role: role, sizePt: sz,
                             color: col, opacity: alpha, clipPt: clip, layer: .cards)

                if style.isStrikethrough {
                    ctx.addRect(CGRect(x: CGFloat(cx), y: CGFloat(yPt + line.heightPt * 0.52), width: CGFloat(totalW), height: 1),
                                fill: col, opacity: alpha, clipPt: clip, layer: .cards)
                }

                selRuns.append(SelectableRun(text: str, xOffsetPt: CGFloat(cx - xPt), widthPt: CGFloat(totalW),
                                             textInsetPt: CGFloat(inset + iconAdv), role: role, sizePt: sz))
                fullPlain += str
                cx += totalW

            case .math(let tex, let raw, let asset, let w, let h):
                if let asset {
                    let texKey = "math:I:\(Int(Float(sizePt).rounded())):\(palette.textPrimaryHex):\(tex.hashValue)"
                    let dest = CGRect(x: CGFloat(cx + 2), y: CGFloat(yPt + max(0, (line.heightPt - Float(asset.pointSize.height)) * 0.5)),
                                      width: asset.pointSize.width, height: asset.pointSize.height)
                    if let mtlTex = texture(forKey: texKey, asset: asset) {
                        ctx.addIconSprite(dest, texture: mtlTex, opacity: alpha, clipPt: clip, layer: .cards)
                    }
                    let hitId = "latex:\(blockID):\(lineOrd):\(idx)"
                    latexCopyBodies[hitId] = raw
                    ctx.registerHit(HitRegion(id: hitId, rectPt: dest, clipRectPt: clip, zOrder: 5, role: .group, label: raw))
                } else {
                    let fallback = ZeroKitRichBlockRasterizer.prettifyTeXFallback(tex)
                    let chipRect = CGRect(x: CGFloat(cx), y: CGFloat(yPt + 1), width: CGFloat(w), height: CGFloat(h))
                    ctx.addRect(chipRect, radiusPt: 4, fill: palette.codeBg, opacity: alpha, clipPt: clip, layer: .cards)
                    ctx.drawText(fallback, xPt: cx + 4, yPt: yPt + 2, role: .serifMedium, sizePt: sizePt,
                                 color: palette.textPrimary, opacity: alpha, clipPt: clip, layer: .cards)
                }
                fullPlain += raw
                cx += w
            }
        }

        if !fullPlain.isEmpty {
            registerSelectableLine(SelectableLine(
                blockID: blockID,
                blockIndex: blockIndex,
                lineOrdinal: lineOrd,
                text: fullPlain,
                rectPt: CGRect(x: CGFloat(xPt), y: CGFloat(yPt), width: CGFloat(max(20, cx - xPt)), height: CGFloat(line.heightPt)),
                role: .regular,
                sizePt: sizePt,
                runs: selRuns
            ))
        }
        lineOrd += 1
    }

    // MARK: - Outbox, Requests, Badge, Latest Pill & Scrollbar

    private func drawOutboxRow(
        _ entry: OutboxEntryValue,
        rect: CGRect,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float
    ) {
        let isRefused = entry.receipt == "refused"
        let border = isRefused ? palette.danger : palette.line
        ctx.addRect(rect, radiusPt: 10, fill: palette.codeBg, border: border, borderWidthPt: 0.75, clipPt: clip, layer: .cards)
        let badge = isRefused ? "Refused" : (entry.queue ?? entry.receipt).capitalized
        let badgeColor = isRefused ? palette.danger : palette.link
        let bw = ctx.drawText(badge, xPt: Float(rect.minX) + 12, yPt: Float(rect.midY) - 7, role: .semibold,
                              sizePt: CGFloat(11.5 * zoom), color: badgeColor, clipPt: clip, layer: .cards)
        let body = entry.text ?? entry.message ?? ""
        ctx.drawText(body, xPt: Float(rect.minX) + 20 + bw, yPt: Float(rect.midY) - 7, role: .regular,
                     sizePt: CGFloat(12 * zoom), color: palette.textPrimary, maxWidthPt: max(40, rect.width - CGFloat(bw) - 32),
                     clipPt: clip, layer: .cards)
    }

    private func drawPendingRequest(
        _ req: ZeroKitChatTimeline.PendingRequest,
        rect: CGRect,
        ctx: RenderContext,
        clip: CGRect,
        palette: ResolvedColors,
        zoom: Float,
        hoveredID: String?
    ) {
        ctx.addRect(rect, radiusPt: 12, fill: palette.codeBg, border: palette.link.withAlpha(0.55),
                    borderWidthPt: 1.0, continuous: true, clipPt: clip, layer: .cards)
        let title = [req.title, req.summary].compactMap { $0 }.joined(separator: " · ")
        ctx.drawText(title, xPt: Float(rect.minX) + 14, yPt: Float(rect.minY) + 10, role: .semibold,
                     sizePt: CGFloat(12.5 * zoom), color: palette.textPrimary, maxWidthPt: rect.width - 28, clipPt: clip, layer: .cards)
        var ox = Float(rect.minX) + 14
        let oy = Float(rect.minY) + 34
        for opt in req.options.prefix(4) where !opt.takesText {
            let optId = "req-opt:\(req.id):\(opt.id)"
            let ow = Float(ctx.atlas.measureWidth(text: opt.label, role: .medium, sizePt: 12)) + 20
            let pill = CGRect(x: CGFloat(ox), y: CGFloat(oy), width: CGFloat(ow), height: 24)
            let isAllow = opt.kind?.contains("allow") == true
            let fill = hoveredID == optId ? palette.codeHover : (isAllow ? palette.link.withAlpha(0.20) : palette.codeBg)
            ctx.addRect(pill, radiusPt: 7, fill: fill, border: isAllow ? palette.link : palette.line,
                        borderWidthPt: 0.75, clipPt: clip, layer: .cards)
            ctx.drawText(opt.label, xPt: ox + 10, yPt: oy + 5, role: .medium, sizePt: 12,
                         color: isAllow ? palette.link : palette.textPrimary, clipPt: clip, layer: .cards)
            pendingRequestActions[optId] = (req.id, opt.id)
            ctx.registerHit(HitRegion(id: optId, rectPt: pill, clipRectPt: clip, zOrder: 9, role: .button, label: opt.label))
            interactiveHitIds.insert(optId)
            ox += ow + 8
        }
    }

    private func drawTopStatusBadge(ctx: RenderContext, vpRect: CGRect, palette: ResolvedColors) {
        let isIdle = canvasView?.isDisplayLinkPaused ?? true
        let fps = Int((canvasView?.liveFPS ?? 0).rounded())
        let text = isIdle || fps == 0 ? "ZeroKit Metal · 0 Hz" : "ZeroKit Metal · \(fps) Hz"
        let w = Float(ctx.atlas.measureWidth(text: text, role: .monoMedium, sizePt: 10.5)) + 16
        let badge = CGRect(x: vpRect.maxX - CGFloat(w) - 14, y: vpRect.minY + 8, width: CGFloat(w), height: 20)
        ctx.addLiquidGlass(badge, radiusPt: 10, tint: palette.glassTint, border: palette.line, borderWidthPt: 0.5,
                           opacity: 0.9, clipPt: vpRect, layer: .glassChrome)
        ctx.drawText(text, xPt: Float(badge.minX) + 8, yPt: Float(badge.minY) + 3.5, role: .monoMedium, sizePt: 10.5,
                     color: palette.textSecondary, clipPt: vpRect, layer: .glassChrome)
    }

    private func drawLatestPillIfNeeded(ctx: RenderContext, vpRect: CGRect, palette: ResolvedColors, hoveredID: String?) {
        guard !isAutoFollow && (scroll.maxOffset - scroll.offset) > 24 else { return }
        let label = "↓ Latest"
        let w = Float(ctx.atlas.measureWidth(text: label, role: .semibold, sizePt: 12)) + 24
        let pill = CGRect(x: vpRect.midX - CGFloat(w * 0.5), y: vpRect.maxY - 38, width: CGFloat(w), height: 28)
        let isHover = hoveredID == "latest-pill"
        ctx.addLiquidGlass(pill, radiusPt: 14, tint: isHover ? palette.codeHover : palette.glassTint,
                           border: palette.line, borderWidthPt: 0.75, clipPt: vpRect, layer: .glassChrome)
        ctx.drawText(label, xPt: Float(pill.minX) + 12, yPt: Float(pill.minY) + 6.5, role: .semibold, sizePt: 12,
                     color: palette.textPrimary, clipPt: vpRect, layer: .glassChrome)
        ctx.registerHit(HitRegion(id: "latest-pill", rectPt: pill, clipRectPt: vpRect, zOrder: 20, role: .button, label: "Jump to latest"))
        interactiveHitIds.insert("latest-pill")
    }

    private func drawScrollbarIfNeeded(ctx: RenderContext, vpRect: CGRect, palette: ResolvedColors) {
        guard scroll.maxOffset > 2 else {
            lastScrollbarTrack = .zero
            lastScrollbarThumb = .zero
            return
        }
        let track = CGRect(x: vpRect.maxX - 9, y: vpRect.minY + 34, width: 4, height: max(20, vpRect.height - 46))
        let fracVisible = min(1, Float(vpRect.height) / max(1, totalContentH))
        let thumbH = max(24, Float(track.height) * fracVisible)
        let travel = max(1, Float(track.height) - thumbH)
        let progress = max(0, min(1, scroll.offset / max(1, scroll.maxOffset)))
        let thumb = CGRect(x: track.minX, y: track.minY + CGFloat(travel * progress), width: 4, height: CGFloat(thumbH))
        lastScrollbarTrack = track
        lastScrollbarThumb = thumb
        guard scrollbarAlpha > 0.01 else { return }
        let thumbAlpha = (isDraggingScrollbar ? 0.68 : 0.40) * scrollbarAlpha
        ctx.addRect(thumb, radiusPt: 2, fill: palette.textPrimary.withAlpha(thumbAlpha),
                    clipPt: vpRect, layer: .overlay)
        ctx.registerScrollbar(ScrollbarGeometry(id: "chat-scroll", trackRectPt: track, thumbRectPt: thumb,
                                                hitRectPt: track.insetBy(dx: -4, dy: 0), maxOffset: scroll.maxOffset, isHorizontal: false))
    }

    // MARK: - Wrapping & Syntax Colors

    private func wrapLines(_ text: String, role: FontRole, sizePt: CGFloat, maxWidthPt: Float, atlas: GlyphAtlas?) -> [String] {
        guard !text.isEmpty else { return [""] }
        if let atlas {
            return atlas.wrapLines(text: text, role: role, sizePt: sizePt, maxWidthPt: CGFloat(max(80, maxWidthPt))).map(\.text)
        }
        return [text]
    }

    private func syntaxColor(for role: ZeroKitCodeHighlighter.TokenRole, palette: ResolvedColors) -> SIMD4<Float> {
        switch role {
        case .plain: return palette.textPrimary
        case .keyword: return palette.synKeyword
        case .type: return palette.synType
        case .string: return palette.synString
        case .number: return palette.synNumber
        case .comment: return palette.textSecondary
        case .attribute: return palette.synAttribute
        case .function: return palette.synFunction
        case .diffAdd: return palette.diffAddText
        case .diffRemove: return palette.diffRemoveText
        case .diffHunk: return palette.link
        }
    }
}

@MainActor private final class ZeroKitChatMenuTarget: NSObject {
    weak var controller: ZeroKitChatController?
    init(controller: ZeroKitChatController) { self.controller = controller }

    @objc func copyMessage(_ sender: NSMenuItem) {
        let text = sender.representedObject as? String ?? ""
        NSPasteboard.yahui.clearContents()
        NSPasteboard.yahui.setString(text, forType: .string)
    }

    @objc func copyImage(_ sender: NSMenuItem) {
        guard let asset = sender.representedObject as? ZeroKitRasterAsset else { return }
        NSPasteboard.yahui.clearContents()
        NSPasteboard.yahui.writeObjects([asset.nsImage])
    }

    @objc func saveImage(_ sender: NSMenuItem) {
        guard let asset = sender.representedObject as? ZeroKitRasterAsset else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asset.suggestedName
        if panel.runModal() == .OK, let url = panel.url,
           let out = asset.rawData ?? ZeroKitRichBlockRasterizer.encodePNG(asset.cgImage) {
            try? out.write(to: url)
        }
    }

    @objc func revealFile(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc func switchToWeb(_ sender: NSMenuItem) {
        guard let c = controller else { return }
        c.model?.toggleChatRenderer(c.machineId, c.paneId)
    }

    @objc func toggleSplitCompare(_ sender: NSMenuItem) {
        guard let c = controller else { return }
        c.model?.toggleChatSplitRenderer(c.machineId, c.paneId)
    }
}

private struct ResolvedColors {
    let isLight: Bool
    let textPrimary: SIMD4<Float>
    let textPrimaryHex: String
    let textSecondary: SIMD4<Float>
    let line: SIMD4<Float>
    let codeBg: SIMD4<Float>
    let codeHover: SIMD4<Float>
    let userBubble: SIMD4<Float>
    let link: SIMD4<Float>
    let selection: SIMD4<Float>
    let success: SIMD4<Float>
    let danger: SIMD4<Float>
    let diffAddText: SIMD4<Float>
    let diffRemoveText: SIMD4<Float>
    let diffAddBg: SIMD4<Float>
    let diffRemoveBg: SIMD4<Float>
    let glassTint: SIMD4<Float>

    let synKeyword: SIMD4<Float>
    let synType: SIMD4<Float>
    let synString: SIMD4<Float>
    let synNumber: SIMD4<Float>
    let synAttribute: SIMD4<Float>
    let synFunction: SIMD4<Float>

    init(theme: Theme, isLight: Bool) {
        self.isLight = isLight
        textPrimary = Self.rgba(theme.color(.text))
        textPrimaryHex = Self.hex(textPrimary)
        textSecondary = Self.rgba(theme.color(.secondary))
        line = Self.rgba(theme.color(.line))
        let baseCode = Self.rgba(theme.color(.code))
        codeBg = baseCode
        codeHover = ZeroKitPalette.shiftOKLabLightness(baseCode, deltaL: isLight ? -0.04 : 0.05)
        userBubble = Self.rgba(theme.color(.userBubble))
        link = Self.rgba(theme.color(.link))
        selection = Self.rgba(theme.color(.selection))
        success = Self.rgba(theme.color(.success))
        danger = Self.rgba(theme.color(.danger))
        diffAddText = Self.rgba(theme.color(.diffAddText))
        diffRemoveText = Self.rgba(theme.color(.diffRemoveText))
        diffAddBg = Self.rgba(theme.color(.diffAddBg))
        diffRemoveBg = Self.rgba(theme.color(.diffRemoveBg))
        glassTint = isLight ? SIMD4<Float>(1, 1, 1, 0.25) : SIMD4<Float>(0.12, 0.13, 0.15, 0.35)

        synKeyword = Self.rgba(theme.color(.ansi05))
        synType = Self.rgba(theme.color(.ansi06))
        synString = Self.rgba(theme.color(.ansi02))
        synNumber = Self.rgba(theme.color(.ansi03))
        synAttribute = Self.rgba(theme.color(.ansi01))
        synFunction = Self.rgba(theme.color(.ansi04))
    }

    static func rgba(_ color: Color) -> SIMD4<Float> {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.white
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
    }

    static func hex(_ c: SIMD4<Float>) -> String {
        let r = max(0, min(255, Int((c.x * 255).rounded())))
        let g = max(0, min(255, Int((c.y * 255).rounded())))
        let b = max(0, min(255, Int((c.z * 255).rounded())))
        return String(format: "#%02x%02x%02x", r, g, b)
    }
}

private extension SIMD4 where Scalar == Float {
    func withAlpha(_ a: Float) -> SIMD4<Float> {
        SIMD4<Float>(x, y, z, a)
    }
}
#endif
