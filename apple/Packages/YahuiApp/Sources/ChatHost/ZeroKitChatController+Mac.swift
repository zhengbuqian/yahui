#if os(macOS)
import AppKit
import AppState
import CoreGraphics
import QuartzCore
import SwiftUI
import ZeroKitCore
import ZeroKitMac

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

    @objc public func performFindPanelAction(_ sender: Any?) {
        dispatchFindTag((sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag ?? 1)
    }

    @objc override public func performTextFinderAction(_ sender: Any?) {
        dispatchFindTag((sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag ?? 1)
    }

    private func dispatchFindTag(_ tag: Int) {
        guard let ctrl = canvasView.controller as? ZeroKitChatController else { return }
        switch tag {
        case 2:
            ctrl.stepSearchMatch(delta: 1)
        case 3:
            ctrl.stepSearchMatch(delta: -1)
        default:
            ctrl.onRequestFindBar?()
        }
    }
}

extension ZeroKitChatController: ZeroKitPageController {}

/// The timestamp of the scroll event being handled: seconds since startup, the clock the display link's frame times are
/// on. Nil when no scroll event is being handled.
@MainActor func currentScrollEventTimestamp() -> CFTimeInterval? {
    guard let event = NSApp?.currentEvent, event.type == .scrollWheel else { return nil }
    return event.timestamp
}

// The Mac's pointer, trackpad and wheel, keyboard, context menu and window focus.
extension ZeroKitChatController {
    /// The Mac canvas this controller draws in.
    public var canvasView: ZeroKitCanvasView? {
        get { canvasHost as? ZeroKitCanvasView }
        set { canvasHost = newValue }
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

    public func handlePointerDown(pointPt: CGPoint, clickCount: Int, modifiers: KeyModifiers) -> Bool {
        if lastScrollbarThumb.height > 1 && lastScrollbarThumb.insetBy(dx: -5, dy: -4).contains(pointPt) {
            isDraggingScrollbar = true
            scrollbarGrabOffsetY = pointPt.y - lastScrollbarThumb.minY
            isAutoFollow = false
            flashScrollbar()
            updatePointer(at: pointPt, hoveredID: lastHoverID)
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
        // A press on blank space starts at the nearest text position; on a scrollable box's scrollbar strip
        // only a press on text does.
        let target = isOnNestedScrollbar(pointPt) ? pointPt : (textSelection.nearestTextPoint(to: pointPt) ?? pointPt)
        if textSelection.beginDrag(at: target, atlas: atlas) {
            isSelectingText = true
            updatePointer(at: pointPt, hoveredID: lastHoverID)
            requestRender()
            return true
        }
        textSelection.clear()
        requestRender()
        return false
    }

    /// The strip at the right edge of a scrollable box where its scrollbar is drawn.
    private func isOnNestedScrollbar(_ pt: CGPoint) -> Bool {
        nestedVerticalZones.contains { $0.maxOffsetY > 0.5 && $0.rectPt.contains(pt) && pt.x >= $0.rectPt.maxX - 8 }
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
        if isSelectingText, let atlas = lastAtlas, let target = textSelection.nearestTextPoint(to: pointPt) {
            textSelection.updateDrag(at: target, atlas: atlas)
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
        let wasDragging = isDraggingScrollbar
        isDraggingScrollbar = false
        if wasDragging {
            scheduleSaveReadingPosition()
        }
        let wasSelecting = isSelectingText
        if isSelectingText {
            isSelectingText = false
            textSelection.endDrag()
            requestRender()
        }
        if wasDragging || wasSelecting {
            updatePointer(at: pointPt, hoveredID: canvasView?.lastScene?.hitTest(pointPt: pointPt)?.id)
        }
    }

    public func handleHover(id: String?, pointerPt: CGPoint?) {
        lastPointerPt = pointerPt
        if id != lastHoverID {
            lastHoverID = id
            requestRender()
        }
        updatePointer(at: pointerPt, hoveredID: id)
    }

    public func handleVerticalScroll(deltaY: Float, isPrecise: Bool, began: Bool, ended: Bool, viewportPt: CGSize) {
        let curEvent = NSApp.currentEvent
        let isAppKitMomentum = isPrecise && (curEvent?.type == .scrollWheel) && (curEvent?.momentumPhase != [])
        handleVerticalScroll(
            deltaY: deltaY,
            isPrecise: isPrecise,
            began: began,
            ended: ended,
            isMomentum: isAppKitMomentum,
            isStatelessPrecise: false,
            viewportPt: viewportPt
        )
    }

    public func handleVerticalScroll(
        deltaY: Float,
        isPrecise: Bool,
        began: Bool,
        ended: Bool,
        isMomentum: Bool,
        isStatelessPrecise: Bool,
        viewportPt: CGSize
    ) {
        pacing.scrollEvent(momentum: isPrecise && isMomentum)
        lastScrollWasPrecise = isPrecise
        collapseMayRestoreAutoFollow = false
        let eventTime = scrollEventTimeForTesting ?? currentScrollEventTimestamp() ?? lastStepNow

        if began {
            activeNestedScrollZoneID = nil
            isDirectTouchGestureActive = isPrecise && !isMomentum && !isStatelessPrecise
            isMomentumScrollActive = false
            suppressOutwardMomentum = false
            if !isMomentum {
                // A new touch stops a glide at once: the momentum travel still on its way is dropped.
                momentum.clear()
                momentumEndPending = false
            }
        }
        if isPrecise && !isMomentum && !isStatelessPrecise {
            momentum.mark(at: eventTime)
        }
        if isPrecise && isMomentum {
            isMomentumScrollActive = !ended
            lastMomentumEventTime = CACurrentMediaTime()
        } else if !isPrecise {
            isMomentumScrollActive = false
        }

        // Route vertical wheel/trackpad scrolling to an interior scrollable tool/diff/reasoning box first.
        // Settings › Chat › "Keep scrolling inside output and code" (read as the event arrives): on, a gesture that
        // started in a box that could move stays in it at its end; off, what the box cannot take scrolls the
        // conversation.
        var deltaY = deltaY
        if let pt = canvasView?.pointerPt ?? lastPointerPt {
            let candidateZone: NestedScrollZone?
            if let lockedID = activeNestedScrollZoneID {
                candidateZone = nestedVerticalZones.first { $0.id == lockedID && $0.maxOffsetY > 0.5 }
            } else {
                candidateZone = nestedVerticalZones.last { $0.rectPt.contains(pt) && $0.maxOffsetY > 0.5 }
            }
            if let zone = candidateZone {
                let cur = nestedVerticalOffsets[zone.id] ?? 0
                let canScrollInside = (deltaY > 0.0005 && cur < zone.maxOffsetY - 0.5)
                    || (deltaY < -0.0005 && cur > 0.5)
                if activeNestedScrollZoneID == zone.id || canScrollInside {
                    activeNestedScrollZoneID = zone.id
                    var rest: Float = 0
                    if abs(deltaY) > 0.0005 {
                        let next = max(0, min(zone.maxOffsetY, cur + deltaY))
                        if abs(next - cur) > 0.0005 {
                            nestedVerticalOffsets[zone.id] = next
                            requestRender()
                        }
                        rest = deltaY - (next - cur)
                    }
                    let keepInside = model?.preferences.keepInnerScroll ?? false
                    if keepInside || abs(rest) <= 0.0005 {
                        if isPrecise && isMomentum {
                            // Taken by the box as it arrived: the next momentum interval for the conversation starts here.
                            momentum.mark(at: eventTime)
                        }
                        if ended {
                            activeNestedScrollZoneID = nil
                            if isPrecise {
                                isDirectTouchGestureActive = false
                                isMomentumScrollActive = false
                            }
                        }
                        return
                    }
                    deltaY = rest
                }
            }
        }
        if ended {
            activeNestedScrollZoneID = nil
        }

        if isPrecise && isMomentum {
            // Momentum reaches the conversation by time: each frame takes its share (`stepMomentum`) and moves it under
            // the rules below, as an event would.
            momentum.add(deltaY, at: eventTime)
            if ended {
                isDirectTouchGestureActive = false
                isMomentumScrollActive = false
                momentumEndPending = true
                if !momentum.isPending {
                    momentumEndPending = false
                    applyVerticalTravel(0, isPrecise: true, began: false, ended: true, isMomentum: true, isStatelessPrecise: false)
                }
            }
            requestRender()
            return
        }
        applyVerticalTravel(deltaY, isPrecise: isPrecise, began: began, ended: ended, isMomentum: isMomentum,
                            isStatelessPrecise: isStatelessPrecise)
    }

    /// The share of the momentum travel that falls in the frame shown at `now`, moved under the same rules as an event.
    /// True while momentum travel is on its way (frames are still needed).
    func stepMomentum(dt: Float, now: CFTimeInterval) -> Bool {
        guard momentum.isPending else { return false }
        let travel = momentum.take(frameTime: now, frameInterval: Double(dt))
        let ends = momentumEndPending && !momentum.isPending
        if ends {
            momentumEndPending = false
        }
        if travel != 0 || ends {
            applyVerticalTravel(travel, isPrecise: true, began: false, ended: ends, isMomentum: true, isStatelessPrecise: false)
        }
        return true
    }

    /// Moves the conversation by `deltaY`, an event's travel or a frame's share of momentum, under the rules at its ends.
    private func applyVerticalTravel(_ deltaY: Float, isPrecise: Bool, began: Bool, ended: Bool, isMomentum: Bool,
                                     isStatelessPrecise: Bool) {
        // Suppress post-release macOS trackpad momentum when hitting/already at top (0) or bottom (maxOffset)
        // so the elastic spring settles smoothly once instead of re-bouncing against the momentum tail.
        if isPrecise {
            let curEvent = NSApp?.currentEvent
            let isAppKitMomentum = (curEvent?.type == .scrollWheel) && (curEvent?.momentumPhase != [])
            let isMomentumSample = isMomentum || isAppKitMomentum || (!began && !isDirectTouchGestureActive && !isStatelessPrecise)
            if !isMomentum && ended && abs(deltaY) < 0.05 {
                isDirectTouchGestureActive = false
                if scroll.offset < -0.5 || scroll.offset > scroll.maxOffset + 0.5 {
                    suppressOutwardMomentum = true
                }
            }
            if isMomentumSample && abs(deltaY) > 0.0005 {
                if (suppressOutwardMomentum || scroll.offset <= 0.5) && deltaY < 0 {
                    suppressOutwardMomentum = true
                    isMomentumScrollActive = false
                    scroll.endGesture()
                    requestRender()
                    return
                }
                if (suppressOutwardMomentum || scroll.offset >= scroll.maxOffset - 0.5) && deltaY > 0 {
                    suppressOutwardMomentum = true
                    isMomentumScrollActive = false
                    scroll.endGesture()
                    requestRender()
                    return
                }
                if scroll.offset > 0 && scroll.offset + deltaY <= 0 {
                    scroll.snapTo(0)
                    suppressOutwardMomentum = true
                    isMomentumScrollActive = false
                    isAutoFollow = false
                    captureScrollAnchor()
                    checkLoadEarlier()
                    scheduleSaveReadingPosition(coalesceDuringScroll: false)
                    requestRender()
                    return
                }
                if scroll.offset < scroll.maxOffset && scroll.offset + deltaY >= scroll.maxOffset {
                    scroll.snapTo(scroll.maxOffset)
                    suppressOutwardMomentum = true
                    isMomentumScrollActive = false
                    isAutoFollow = true
                    captureScrollAnchor()
                    checkLoadEarlier()
                    scheduleSaveReadingPosition(coalesceDuringScroll: false)
                    requestRender()
                    return
                }
            }
            if ended {
                isDirectTouchGestureActive = false
                if isMomentum { isMomentumScrollActive = false }
            }
        } else {
            isDirectTouchGestureActive = false
            isMomentumScrollActive = false
            suppressOutwardMomentum = false
        }

        let prevOffset = scroll.offset
        scroll.applyDelta(
            deltaY,
            isPreciseTrackpad: isPrecise,
            isGestureBegan: began,
            isGestureEnded: ended,
            isMomentum: isMomentum,
            smoothStatelessPrecise: isStatelessPrecise
        )
        clampScrollOverscroll()
        if !isPrecise || abs(deltaY) > 0.005 || began {
            flashScrollbar()
        }
        let movedUp = deltaY < -0.0005 || scroll.offset < prevOffset - 0.0005
        if movedUp {
            isAutoFollow = false
        } else if deltaY > 0.0005 && scroll.offset >= scroll.maxOffset - 8.0 && scroll.maxOffset > 0 {
            isAutoFollow = true
        }
        captureScrollAnchor()
        checkLoadEarlier()
        scheduleSaveReadingPosition(coalesceDuringScroll: !ended)
        requestRender()
    }

    public func preferredCursor(for hoveredID: String?, pointPt: CGPoint) -> NSCursor? {
        pointerKind(for: hoveredID, pointPt: pointPt).cursor
    }

    public func handleKeyDown(_ event: KeyEvent) -> Bool {
        let mods = event.modifiers
        let key = event.charactersIgnoringModifiers.lowercased()
        if mods == .command && (key == "f" || event.keyCode == 3) {
            onRequestFindBar?()
            return true
        }
        if !searchQuery.isEmpty && mods.contains(.command) && !mods.contains(.control) && !mods.contains(.option) && (key == "g" || event.keyCode == 5) {
            stepSearchMatch(delta: mods.contains(.shift) ? -1 : 1)
            return true
        }
        if !searchQuery.isEmpty && mods.isEmpty && event.keyCode == 53 {
            onDismissFindBar?()
            return true
        }
        return false
    }

    public func contextMenu(at pointPt: CGPoint, hit: HitRegion?, defaultMenu: NSMenu?) -> NSMenu? {
        let menu = NSMenu(title: "Chat")
        let useMarkdown = model?.preferences.copyMarkdown ?? true
        if textSelection.hasSelection {
            let copySel = NSMenuItem(title: "Copy", action: #selector(ZeroKitCanvasView.copy(_:)), keyEquivalent: "")
            copySel.target = canvasView
            menu.addItem(copySel)

            if useMarkdown {
                let copyPlain = NSMenuItem(title: "Copy as Plain Text",
                                           action: #selector(ZeroKitChatMenuTarget.copyPlainSelection(_:)), keyEquivalent: "")
                copyPlain.target = menuTarget
                menu.addItem(copyPlain)
            }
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
            let primaryCopy = useMarkdown ? msg.markdown : msg.plain
            let copyMsg = NSMenuItem(title: textSelection.hasSelection ? "Copy Message" : "Copy",
                                     action: #selector(ZeroKitChatMenuTarget.copyMessage(_:)), keyEquivalent: "")
            copyMsg.target = menuTarget
            copyMsg.representedObject = primaryCopy
            menu.addItem(copyMsg)

            if useMarkdown && msg.markdown != msg.plain {
                let copyMsgPlain = NSMenuItem(title: "Copy Message as Plain Text",
                                              action: #selector(ZeroKitChatMenuTarget.copyMessage(_:)), keyEquivalent: "")
                copyMsgPlain.target = menuTarget
                copyMsgPlain.representedObject = msg.plain
                menu.addItem(copyMsgPlain)
            }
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
}

@MainActor final class ZeroKitChatMenuTarget: NSObject {
    weak var controller: ZeroKitChatController?
    init(controller: ZeroKitChatController) { self.controller = controller }

    @objc func copyPlainSelection(_ sender: NSMenuItem) {
        _ = controller?.copySelectionAsPlainText()
    }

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
#endif
