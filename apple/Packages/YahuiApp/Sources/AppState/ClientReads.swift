import Foundation

// A read (a directory listing, a file, a diff, a path resolution) belongs to the client it was asked
// from, and is answered only by a client that reaches its machine. When the client is replaced (a new
// invite, the app's own hub started again), a read on its way is asked again from the new client: the
// old client's failure or late answer is never shown or adopted. When the same client loses its link to
// the machine (its hub restarting, a network change), a read that fails because no hub reaches the
// machine (`no_route`, `runtime_offline`) is no answer either: it is asked again when the machine's link
// changes, or once a second, for as long as the link went down less than `readLinkWait` ago. A machine
// down for longer answers such a read with that failure at once (the viewer's offline state, a menu
// without the items that needed the read). The models bound to one client's API (the Files tree, the
// Changes lists) are closed with it and made again from the new one (`fileTree`, `changesModel`).

extension AppModel {
    /// How long after its machine's link went down a read that fails for it waits for the link to come back:
    /// longer than a hub restart and the client's dial again after it (the client dials again at most 5 s
    /// after the last try).
    public static let readLinkWaitDefault: TimeInterval = 10

    /// The failure of a read whose client has no route to the machine at the moment.
    nonisolated static func linkDown(_ e: any Error) -> Bool {
        guard let f = e as? FilesError else { return false }
        return f.code == "no_route" || f.code == "runtime_offline"
    }

    /// `read` with the client's files API on `machineId`: asked again with the next client's when the client
    /// is replaced before it answers (with none, once one is attached), and when the machine's link is down
    /// (see the top of this file). Returns or throws only what the client attached at the end answered.
    public func withFiles<T>(machineId: String, _ read: @MainActor (any FilesAPI) async throws -> T) async throws -> T {
        try await onClient(machineId, { $0.filesAPI }, read)
    }

    /// `read` with the client's git API on `machineId`, as `withFiles`.
    public func withGit<T>(machineId: String, _ read: @MainActor (any GitAPI) async throws -> T) async throws -> T {
        try await onClient(machineId, { $0.gitAPI }, read)
    }

    private func onClient<A, T>(_ machineId: String, _ current: @MainActor (AppModel) -> A?,
                                _ read: @MainActor (A) async throws -> T) async throws -> T {
        // The first failure for a link down while the machine was still shown reachable.
        var failedAt: Date?
        while true {
            try Task.checkCancellation()
            guard let api = current(self) else {
                await nextLinkChange(until: nil)
                continue
            }
            let answer: Result<T, any Error>
            do { answer = .success(try await read(api)) } catch { answer = .failure(error) }
            try Task.checkCancellation()
            guard let now = current(self), (now as AnyObject) === (api as AnyObject) else { continue }
            if case .failure(let e) = answer, Self.linkDown(e) {
                let t = Date()
                if failedAt == nil { failedAt = t }
                let deadline = (linkDownSince(machineId) ?? failedAt ?? t).addingTimeInterval(readLinkWait)
                if t < deadline {
                    await nextLinkChange(until: min(deadline, t.addingTimeInterval(1)))
                    continue
                }
            }
            return try answer.get()
        }
    }

    /// When the machine's link went down, as this client saw it: nil while the machine is shown reachable; the
    /// client's start for a machine it has not listed yet.
    func linkDownSince(_ machineId: String) -> Date? {
        if connection.machine(machineId)?.reachable == true { return nil }
        return linkDown[machineId] ?? clientSince
    }

    /// Returns once the client is replaced, a machine's link goes up or down, `until` passes, or the task is
    /// cancelled.
    private func nextLinkChange(until: Date?) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { c.resume(); return }
                readWaiters[id] = c
                if let until {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
                        self?.readWaiters.removeValue(forKey: id)?.resume()
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.readWaiters.removeValue(forKey: id)?.resume() }
        }
    }

    private func wakeReads() {
        let waiting = readWaiters
        readWaiters = [:]
        for c in waiting.values { c.resume() }
    }

    /// After the connection was read again: which machines' links went down and when, and the reads waiting for
    /// a link look again when one went up or down.
    func followLinks() {
        var changed = false
        let t = Date()
        for m in connection.machines {
            if m.reachable {
                if linkDown.removeValue(forKey: m.id) != nil { changed = true }
            } else if linkDown[m.id] == nil {
                linkDown[m.id] = t
                changed = true
            }
        }
        if changed { wakeReads() }
    }

    /// The client or a test's API was replaced: the models another API made are closed (nothing they
    /// still receive is shown), and the reads waiting for a client look again.
    func clientReplaced() {
        for (k, c) in changesModels where c.api !== gitAPI {
            c.close()
            changesModels[k] = nil
            changesOrder.removeAll { $0 == k }
        }
        if let t = tree, t.api !== filesAPI { t.close() }
        linkDown = [:]
        clientSince = client == nil ? nil : Date()
        wakeReads()
    }
}
