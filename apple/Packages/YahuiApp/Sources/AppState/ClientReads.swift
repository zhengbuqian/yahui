import Foundation

// A read (a directory listing, a file, a diff, a path resolution) belongs to the client it was asked
// from. When the client is replaced (its hub restarted, a reconnect), a read on its way is asked again
// from the new client: the old client's failure or late answer is never shown or adopted. The models
// bound to one client's API (the Files tree, the Changes lists) are closed with it and made again from
// the new one (`fileTree`, `changesModel`).

extension AppModel {
    /// `read` with the client's files API, asked again with the next client's when the client is replaced
    /// before it answers (with none, once one is attached). Returns or throws only what the client
    /// attached at the end answered.
    public func withFiles<T>(_ read: @MainActor (any FilesAPI) async throws -> T) async throws -> T {
        try await onClient({ $0.filesAPI }, read)
    }

    /// `read` with the client's git API, as `withFiles`.
    public func withGit<T>(_ read: @MainActor (any GitAPI) async throws -> T) async throws -> T {
        try await onClient({ $0.gitAPI }, read)
    }

    private func onClient<A, T>(_ current: @MainActor (AppModel) -> A?, _ read: @MainActor (A) async throws -> T) async throws -> T {
        while true {
            try Task.checkCancellation()
            guard let api = current(self) else {
                await nextClient()
                continue
            }
            let answer: Result<T, any Error>
            do { answer = .success(try await read(api)) } catch { answer = .failure(error) }
            try Task.checkCancellation()
            if let now = current(self), (now as AnyObject) === (api as AnyObject) { return try answer.get() }
        }
    }

    /// Returns once the client or a test's API is replaced (or the task is cancelled).
    private func nextClient() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { c.resume() } else { clientWaiters[id] = c }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.clientWaiters.removeValue(forKey: id)?.resume() }
        }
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
        let waiting = clientWaiters
        clientWaiters = [:]
        for c in waiting.values { c.resume() }
    }
}
