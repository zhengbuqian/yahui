import Foundation
import Observation

/// A command that changes a tab's layout in the runtime (Herdr's zoom, a split's ratio), sent with the
/// terminal size it gives as one motion. The window shows the change first (the plates move to it). The
/// command goes once the layout is at rest (`LayoutRest`) and the layout is held from then, so no size
/// goes while it is on its way. Once the runtime accepts it, the size the window computes for the change
/// is reported (`accepted`) and goes first when the hold ends; the layout is held again right after it,
/// until the catalog shows the change (`shows`) or `limit` passes. Refused, the window goes back
/// (`over(false)`) and nothing more is sent. Taken back before it went (`drop`), nothing is sent.
///
/// The runtime applies the command and then the size: a terminal the change resizes gets two sizes, the
/// change's with the old tab size and then the new tab size, one answer's trip apart.
@MainActor public final class LayoutChange {
    public enum Phase: Equatable, Sendable {
        /// Shown; the command waits for the layout's rest.
        case waiting
        /// The command is on its way.
        case sent
        /// The runtime accepted it; the catalog does not show it yet.
        case accepted
        /// No answer in time: the catalog shows it or not.
        case unconfirmed
        /// Shown by the catalog, refused, taken back or let go.
        case over
    }

    public private(set) var phase: Phase = .waiting
    private let rest: LayoutRest
    private let limit: TimeInterval
    private var hold: LayoutHold?
    /// The layout came to rest: the command goes (also when it is taken back after that).
    private var opened = false
    private var gate: CheckedContinuation<Bool, Never>?
    private var limitTask: Task<Void, Never>?
    private var shows: (@MainActor () -> Bool)?
    private var over: (@MainActor (_ shown: Bool) -> Void)?

    public init(rest: LayoutRest, limit: TimeInterval) {
        self.rest = rest
        self.limit = limit
    }

    /// Starts it: `command` once the layout is at rest; `accepted` reports the size the change gives
    /// (through the same `LayoutRest`) when the runtime accepts it; `shows` says whether the catalog
    /// shows the change; `over` runs once at the end, with whether it showed. The task ends with the
    /// runtime's answer (nil: taken back before it went).
    public func start(command: @escaping @MainActor () async -> CommandResolution?,
                      accepted: @escaping @MainActor () -> Void,
                      shows: @escaping @MainActor () -> Bool,
                      over: @escaping @MainActor (_ shown: Bool) -> Void) -> Task<CommandResolution?, Never> {
        self.shows = shows
        self.over = over
        rest.report(self) { [weak self] in self?.atRest() }
        return Task { @MainActor in
            guard await self.passed() else {
                self.release()
                return nil
            }
            let r = await command()
            self.answered(r, accepted: accepted)
            return r
        }
    }

    /// Taken back (the same layout changed again, the tab gone): nothing is sent if it has not gone yet;
    /// one on its way holds the layout until its answer. `over` does not run.
    public func drop() {
        over = nil
        switch phase {
        case .waiting:
            rest.cancel(self)
            phase = .over
            gate?.resume(returning: false)
            gate = nil
        case .sent:
            phase = .over
        case .accepted, .unconfirmed:
            end()
        case .over:
            break
        }
    }

    private func atRest() {
        guard phase == .waiting else { return }
        phase = .sent
        opened = true
        hold = rest.hold()
        gate?.resume(returning: true)
        gate = nil
    }

    private func passed() async -> Bool {
        if opened { return true }
        guard phase == .waiting else { return false }
        return await withCheckedContinuation { gate = $0 }
    }

    private func answered(_ r: CommandResolution?, accepted: @MainActor () -> Void) {
        // Taken back while on its way: the layout is let go, nothing more.
        guard phase == .sent else { return release() }
        switch r {
        case .done?:
            phase = .accepted
            accepted()
            rest.report(self) { [weak self] in
                guard let self, self.phase == .accepted, self.hold == nil else { return }
                self.hold = self.rest.hold()
            }
            release()
            watch()
        case .background?:
            phase = .unconfirmed
            watch()
        case .failed?, nil:
            finish(shown: false)
        }
    }

    /// Until the catalog shows the change, or `limit`.
    private func watch() {
        guard phase == .accepted || phase == .unconfirmed, let shows else { return }
        let shown = withObservationTracking { shows() } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        if shown { return finish(shown: true) }
        guard limitTask == nil else { return }
        let limit = limit
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            self?.finish(shown: false)
        }
    }

    private func finish(shown: Bool) {
        guard phase != .over else { return }
        end()
        let o = over
        over = nil
        o?(shown)
    }

    private func end() {
        phase = .over
        rest.cancel(self)
        release()
        limitTask?.cancel()
        limitTask = nil
    }

    private func release() {
        hold?.release()
        hold = nil
    }
}

