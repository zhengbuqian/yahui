import Foundation
import Observation

/// When this device last showed each workspace, for the Recent list (the Mac sidebar's Recent
/// filter, Recent in the phone's Needs you tab). Kept in this device's preferences only: a visit
/// on another device never reaches it, and nothing is sent to a hub. Only the last 24 hours are
/// kept: older visits are dropped when read and when the next visit is written.
@MainActor @Observable public final class WorkspaceVisits {
    struct Visit: Codable, Equatable {
        var workspace: WorkspaceRef
        var at: Date
    }

    public static let key = "yahui.workspaceVisits"
    /// How long a visit keeps a workspace in Recent.
    public static let window: TimeInterval = 24 * 60 * 60

    /// The last visit of each workspace (older ones may remain until the next write).
    private var visits: [WorkspaceRef: Date]
    @ObservationIgnored private let storage: PreferenceStorage
    @ObservationIgnored private let now: () -> Date

    public init(storage: PreferenceStorage, now: @escaping () -> Date = Date.init) {
        self.storage = storage
        self.now = now
        let saved = storage.load([Visit].self, forKey: Self.key) ?? []
        visits = Dictionary(saved.map { ($0.workspace, $0.at) }, uniquingKeysWith: max)
    }

    /// `workspace` is the one shown on this device now.
    public func visit(_ workspace: WorkspaceRef) {
        let t = now()
        var next = visits.filter { Self.fresh($0.value, at: t) }
        next[workspace] = t
        visits = next
        let saved = next.map { Visit(workspace: $0.key, at: $0.value) }
            .sorted { ($0.at, $0.workspace.machineId, $0.workspace.workspaceId) > ($1.at, $1.workspace.machineId, $1.workspace.workspaceId) }
        storage.save(saved, forKey: Self.key)
    }

    /// The workspaces shown on this device in the last 24 hours.
    public var recent: Set<WorkspaceRef> {
        let t = now()
        return Set(visits.filter { Self.fresh($0.value, at: t) }.keys)
    }

    /// When `workspace` was last shown here, within the last 24 hours.
    public func lastVisit(_ workspace: WorkspaceRef) -> Date? {
        visits[workspace].flatMap { Self.fresh($0, at: now()) ? $0 : nil }
    }

    static func fresh(_ visit: Date, at t: Date) -> Bool { t.timeIntervalSince(visit) < window }
}
