import Foundation
import Testing
@testable import AppState

/// The workspaces this device showed in the last 24 hours (the Recent filter): kept in this
/// device's preferences, with a clock the tests set.
@Suite("Workspace visits") @MainActor
struct WorkspaceVisitsTests {
    final class Clock {
        var t = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func advance(hours: Double) { t = t.addingTimeInterval(hours * 3600) }
    }

    static let a = WorkspaceRef(machineId: "machine-a", workspaceId: "w1")
    static let b = WorkspaceRef(machineId: "machine-b", workspaceId: "w1")
    static let c = WorkspaceRef(machineId: "machine-a", workspaceId: "w2")

    @Test func aVisitIsRecentFor24Hours() {
        let clock = Clock()
        let v = WorkspaceVisits(storage: MemoryStorage(), now: { clock.t })
        #expect(v.recent.isEmpty)
        v.visit(Self.a)
        let first = clock.t
        clock.advance(hours: 1)
        v.visit(Self.b)
        #expect(v.recent == [Self.a, Self.b], "the same workspace id on two machines is two workspaces")
        #expect(v.lastVisit(Self.a) == first)
        clock.advance(hours: 22.9)
        #expect(v.recent == [Self.a, Self.b], "23.9 hours after the first visit")
        clock.advance(hours: 0.1)
        #expect(v.recent == [Self.b], "24 hours after it: gone when read, without a write")
        #expect(v.lastVisit(Self.a) == nil)
        v.visit(Self.a)
        #expect(v.recent == [Self.a, Self.b] && v.lastVisit(Self.a) == clock.t, "a new visit brings it back with its time")
    }

    @Test func persistedInThisDevicesPreferences() {
        let clock = Clock()
        let storage = MemoryStorage()
        let v = WorkspaceVisits(storage: storage, now: { clock.t })
        v.visit(Self.a)
        clock.advance(hours: 2)
        v.visit(Self.c)
        let again = WorkspaceVisits(storage: storage, now: { clock.t })
        #expect(again.recent == [Self.a, Self.c])
        #expect(again.lastVisit(Self.a) == clock.t.addingTimeInterval(-2 * 3600) && again.lastVisit(Self.c) == clock.t)
        // Another device has its own preferences: its visits are not this one's.
        let other = WorkspaceVisits(storage: MemoryStorage(), now: { clock.t })
        other.visit(Self.b)
        #expect(WorkspaceVisits(storage: storage, now: { clock.t }).recent == [Self.a, Self.c])
        #expect(storage.values.keys.sorted() == [WorkspaceVisits.key])
    }

    @Test func aWritePrunesOldVisits() throws {
        let clock = Clock()
        let storage = MemoryStorage()
        let v = WorkspaceVisits(storage: storage, now: { clock.t })
        v.visit(Self.a)
        clock.advance(hours: 25)
        v.visit(Self.b)
        let saved = try #require(storage.load([WorkspaceVisits.Visit].self, forKey: WorkspaceVisits.key))
        #expect(saved.map(\.workspace) == [Self.b], "the visit older than 24 hours is not written again")
        clock.advance(hours: 1)
        v.visit(Self.a)
        v.visit(Self.c)
        let order = try #require(storage.load([WorkspaceVisits.Visit].self, forKey: WorkspaceVisits.key)).map(\.workspace)
        #expect(Set(order) == [Self.a, Self.b, Self.c] && order.last == Self.b, "the latest first")
    }

    @Test func savedOldVisitsAreNotRecent() {
        let clock = Clock()
        let storage = MemoryStorage()
        storage.save([WorkspaceVisits.Visit(workspace: Self.a, at: clock.t.addingTimeInterval(-25 * 3600)),
                      WorkspaceVisits.Visit(workspace: Self.b, at: clock.t.addingTimeInterval(-3600))], forKey: WorkspaceVisits.key)
        #expect(WorkspaceVisits(storage: storage, now: { clock.t }).recent == [Self.b])
    }

    /// The model's visits are this device's, in its preferences; the Recent filter reads them.
    @Test func theModelsRecentListReadsTheVisits() {
        let m = AppModel(storage: MemoryStorage())
        m.attach(Fixture.client())
        m.flushNow()
        m.window.setSidebarFilter(.recent)
        #expect(m.sidebarFilter == .recent)
        #expect(m.sidebarItems(filter: .recent, search: "").map(\.id) == ["empty:recent"])
        guard let row = m.sidebar.tree.allRows.first(where: { $0.kind == .workspace }), let mid = row.machineId,
              let wid = row.workspaceId else {
            Issue.record("the fixture has a workspace")
            return
        }
        m.visits.visit(WorkspaceRef(machineId: mid, workspaceId: wid))
        #expect(m.sidebarItems(filter: .recent, search: "").contains { $0.id == row.id })
    }
}
