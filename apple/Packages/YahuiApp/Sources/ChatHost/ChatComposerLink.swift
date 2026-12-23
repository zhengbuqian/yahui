import AppState
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// What the native message box's actions go to and where its state comes from: the chat page
/// (`ChatWebComposerBackend`, the page keeps the composer's rules) or ZeroKit's composer model
/// (`ZeroKitComposerBackend`). Each action is one of the box's own; the backend applies its rules to it.
@MainActor public protocol ChatComposerBackend: AnyObject {
    /// The pane the box belongs to (nil: none yet).
    var pane: (machineId: String, paneId: String)? { get }
    /// Show or Hide Composer: the user hid this pane's box (kept in the chat store).
    var composerHidden: Bool { get }
    /// The field's text changed.
    func input(_ text: String)
    /// Send, or Stop while the button is Stop.
    func send()
    /// A status line's or the hint's action, or the answer to Send anyway (`ComposerBox.Status.Act.act`).
    func act(_ kind: String)
    /// A model or effort chosen in the sheet.
    func setting(_ category: String, _ value: String)
    /// A setting chosen in the agent's own picker (its command typed in the terminal).
    func picker(_ category: String)
    /// The context ring's popover shown or closed.
    func context(_ open: Bool)
    /// A sub-agent row of the tasks sheet.
    func task(_ id: String)
    /// A finished row of the tasks sheet dismissed, with the finished rows beneath it; every finished row (Dismiss
    /// Completed, Dismiss All); the call that launched a row's task shown in the conversation. Offered only on rows
    /// that say so (`ComposerBox.Tasks.Row.dismissable`, `jumps`).
    func dismissTask(_ id: String)
    func dismissFinishedTasks()
    func jumpToTask(_ id: String)
    /// "+": `photos` or `files`.
    func attach(_ source: String)
    /// An attachment chip's `remove` or `retry`.
    func file(_ kind: String, _ id: String)
    /// A send waiting for its uploads, cancelled.
    func cancelQueued()
    /// The field took the keyboard.
    func focused()
    /// A session link (its pull request).
    func open(_ url: String)
    /// Text dropped on the box, at the draft's end (`quote`: a quote dragged out of a transcript).
    func dropText(_ text: String, quote: Bool)
    /// A file or an image dropped on the box, under the host's limits.
    func dropFile(_ suggested: String?, type: UTType, data: Data)
    /// A row of the box's `/` list chosen (its command's text). The box draws the list only from a state that has
    /// one (`ComposerBox.commands`), which the chat page never gives: it draws its own.
    func command(_ text: String)
    /// The box's `/` list closed by the user (a tap outside it, the keyboard put away).
    func dismissCommands()
}

/// The native message box on touch (the iPhone's pane, the iPad's chat plate) and its backend. The backend keeps
/// the composer's rules and gives the state the box shows (`composerState`, as the page's JSON); the box's
/// actions go to the backend, which sends, stops, retries and sets as its own composer would. The attachment
/// chips come from the host directly (their thumbnails never pass through the state).
@MainActor @Observable public final class ChatComposerLink {
    /// The backend's last state (JSON; AppState's `ComposerBox` reads it).
    public private(set) var stateJSON: String?
    /// The page's load: a page loaded again counts its text revisions from 0.
    public private(set) var epoch = 0
    /// The draft's attachments.
    public private(set) var files: [ComposerAttachment] = []
    /// The host asks the field to take the keyboard (the handoff from the pane's terminal); the box clears it.
    public var focusPending = false
    /// Show or Hide Composer: the user hid this pane's box.
    public var hidden: Bool { backend?.composerHidden ?? false }
    public internal(set) var automaticallyHidden = false
    public var isHidden: Bool { hidden || automaticallyHidden }

    /// Where the box's actions go; nil: nowhere (the box shows its initial state).
    @ObservationIgnored public var backend: (any ChatComposerBackend)?
    @ObservationIgnored private var thumbs: [String: CGImage] = [:]
    /// The boxes that draw this link, each told after every change of the state, a page load or a focus request, in
    /// the turn it was made in: a box draws a change in the frame the conversation draws it (a send's bubble with the
    /// box empty).
    @ObservationIgnored private var watchers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    init() {}

