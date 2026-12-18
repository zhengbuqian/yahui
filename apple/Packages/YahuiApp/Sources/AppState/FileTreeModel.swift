import Foundation
import Observation

/// The file tree of one root (a workspace's checkout) for the panel: the
/// client library's `FileTree` (prefetched three levels; expanding loads
/// further; a heavy directory only when expanded; reloads on changes) as rows
/// to draw. A workspace switch drops it and makes a new one, so an answer for
/// the previous root never paints here; so does a new client (`api`;
/// `AppModel.fileTree`).
@MainActor @Observable public final class FileTreeModel {
    public struct Row: Identifiable, Equatable {
        /// The path relative to the root.
        public var id: String
        public var name: String
        public var depth: Int
        public var entry: FileEntry
        public var expanded: Bool
        /// Waiting for this directory's entries.
        public var loading: Bool
        /// A directory with more entries than loaded: a "Load more" row follows.
        public var more: Bool
    }

    /// The files API the tree was made with (the client's): another one makes another tree.
    public let api: any FilesAPI
    public let machineId: String
    public let scope: FileScope
    public private(set) var dirs: [String: FileDir] = [:]
    public private(set) var expanded: Set<String> = [""]
    /// The root's directory once known.
    public private(set) var root: FileRoot?
    /// Why the root (or a directory) could not be listed, as answered: `no_route`,
    /// `runtime_offline`, `root_gone`, `permission_denied`, `not_found`, `protocol_unavailable`, …
    public private(set) var failures: [String: FilesError] = [:]
    /// Rows to draw (directories first; expanded ones followed by their entries).
    public private(set) var rows: [Row] = []
    /// The picked row (its path), as the Changes list keeps its own (`ChangesModel.selection`): it
    /// lives with the tree, so it is there again when the inspector comes back, and goes with it.
    public var selection: String?
    /// The root's first listing arrived (or failed): the time to first paint is measured from `started`.
    public private(set) var firstPaint: Date?
    public let started = Date()

    @ObservationIgnored nonisolated(unsafe) private let handle: (any FileTreeHandle)?
    @ObservationIgnored nonisolated(unsafe) private var task: Task<Void, Never>?

    /// `expanded`: the folders open (another client's tree of the same root had them open).
    public init(api: any FilesAPI, machineId: String, scope: FileScope, expanded: Set<String> = [""]) {
        self.api = api
        self.machineId = machineId
        self.scope = scope
        self.expanded = expanded.union([""])
        handle = api.fileTree(machineId: machineId, scope: scope)
        // No tree from the API: the root waits. A failure is only ever an answer (`protocol_unavailable`
        // too: the far side's, from the versions it negotiated).
        guard let handle else { return }
        for p in self.expanded.sorted() { if let d = handle.expand(p) { dirs[p] = d } }
        task = Task { [weak self] in
            while let e = await handle.next() {
                // Closed (its client replaced): what still arrives is not shown.
                guard let self, !Task.isCancelled else { return }
                self.apply(e)
            }
        }
        rebuild()
    }

    deinit {
        task?.cancel()
        handle?.close()
    }

    public func close() {
        task?.cancel()
        handle?.close()
    }

    public var rootFailure: FilesError? { dirs[""] == nil ? failures[""] : nil }
    /// Waiting for the root's first listing.
    public var rootLoading: Bool { dirs[""] == nil && failures[""] == nil }

    func apply(_ e: FileTreeEvent) {
        switch e {
        case .loaded(let paths):
            for p in paths { if let d = handle?.dir(p) { dirs[p] = d; failures[p] = nil } }
            if root == nil { root = handle?.root() }
        case .failed(let path, let code, let message):
            failures[path] = FilesError(code: code, message: message)
        case .reset:
            dirs = [:]
            root = handle?.root()
            for p in expanded { if let d = handle?.expand(p) { dirs[p] = d } }
        case .lagged:
            for p in expanded { if let d = handle?.dir(p) { dirs[p] = d } }
        }
        if firstPaint == nil, dirs[""] != nil || failures[""] != nil { firstPaint = Date() }
        rebuild()
    }

    public func toggle(_ path: String) {
        if expanded.contains(path) { collapse(path) } else { expand(path) }
    }

    public func expand(_ path: String) {
        expanded.insert(path)
        if let d = handle?.expand(path) { dirs[path] = d }
        rebuild()
    }

    public func collapse(_ path: String) {
        guard !path.isEmpty else { return }
        expanded.remove(path)
        handle?.collapse(path)
        rebuild()
    }

    public func loadMore(_ path: String) {
        guard let handle else { return }
        Task { [weak self] in
            if let d = try? await handle.loadMore(path) { self?.dirs[path] = d; self?.rebuild() }
        }
    }

    public func refresh() { handle?.refresh() }

    /// The path of a child of `dir`.
    public static func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : dir + "/" + name }

    /// Whether the panel shows an entry: everything the source lists except git's own `.git` (a
    /// directory, or a file in a linked worktree), at any depth. Other dot names stay (dimmed).
    public static func listed(_ e: FileEntry) -> Bool { e.name != ".git" }

    func rebuild() {
        var out: [Row] = []
        func walk(_ path: String, _ depth: Int) {
            guard let d = dirs[path] else { return }
            for e in d.entries where Self.listed(e) {
                let p = Self.join(path, e.name)
                let open = e.isDirectory && expanded.contains(p)
                out.append(Row(id: p, name: e.name, depth: depth, entry: e, expanded: open,
                               loading: open && dirs[p] == nil && failures[p] == nil,
                               more: open && (dirs[p]?.nextCursor != nil)))
                if open { walk(p, depth + 1) }
            }
        }
        walk("", 0)
        if out != rows { rows = out }
    }
}

extension AppModel {
    /// The Files tab's tree of a root, made with the client's files API and kept while both are the same.
    /// A new client's tree of the same root opens the folders the old one had open and keeps its pick; another
    /// root's starts closed. None without an API (no client yet): the pane waits.
    public func fileTree(machineId: String, scope: FileScope) -> FileTreeModel? {
        guard let api = filesAPI else { return nil }
        let old = tree
        if let old, old.api === api, old.machineId == machineId, old.scope == scope { return old }
        old?.close()
        let same = old.map { $0.machineId == machineId && $0.scope == scope } ?? false
        let t = FileTreeModel(api: api, machineId: machineId, scope: scope, expanded: same ? old?.expanded ?? [""] : [""])
        if same { t.selection = old?.selection }
        tree = t
        return t
    }

    /// No workspace shown: the tree goes.
    public func dropFileTree() {
        tree?.close()
        tree = nil
    }
}
