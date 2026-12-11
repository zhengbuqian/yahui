import Foundation
import Observation
import Testing
@testable import AppState

// Maximize, Restore and a gap's ratio as one motion with the size they give (`LayoutChange`): the window
// shows the change at once; the command goes once the plates are at rest; the tab's size goes right
// after the runtime accepts it, nothing else between; nothing goes while the command is on its way;
// refused, the window goes back and nothing more is sent.

/// What the shell reported and sent for the tab, in order (`sizeTab`, then the size through the gate as
/// a terminal's goes).
@MainActor final class SizeLog {
    var entries: [String] = []
}

/// A split's ratio as the catalog has it (observed, as the model's catalog is).
@MainActor @Observable final class CatalogRatio {
    var ratio = 0.3
}

@Suite("Layout changes as one motion") @MainActor
struct LayoutChangeTests {
    final class Owner {}

    struct Rig {
        let m: AppModel
        let rest: LayoutRest
        let clock: ManualClock
        let log: SizeLog
        let session: Owner
    }

    /// `c`'s model on a gate of its own; the plates' spring holds it for `spring` (nil: Reduce Motion, the
    /// Mac); the shell's size report is recorded with the zoom it is computed for.
    func rig(_ c: FakeClient, spring: Duration? = .milliseconds(350)) async -> Rig {
        let m = await zoomModel(c)
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let log = SizeLog()
        let session = Owner()
        m.zoomChanges.rest = rest
        m.zoomChanges.platesMove = { if let spring { rest.hold(.plates, for: spring) } }
        m.zoomChanges.sizeTab = { [weak m] tabId in
            let zoom = m?.displayedTab.flatMap { m?.sizeZoom(in: $0) } ?? "none"
            log.entries.append("size \(tabId) for \(zoom)")
            rest.report(session) { log.entries.append("sent for \(zoom)") }
        }
        return Rig(m: m, rest: rest, clock: clock, log: log, session: session)
    }

    func yields(_ n: Int = 30) async { for _ in 0..<n { await Task.yield() } }

    /// Maximize on a pane showing its terminal: shown at once; Herdr's zoom once the spring is over; the
    /// tab's size right after Herdr's answer, the gate held from the command to the catalog.
    @Test func maximizeShowsAtOnceAndTheSizeFollowsTheCommand() async {
        let c = zoomClient()
        let r = await rig(c)
        c.holds = ["pane.zoom"]
        let tab = r.m.displayedTab!
        r.m.toggleMaximize("m1", "p1")
        #expect(r.m.shownAlone(in: tab) == "p1", "shown at once")
        #expect(r.m.sizeZoom(in: tab) == nil, "the size is still the layout's")
        r.clock.advance(.milliseconds(300))
        await yields()
        #expect(c.submits.isEmpty, "nothing while the plates move")
        r.clock.advance(.milliseconds(100))
        await settle { !c.submits.isEmpty }
        #expect(c.submits.map(\.input) == [#"{"pane_id":"p1","zoomed":true}"#])
        // A size asked for while the command is on its way waits.
        r.rest.report(r.session) { r.log.entries.append("sent early") }
        r.clock.advance(.seconds(1))
        await yields()
        #expect(r.log.entries.isEmpty, "nothing goes while the command is on its way")
        #expect(!r.rest.atRest)
        c.release("pane.zoom")
        await settle { !r.log.entries.isEmpty }
        #expect(r.log.entries == ["size t1 for p1"], "the size is computed for the zoom")
        r.clock.advance()
        #expect(r.log.entries == ["size t1 for p1", "sent for p1"], "then sent, on the next turn, once")
        #expect(!r.rest.atRest, "held until the catalog shows the zoom")
        await change(c, r.m) { $0.tabs[0].zoomedPaneId = "p1" }
        await settle { r.rest.atRest }
        #expect(r.rest.atRest && r.m.zoomChanges.byTab.isEmpty)
        #expect(r.m.shownAlone(in: r.m.displayedTab!) == "p1" && r.m.sizeZoom(in: r.m.displayedTab!) == "p1")
        r.clock.advance(.seconds(1))
        #expect(r.log.entries.count == 2 && c.submits.count == 1, "nothing more")
    }

    /// Restore of Herdr's zoom: the layout at once, the unzoom after the spring, the layout's size after
    /// the answer.
    @Test func restoreGoesTheSameWay() async {
        let c = zoomClient(zoomed: "p1")
        let r = await rig(c)
        let tab = r.m.displayedTab!
        #expect(r.m.shownAlone(in: tab) == "p1")
        r.m.toggleMaximize("m1", "p1")
        #expect(r.m.shownAlone(in: tab) == nil, "the layout at once")
        #expect(r.m.sizeZoom(in: tab) == "p1", "the size is still the zoom's")
        await yields()
        #expect(c.submits.isEmpty)
        r.clock.advance(.milliseconds(400))
        await settle { !r.log.entries.isEmpty }
        #expect(c.submits.map(\.input) == [#"{"pane_id":"p1","zoomed":false}"#])
        #expect(r.log.entries == ["size t1 for none"])
        r.clock.advance()
        #expect(r.log.entries == ["size t1 for none", "sent for none"])
    }