    /// The pane the box belongs to.
    public var pane: (machineId: String, paneId: String)? { backend?.pane }
    /// `machine/pane` of the chat: which chat holds the keyboard (KeyboardHandoff).
    var paneKey: String? { pane.map { "\($0.machineId)/\($0.paneId)" } }

    func pageLoaded() { epoch += 1; stateJSON = nil; changed() }
    func update(_ json: String) {
        guard json != stateJSON else { return }
        stateJSON = json
        changed()
    }
    func requestFocus() { focusPending = true; changed() }

    /// `owner` is told of each change (`watchers`) until it stops watching.
    func watch(_ owner: AnyObject, _ changed: @escaping @MainActor () -> Void) { watchers[ObjectIdentifier(owner)] = changed }
    func unwatch(_ owner: AnyObject) { watchers[ObjectIdentifier(owner)] = nil }
    private func changed() { for w in Array(watchers.values) { w() } }

    func setFiles(_ chips: [AttachmentChip]) {
        var keep: [String: CGImage] = [:]
        files = chips.map { c in
            var img: CGImage?
            if c.thumb != nil || (c.mime ?? "").hasPrefix("image/") {
                img = thumbs[c.id] ?? Self.thumbnail(c)
                keep[c.id] = img
            }
            return ComposerAttachment(id: c.id, name: c.name, state: c.state, fraction: c.size > 0 ? min(1, Double(c.sent) / Double(c.size)) : 0,
                                      error: c.error, canRetry: c.path != nil || c.data != nil, thumbnail: img)
        }
        thumbs = keep
    }

    /// A small image of an image chip (its bytes, else its data URL), once per chip.
    private static func thumbnail(_ c: AttachmentChip) -> CGImage? {
        let data = c.data ?? c.thumb.flatMap { u in u.range(of: ";base64,").flatMap { Data(base64Encoded: String(u[$0.upperBound...])) } }
        guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 120,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
    // MARK: - The box's actions (the backend applies its rules to each)

    public func input(_ text: String) { backend?.input(text) }
    public func send() { backend?.send() }
    /// check, resolve, retry, dismiss, dismiss-receipt, open-terminal, resolve-gate, verify-session, anyway,
    /// anyway-go, anyway-cancel.
    public func act(_ kind: String) { backend?.act(kind) }
    public func setting(_ category: String, _ value: String) { backend?.setting(category, value) }
    public func picker(_ category: String) { backend?.picker(category) }
    /// The context ring's popover shown or closed: while it is shown the backend reads the agent's breakdown and
    /// puts it in the state (`context.detail`); shown again after a failed read, it reads again.
    public func context(_ open: Bool) { backend?.context(open) }
    /// A sub-agent row of the tasks sheet: the backend shows its conversation, which the tasks sheet pushes
    /// (`SubagentSheets.inTasks`).
    public func task(_ id: String) { backend?.task(id) }
    public func dismissTask(_ id: String) { backend?.dismissTask(id) }
    public func dismissFinishedTasks() { backend?.dismissFinishedTasks() }
    public func jumpToTask(_ id: String) { backend?.jumpToTask(id) }
    public func attach(_ source: String) { backend?.attach(source) }
    public func removeFile(_ id: String) { backend?.file("remove", id) }
    public func retryFile(_ id: String) { backend?.file("retry", id) }
    public func cancelQueued() { backend?.cancelQueued() }
    public func focused() { backend?.focused() }
    public func open(_ url: String) { backend?.open(url) }
    func dropText(_ text: String, quote: Bool) { backend?.dropText(text, quote: quote) }
    /// A row of the `/` list: its command put in the box.
    public func command(_ text: String) { backend?.command(text) }
    /// The `/` list closed for the word typed.
    public func dismissCommands() { backend?.dismissCommands() }
}

/// The chat page as the box's backend: every action is the page's `yahuiChat.composer.*`, which applies the web
/// composer's rules; the page posts the state back (`composerState`).
@MainActor final class ChatWebComposerBackend: ChatComposerBackend {
    private weak var controller: ChatWebController?
    /// Runs a script in the page.
    private let run: @MainActor (String) -> Void

    init(controller: ChatWebController) {
        self.controller = controller
        run = { [weak controller] in controller?.call($0) }
    }

    /// A backend whose scripts go to `run` (no page).
    init(run: @escaping @MainActor (String) -> Void) {
        self.run = run
    }

