import AppState
import Foundation

/// A link's menu as both platforms draw it: its items are `LinkRules.menu`'s for the link's target.
struct ZeroKitLinkMenu: Equatable {
    /// The link as its message wrote it (what the open items open).
    let raw: String
    /// The menu's title: the link's target (`LinkRules.title`).
    let title: String
    /// What Copy Link Address copies: a file's address joined with the conversation's folder, else the link.
    let address: String
    let items: [LinkMenuItem]
    /// The forward of a loopback link of another machine, while one runs (what Stop Forwarding stops).
    let forwardId: String?
    /// A file link: Show Changes follows its open item once its workspace's Changes list it.
    let isFile: Bool
}

/// What a long press on touch shows over a region: a link's menu, or an image's (by its hit id).
enum ZeroKitTouchMenuTarget: Equatable {
    case link(String)
    case image(String)
}

/// The items a touch selection's edit menu has after the system's Copy, in order.
enum ZeroKitTouchCopyItem: Equatable {
    /// The selection as its rendered text (Copy gives Markdown while Copy as Markdown is on).
    case selectionPlain
    /// The message the selection starts in: as Copy copies (Markdown or plain), with its Markdown as HTML.
    case message
    /// The message as its rendered text.
    case messagePlain

    var title: String {
        switch self {
        case .selectionPlain: "Copy as Plain Text"
        case .message: "Copy Message"
        case .messagePlain: "Copy Message as Plain Text"
        }
    }
}

extension ZeroKitChatController {
    func linkMenu(_ raw: String) -> ZeroKitLinkMenu {
        let forwards = model?.forwards
        let mid = machineId
        let target = LinkRules.classify(raw) { forwards?.plan($0, machineId: mid) != nil }
        let forward = forwards?.plan(raw, machineId: mid)?.remotePort.flatMap { forwards?.forward(machineId: mid, remotePort: $0) }
        var address = raw
        var isFile = false
        if case .file(let path) = target {
            address = LinkRules.address(path, target: target, cwd: timeline.header.cwd)
            isFile = true
        }
        return ZeroKitLinkMenu(raw: raw, title: LinkRules.title(raw), address: address,
                               items: LinkRules.menu(target, forwardExists: forward != nil), forwardId: forward?.id, isFile: isFile)
    }

    /// The menu a long press on the region `hitId` shows on touch; nil: none (the press selects text).
    func touchMenuTarget(hitId: String) -> ZeroKitTouchMenuTarget? {
        if let raw = actionLinks[hitId] { return .link(raw) }
        if mediaAssetsByHitId[hitId] != nil { return .image(hitId) }
        return nil
    }

    /// The selection's extra copy items: the plain variant only while Copy gives Markdown (else it would be Copy
    /// again), the message's when the selection starts in one, its plain variant when that differs.
    static func touchCopyItems(copyMarkdown: Bool, message: (plain: String, markdown: String)?) -> [ZeroKitTouchCopyItem] {
        var items: [ZeroKitTouchCopyItem] = []
        if copyMarkdown { items.append(.selectionPlain) }
        if let message {
            items.append(.message)
            if copyMarkdown && message.markdown != message.plain { items.append(.messagePlain) }
        }
        return items
    }

    /// Whether the workspace's Changes list the file `link` names (Show Changes is offered).
    func linkHasChanges(_ link: String) async -> Bool {
        if let linkHasChange { return await linkHasChange(link) }
        guard let model else { return false }
        let pane = model.catalog.catalog(machineId)?.pane(paneId)
        return await model.resolvedChange(machineId: machineId, link: link, workspaceId: pane?.workspaceId, terminalId: pane?.terminalId,
                                          conversationId: session?.conversationId) != nil
    }

    /// A file link's Show Changes: its diff in the workspace's Changes, else the file itself (`AppModel.showChanges`).
    func showChanges(_ link: String) {
        guard let model else { return }
        let pane = model.catalog.catalog(machineId)?.pane(paneId)
        let mid = machineId, conversation = session?.conversationId
        Task { await model.showChanges(machineId: mid, link: link, workspaceId: pane?.workspaceId, terminalId: pane?.terminalId,
                                       conversationId: conversation, line: nil) }
    }

    /// Copy Forwarded Address: the address on this device a loopback link of another machine is forwarded to.
    func copyForwardedAddress(_ raw: String) {
        guard let forwards = model?.forwards else { return }
        let mid = machineId
        Task { @MainActor in
            if let u = await forwards.forwardedAddress(raw, machineId: mid) { YahuiPasteboard.copy(u) }
        }
    }

    func stopForwarding(_ forwardId: String?) {
        guard let forwardId, !forwardId.isEmpty else { return }
        model?.forwards.stop(forwardId)
    }
}