    /// Refused: the plates go back, no size is sent, the gate is let go.
    @Test func aRefusalGoesBackAndSendsNothingMore() async {
        let c = zoomClient()
        c.submitResult = { _ in
            SubmitOutcome(commandId: "c-z", status: .rejected, errorCode: "rejected", errorMessage: "busy", errorReason: "busy")
        }
        let r = await rig(c)
        let tab = r.m.displayedTab!
        let trip = r.m.toggleMaximize("m1", "p1")
        #expect(r.m.shownAlone(in: tab) == "p1")
        r.clock.advance(.milliseconds(400))
        let answer = await trip?.value
        #expect(answer.map { if case .failed = $0 { true } else { false } } == true)
        await settle { r.m.zoomChanges.byTab.isEmpty }
        #expect(r.m.shownAlone(in: tab) == nil, "back to the layout")
        r.clock.advance(.seconds(1))
        await yields()
        #expect(r.log.entries.isEmpty, "no size")
        #expect(r.rest.atRest)
        #expect(c.submits.count == 1)
    }

    /// With Reduce Motion (and on the Mac) nothing holds the plates: the same calls, at once.
    @Test func withoutASpringTheSameCallsGoAtOnce() async {
        let c = zoomClient()
        let r = await rig(c, spring: nil)
        r.m.toggleMaximize("m1", "p1")
        r.clock.advance()
        await settle { !r.log.entries.isEmpty }
        #expect(c.submits.count == 1)
        r.clock.advance()
        #expect(r.log.entries == ["size t1 for p1", "sent for p1"])
    }

    /// Maximize again before the command went takes it back: nothing is sent.
    @Test func aSecondDoubleTapDuringTheSpringTakesItBack() async {
        let c = zoomClient()
        let r = await rig(c)
        let tab = r.m.displayedTab!
        r.m.toggleMaximize("m1", "p1")
        r.m.toggleMaximize("m1", "p1")
        #expect(r.m.shownAlone(in: tab) == nil)
        r.clock.advance(.seconds(1))
        await yields()
        #expect(c.submits.isEmpty && r.log.entries.isEmpty)
        #expect(r.rest.atRest && r.rest.waitingReports == 0)
    }

    /// A gap's double tap: the ratio after the spring, the size for the new ratio right after the answer,
    /// the gate held until the catalog shows the ratio.
    @Test func aGapsRatioAndItsSizeGoTogether() async {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let log = SizeLog()
        let session = Owner()
        let catalog = CatalogRatio()
        var sent: [Double] = []
        let d = RatioDrag(rest: rest) { p in
            sent.append(p.ratio)
            return .done(resultJSON: nil)
        }
        let layout: LayoutTree = .split(.horizontal, ratio: 0.3, first: .pane("a"), second: .pane("b"))
        d.catalogRatio = { _, _ in catalog.ratio }
        d.sizeTab = { tabId in
            let r = d.sizeLayout(tabId: tabId, layout).split(at: [])?.ratio ?? 0
            log.entries.append("size \(tabId) at \(r)")
            rest.report(session) { log.entries.append("sent at \(r)") }
        }
        rest.hold(.plates, for: .milliseconds(350))
        d.ended(tabId: "t1", path: [], ratio: 0.5, catalog: 0.3)
        clock.advance(.milliseconds(300))
        await yields()
        #expect(sent.isEmpty, "nothing while the plates move")
        clock.advance(.milliseconds(100))
        await settle { !log.entries.isEmpty }
        #expect(sent == [0.5])
        #expect(log.entries == ["size t1 at 0.5"])
        clock.advance()
        #expect(log.entries == ["size t1 at 0.5", "sent at 0.5"])
        #expect(!rest.atRest, "held until the catalog shows the ratio")
        catalog.ratio = 0.5
        await settle { rest.atRest }
        #expect(rest.atRest && d.accepted == nil, "let go once the catalog shows it")
        #expect(d.ratio(tabId: "t1", path: [], catalog: 0.5) == 0.5)
    }

    /// A refused ratio: the catalog's ratio is drawn again and no size goes.
    @Test func aRefusedRatioSendsNoSize() async {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        var sized = 0
        let d = RatioDrag(rest: rest) { _ in .failed(code: "rejected", reason: "busy") }
        d.sizeTab = { _ in sized += 1 }
        d.ended(tabId: "t1", path: [], ratio: 0.5, catalog: 0.3)
        clock.advance()
        await settle { d.preview == nil }
        #expect(d.preview == nil && d.accepted == nil)
        #expect(d.ratio(tabId: "t1", path: [], catalog: 0.3) == 0.3)
        #expect(sized == 0 && rest.atRest)
    }

    /// The gate runs its reports in order; one that holds the layout (a command on its way) keeps the ones
    /// after it waiting until the layout is at rest again.
    @Test func aReportThatHoldsKeepsTheOnesAfterItWaiting() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let a = Owner(), b = Owner()
        var ran: [String] = []
        var held: LayoutHold?
        rest.report(a) { ran.append("command"); held = rest.hold() }
        rest.report(b) { ran.append("size") }
        clock.advance()
        #expect(ran == ["command"], "the size waits for the command")
        held?.release()
        clock.advance()
        #expect(ran == ["command", "size"])
    }
}
