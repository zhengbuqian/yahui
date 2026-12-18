#if os(macOS)
import AppKit
#endif
import AppState
import DesignSystem
import PaneLayout
import SwiftUI

/// A live unplaced terminal's row: a click shows the peek; on the Mac a press that moves
/// `SidebarRowPress.slop` is the row's drag instead (`UnplacedRowDrag`).
struct UnplacedRowPress: ViewModifier {
    let model: AppModel
    let terminal: TerminalInfo
    let machineId: String
    let rowDrag: SidebarRowDrag

    func body(content: Content) -> some View {
        #if os(macOS)
        if terminal.live {
            let (d, model, t, m, rowDrag) = (UnplacedRowDrag.shared, model, terminal, machineId, rowDrag)
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { d.frame(t.id, $0) }
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { v in
                        d.changed(t, machineId: m, at: v.location, from: v.startLocation, model: model, rowDrag: rowDrag) {
                            AnyView(Text(t.label.isEmpty ? L10n.t("common.untitled") : t.label).font(.yahui(.macBody)).lineLimit(1)
                                .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading))
                        }
                    }
                    .onEnded { v in if d.ended(at: v.location, from: v.startLocation) { model.showPeek(terminalId: t.id, machineId: m) } })
        } else {
            content
        }
        #else
        content.onTapGesture { model.showPeek(terminalId: terminal.id, machineId: machineId) }
        #endif
    }
}

#if os(macOS)
/// The Mac's drag of a live unplaced terminal's row (`TerminalPointerDrag`): the press is a click until it
/// moves `SidebarRowPress.slop`, then the row follows the pointer (`SidebarRowGhost`) and what letting go
/// there does is marked over the window (`DropMark`): a workspace row, half of a plate, a tab capsule. Once
/// it has begun the window tracks it (`PointerTracking`): the moves, the release, Esc and the focus lost.
@MainActor final class UnplacedRowDrag {
    static let shared = UnplacedRowDrag()

    let drag = TerminalPointerDrag()
    private var press: SidebarRowPress?
    private var tracking: PointerTracking?
    private var ghost: SidebarRowGhost?
    private var mark: DropMark?
    /// The rows' frames in the window's space, by terminal.
    private var rows: [String: CGRect] = [:]

    init() {
        // The tab capsules (`CapsuleTab`) and the plates (`PaneGrid`) record their frames in the window's space.
        drag.tabFrames = { Self.frames("tab:") }
        drag.plateFrames = { Self.frames("plate:") }
    }

    private static func frames(_ prefix: String) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        for (key, frame) in DebugFrames.shared.frames where key.hasPrefix(prefix) { out[String(key.dropFirst(prefix.count))] = frame }
        return out
    }

    func frame(_ terminalId: String, _ rect: CGRect) { rows[terminalId] = rect }

    private var tracked: Bool { tracking?.active == true }

    /// The press on the row of `t` is at `point`; it went down at `start`. The move that reaches the slop
    /// begins the drag.
    func changed(_ t: TerminalInfo, machineId: String, at point: CGPoint, from start: CGPoint, model: AppModel,
                 rowDrag: SidebarRowDrag, ghost: @MainActor () -> AnyView) {
        if press?.start != start { press = SidebarRowPress(at: start) }
        let begins = press?.moved(to: point) == true
        if drag.dragged != nil {
            if !tracked { moved(to: point) }
            return
        }
        guard begins else { return }
        drag.workspaceAt = { [rowDrag] p in
            WorkspaceDrop.row(at: p, rows: rowDrag.targets, list: rowDrag.list).flatMap { h in rowDrag.targets[h.ref].map { (h.ref, $0) } }
        }
        drag.begin(terminalId: t.id, machineId: machineId, model: model, at: point)
        guard drag.dragged != nil else { return }
        DebugFrames.shared.event("terminal drag \(t.id)")
        tracking?.stop(now: true)
        tracking = nil
        if let w = NSApp?.currentEvent?.window ?? NSApp?.keyWindow {
            tracking = PointerTracking(window: w) { [weak self] e in self?.handle(e) ?? false }
            if let r = rows[t.id] { self.ghost = SidebarRowGhost(ghost(), row: r, start: start, window: w) }
            mark = DropMark(window: w)
        }
        moved(to: point)
    }

    /// The press was let go at `point`. True when it was a click.
    func ended(at point: CGPoint, from start: CGPoint) -> Bool {
        var p = press.flatMap { $0.start == start ? $0 : nil } ?? SidebarRowPress(at: start)
        _ = p.moved(to: point)
        press = nil
        // Where the window tracks the drag, it saw the release first.
        if drag.dragged != nil, !tracked { release(at: point) }
        return !p.dragging
    }

    private func moved(to point: CGPoint) {
        ghost?.follow(point)
        drag.moved(to: point)
        mark?.show(drag.preview?.rect)
        NSCursor.arrow.set()
    }

    private func release(at point: CGPoint) {
        let taken = drag.release(at: point)
        DebugFrames.shared.event(taken ? "terminal drag dropped" : "terminal drag released")
        finish(home: !taken)
    }

    private func finish(home: Bool) {
        drag.cancel()
        ghost?.end(home: home)
        ghost = nil
        mark?.close()
        mark = nil
    }

    private func handle(_ event: PointerTracking.Event) -> Bool {
        switch event {
        case .moved(let p):
            moved(to: p)
            return false
        case .released(let p):
            tracking?.stop()
            if drag.dragged != nil { release(at: p) }
            return false
        case .escape:
            // The tracking goes on until the release: the rest of the press begins nothing.
            guard drag.dragged != nil else { return false }
            finish(home: true)
            return true
        case .lost:
            tracking?.stop(now: true)
            if drag.dragged != nil { finish(home: true) }
            return false
        }
    }
}

/// Where a dragged terminal lands, marked over everything (the sidebar, the plates, the tab row): a
/// borderless window of its own, as the row's ghost.
@MainActor final class DropMark {
    private let panel: NSPanel
    private weak var window: NSWindow?

    init(window: NSWindow) {
        self.window = window
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: DropMarkShape().yahuiThemeRoot())
        host.sizingOptions = []
        p.contentView = host
        panel = p
    }

    /// Marks `rect` (the window's space); nil: nothing.
    func show(_ rect: CGRect?) {
        guard let window, let rect, let r = SidebarRowGhost.screen(rect, in: window) else { return close() }
        panel.setFrame(r, display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    }

    func close() {
        window?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

private struct DropMarkShape: View {
    @Environment(\.theme) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: DesignTokens.Radius.plate)
            .fill(theme.color(.nativeAccent).opacity(0.18))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.plate).strokeBorder(theme.color(.nativeAccent), lineWidth: 2))
    }
}
#endif