    var pane: (machineId: String, paneId: String)? { controller.map { ($0.machineId, $0.paneId) } }
    var composerHidden: Bool { controller?.composerHidden ?? false }

    /// The script that calls the page's `yahuiChat.composer.<fn>` with `args` (each already a script value).
    static func script(_ fn: String, _ args: [String]) -> String {
        "yahuiChat.composer.\(fn)(\(args.joined(separator: ",")))"
    }

    private func page(_ fn: String, _ args: String...) { run(Self.script(fn, args)) }

    func input(_ text: String) { page("input", ChatWebController.js(text)) }
    func send() { page("send") }
    func act(_ kind: String) { page("act", ChatWebController.js(kind)) }
    func setting(_ category: String, _ value: String) { page("setting", ChatWebController.js(category), ChatWebController.js(value)) }
    func picker(_ category: String) { page("picker", ChatWebController.js(category)) }
    func context(_ open: Bool) { page("context", open ? "true" : "false") }
    func task(_ id: String) { page("task", ChatWebController.js(id)) }
    /// The page's rows offer neither (they carry no `dismissable` or `jump`).
    func dismissTask(_ id: String) {}
    func dismissFinishedTasks() {}
    func jumpToTask(_ id: String) {}
    func attach(_ source: String) { page("attach", ChatWebController.js(source)) }
    func file(_ kind: String, _ id: String) { page("file", ChatWebController.js(kind), ChatWebController.js(id)) }
    func cancelQueued() { page("cancelQueued") }
    func focused() { page("focused") }
    /// As a link of the page.
    func open(_ url: String) { controller?.open(link: url) }
    func dropText(_ text: String, quote: Bool) { page("drop", ChatWebController.js(text), quote ? "true" : "false") }
    func dropFile(_ suggested: String?, type: UTType, data: Data) {
        #if os(iOS)
        controller?.dropFile(suggested, type: type, data: data)
        #endif
    }
    /// The page draws its own `/` list and takes its rows there: the box draws none for it.
    func command(_ text: String) {}
    func dismissCommands() {}
}

#if os(iOS)
/// The text of the last selection dragged out of a transcript (any pane's page posts `quoteDrag` as the drag
/// starts): a drop of the same text on a message box is that quote.
@MainActor enum QuoteDrag {
    static var text: String?
    static var at = Date.distantPast

    static func started(_ t: String) { text = t; at = Date() }

    /// Whether `dropped` is the quote being dragged (whitespace aside: the drag's text and the selection's
    /// may break lines differently).
    static func matches(_ dropped: String, now: Date = Date()) -> Bool {
        guard let text, now.timeIntervalSince(at) < 300 else { return false }
        return squeeze(dropped) == squeeze(text)
    }

    nonisolated static func squeeze(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

extension ChatComposerLink {
    /// Items dropped on the box (an iPad plate): files and images attach under the host's limits, as a drop
    /// on the page does; text goes into the draft (a quote out of a transcript as a Markdown quote).
    public func drop(_ providers: [NSItemProvider]) -> Bool {
        guard backend != nil, !providers.isEmpty else { return false }
        for p in providers {
            let types = p.registeredTypeIdentifiers.compactMap { UTType($0) }
            if types.contains(where: { $0.conforms(to: .plainText) }), !types.contains(where: { $0.conforms(to: .image) }) {
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    guard let s else { return }
                    Task { @MainActor [weak self] in self?.dropText(s, quote: QuoteDrag.matches(s)) }
                }
            } else if let type = types.first(where: { $0.conforms(to: .data) }) {
                let suggested = p.suggestedName
                p.loadDataRepresentation(forTypeIdentifier: type.identifier) { d, _ in
                    guard let d else { return }
                    Task { @MainActor [weak self] in self?.backend?.dropFile(suggested, type: type, data: d) }
                }
            }
        }
        return true
    }
}
#endif

/// An attachment chip of the native box.
public struct ComposerAttachment: Identifiable, Equatable {
    public let id: String
    public let name: String
    /// `preparing`, `uploading`, `ready`, `failed`.
    public let state: String
    /// How much is uploaded (0…1).
    public let fraction: Double
    public let error: String?
    public let canRetry: Bool
    public let thumbnail: CGImage?

    public static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.name == b.name && a.state == b.state && a.fraction == b.fraction && a.error == b.error
            && a.canRetry == b.canRetry && a.thumbnail === b.thumbnail
    }
}
