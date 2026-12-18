import CoreGraphics
import Observation

/// A live unplaced terminal dragged from its sidebar row with a pointer (the Mac). Let go over a
/// workspace row of its machine and runtime: a new tab there (`openInNewTab(in:)`); over the right or
/// bottom side of a plate of the tab shown: a split there (`place(tabId:paneId:direction:)`; `pane.split`
/// takes `right` and `down` only); over a tab capsule: a split of that tab's focused pane. Targets that
/// refuse it show nothing; let go anywhere else, nothing is sent. Frames are in the window's space.
@MainActor @Observable public final class TerminalPointerDrag {
    public enum Target: Equatable, Sendable {
        case workspace(WorkspaceRef)
        case beside(tabId: String, paneId: String, AppModel.SplitDirection)
        case tab(String)
    }

    public struct Preview: Equatable, Sendable {
        public var target: Target
        /// What the window draws for it: the row, the half of the plate the terminal takes, the capsule.
        public var rect: CGRect
    }

    /// The terminal dragged, while the drag is under way.
    public private(set) var dragged: TerminalPeek?
    /// What letting go now does (nil: nothing).
    public private(set) var preview: Preview?

    /// The workspace row under a point and its frame (only where the list shows its rows).
    @ObservationIgnored public var workspaceAt: @MainActor (CGPoint) -> (WorkspaceRef, CGRect)? = { _ in nil }
    /// The tab capsules of the window's tab row, by tab id.
    @ObservationIgnored public var tabFrames: @MainActor () -> [String: CGRect] = { [:] }
    /// The plates the window draws, by pane id.
    @ObservationIgnored public var plateFrames: @MainActor () -> [String: CGRect] = { [:] }
    @ObservationIgnored private weak var model: AppModel?

    public init() {}

    public func begin(terminalId: String, machineId: String, model: AppModel, at point: CGPoint) {
        cancel()
        guard model.canPeek(terminalId: terminalId, machineId: machineId) else { return }
        self.model = model
        dragged = TerminalPeek(machineId: machineId, terminalId: terminalId)
        moved(to: point)
    }

    public func moved(to point: CGPoint) {
        guard dragged != nil else { return }
        let p = target(at: point)
        if p != preview { preview = p }
    }

    /// Let go at `point`: what letting go there does runs. Whether something was sent.
    @discardableResult
    public func release(at point: CGPoint) -> Bool {
        guard let d = dragged, let model, let t = target(at: point)?.target else {
            cancel()
            return false
        }
        cancel()
        Task {
            switch t {
            case .workspace(let ref):
                await model.openInNewTab(terminalId: d.terminalId, machineId: d.machineId, in: ref)
            case let .beside(tab, pane, direction):
                await model.place(terminalId: d.terminalId, machineId: d.machineId, tabId: tab, paneId: pane, direction: direction)
            case .tab(let tab):
                await model.place(terminalId: d.terminalId, machineId: d.machineId, tabId: tab)
            }
        }
        return true
    }

    /// Cancelled (Esc, the window or the app lost the focus, the row went away): nothing is sent.
    public func cancel() {
        dragged = nil
        if preview != nil { preview = nil }
    }

    func target(at point: CGPoint) -> Preview? {
        guard let d = dragged, let model else { return nil }
        if let (ref, rect) = workspaceAt(point) {
            let a = model.canOpenInNewTab(terminalId: d.terminalId, machineId: d.machineId, in: ref)
            return a.isEnabled ? Preview(target: .workspace(ref), rect: rect) : nil
        }
        // The tab row and the plates show the selected workspace: only one of the terminal's machine.
        guard model.window.selectedWorkspace?.machineId == d.machineId else { return nil }
        if let hit = tabFrames().first(where: { $0.value.contains(point) }) {
            let a = model.canPlace(terminalId: d.terminalId, machineId: d.machineId, tabId: hit.key)
            return a.isEnabled ? Preview(target: .tab(hit.key), rect: hit.value) : nil
        }
        guard let tab = model.displayedTab,
              let hit = plateFrames().first(where: { tab.paneIds.contains($0.key) && $0.value.contains(point) }) else { return nil }
        let r = hit.value
        let offer = model.terminalDropTarget(terminalId: d.terminalId, machineId: d.machineId, overTab: tab.id)
        // The plate's side nearest the pointer, when the split takes it: near the left or top side, nothing.
        let (x, y) = ((point.x - r.minX) / max(1, r.width), (point.y - r.minY) / max(1, r.height))
        let sides: [(PaneDirection, Double)] = [(.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)]
        guard offer.move.isEnabled, let side = sides.min(by: { $0.1 < $1.1 })?.0, offer.offer.sides.contains(side),
              let direction = AppModel.splitDirection(side) else { return nil }
        return Preview(target: .beside(tabId: tab.id, paneId: hit.key, direction), rect: PanePointerDrag.half(r, side))
    }
}