/// Maximize and Restore through Herdr's zoom on their way, one per tab (`AppModel.toggleMaximize`): this
/// window shows each at once (`AppModel.maximize(in:)`) and Herdr gets it as a `LayoutChange`.
@MainActor @Observable public final class ZoomChanges {
    public struct Change: Equatable, Sendable {
        public let paneId: String
        public let zoomed: Bool
        /// Herdr accepted it: the tab's size is computed for it (`AppModel.sizeZoom`).
        public internal(set) var accepted = false
        /// This window's maximize of another pane, dropped for it (back if Herdr refuses).
        let droppedLocal: String?

        /// The pane this window shows Herdr zooming.
        var shared: String? { zoomed ? paneId : nil }
    }

    public internal(set) var byTab: [String: Change] = [:]
    @ObservationIgnored var motions: [String: LayoutChange] = [:]
    /// The gate a terminal's size passes (tests give their own).
    @ObservationIgnored public var rest: LayoutRest = .shared
    /// Holds the layout for the plates' spring (the view layer: nothing on the Mac or with Reduce Motion).
    @ObservationIgnored public var platesMove: @MainActor () -> Void = {}
    /// Reports the tab's terminal size now, if this window shows the tab (the shell).
    @ObservationIgnored public var sizeTab: @MainActor (_ tabId: String) -> Void = { _ in }

    public init() {}
}

extension AppModel {
    /// The pane Herdr gives the tab's whole surface, as the tab's size is computed: Herdr's zoom, or a
    /// change Herdr has accepted that the catalog does not show yet (`ZoomChanges`).
    public func sizeZoom(in tab: TabInfo) -> String? {
        guard let c = zoomChanges.byTab[tab.id], c.accepted else { return tab.sharedZoom }
        guard let z = c.shared, tab.paneIds.count > 1, tab.paneIds.contains(z) else { return nil }
        return z
    }

    /// Maximize or Restore of `paneId` through Herdr's zoom as one motion (`LayoutChange`): this window
    /// shows it at once; Herdr gets it once the plates are at rest, the tab's size right after its answer.
    /// The task ends with Herdr's answer (nil: taken back before it went).
    func zoomChange(_ machineId: String, _ tab: TabInfo, _ paneId: String, _ zoomed: Bool) -> Task<CommandResolution?, Never> {
        let z = zoomChanges
        let tabId = tab.id
        let dropped = window.maximizedPane(in: tab).flatMap { zoomed && $0 != paneId ? $0 : nil }
        z.motions[tabId]?.drop()
        let change = LayoutChange(rest: z.rest, limit: commands.awaitLimit)
        z.motions[tabId] = change
        z.byTab[tabId] = ZoomChanges.Change(paneId: paneId, zoomed: zoomed, droppedLocal: dropped)
        if dropped != nil { window.setMaximized(nil, in: tabId) }
        z.platesMove()
        return change.start(
            command: { [weak self] in await self?.zoom(machineId, paneId, zoomed) },
            accepted: { [weak self] in
                guard let self, self.zoomChanges.motions[tabId] === change else { return }
                self.zoomChanges.byTab[tabId]?.accepted = true
                self.zoomChanges.sizeTab(tabId)
            },
            shows: { [weak self] in
                guard let t = self?.catalog.catalog(machineId)?.tab(tabId), t.paneIds.contains(paneId) else { return true }
                return zoomed ? t.sharedZoom == paneId : t.sharedZoom != paneId
            },
            over: { [weak self] shown in
                guard let self, self.zoomChanges.motions[tabId] === change else { return }
                self.endZoomChange(tabId, back: !shown)
            })
    }

    /// Maximize or Restore again on the pane whose change has not gone to Herdr yet takes it back: the
    /// plates go back, nothing is sent.
    func takeBackZoomChange(_ tabId: String, paneId: String) -> Bool {
        guard zoomChanges.byTab[tabId]?.paneId == paneId, let m = zoomChanges.motions[tabId], m.phase == .waiting else { return false }
        m.drop()
        endZoomChange(tabId, back: true)
        return true
    }

    private func endZoomChange(_ tabId: String, back: Bool) {
        let c = zoomChanges.byTab[tabId]
        zoomChanges.motions[tabId] = nil
        zoomChanges.byTab[tabId] = nil
        if back, let l = c?.droppedLocal, window.maximizedPanes[tabId] == nil { window.setMaximized(l, in: tabId) }
    }
}
