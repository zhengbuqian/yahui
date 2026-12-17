import Foundation
import Observation

// Herdr addresses in chat messages (docs/01-overview/01.03-product-features.md, links in messages): the chat page finds
// them by their shape and posts the address as written; here it is matched against the machines and the
// catalog this client already holds (no request to the hub or to Herdr), and the window jumps to the one pane
// it names, after a confirmation unless the user chose "Don't ask again" on this device.

/// What a written Herdr address names among the panes this client knows.
public enum HerdrAddressMatch: Equatable, Sendable {
    case pane(PaneLocation)
    /// Not an address, or no pane has it.
    case none
    /// More than one pane has it (two machines with the same name, say).
    case several
}

/// One machine as Herdr addresses name it: Copy Herdr Address writes `herdrName`, else `label`.
public struct HerdrAddressMachine: Equatable, Sendable {
    public var id: String
    public var label: String
    public var herdrName: String?

    public init(id: String, label: String, herdrName: String?) {
        self.id = id; self.label = label; self.herdrName = herdrName
    }
}

public enum HerdrAddressRules {
    /// The parts of `text` (`machine:workspace:tab:pane`, `workspace:tab:pane` or `tab:pane`): two to four,
    /// none empty; nil for anything else.
    public static func parts(_ text: String) -> [String]? {
        let p = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (2...4).contains(p.count), !p.contains(where: \.isEmpty) else { return nil }
        return p
    }

    /// The pane `text` names. A machine left out is `machineId`'s, a workspace left out `workspaceId`'s (the
    /// pane the message is shown in). A written machine matches the name Copy Herdr Address writes (Herdr's
    /// name, else Yahui's label) or the label, letter case aside. Exactly one pane must match.
    public static func resolve(_ text: String, machineId: String, workspaceId: String?, machines: [HerdrAddressMachine],
                               catalogs: [CatalogSnapshot]) -> HerdrAddressMatch {
        guard let p = parts(text) else { return .none }
        let wanted: Set<String>
        switch p.count {
        case 4:
            let name = p[0].lowercased()
            wanted = Set(machines.filter { m in
                [m.herdrName, m.label].contains { $0?.lowercased() == name }
            }.map(\.id))
        default:
            wanted = [machineId]
        }
        // The address after the machine, as the catalog keeps it (`w1:t2:p3`).
        let local = p.count == 4 ? Array(p.dropFirst()) : p
        var found: [PaneLocation] = []
        for c in catalogs where wanted.contains(c.machineId) {
            for pane in c.panes {
                guard let a = pane.herdrAddress, let mine = parts(a), mine.count == 3 else { continue }
                if local.count == 2 {
                    // `tab:pane`: in the message's own workspace.
                    guard pane.workspaceId == workspaceId, Array(mine.dropFirst()) == local else { continue }
                } else if mine != local {
                    continue
                }
                found.append(PaneLocation(machineId: c.machineId, workspaceId: pane.workspaceId, tabId: pane.tabId, paneId: pane.id))
            }
        }
        switch found.count {
        case 1: return .pane(found[0])
        case 0: return .none
        default: return .several
        }
    }
}

/// The jump confirmation (`AppModel.openHerdrAddress`): where to, from where.
public struct HerdrJumpAsk: Equatable, Sendable, Identifiable {
    public let id = UUID()
    /// As the message wrote it.
    public var address: String
    public var target: PaneLocation
    /// The pane of the message's page (where the user was), when known.
    public var from: PaneLocation?
    /// The target in words: machine › workspace › tab › pane.
    public var targetName: String
    /// After the jump the platform offers the way back (the iPhone's Pane menu): the question says so.
    public var offersReturn: Bool

    public init(address: String, target: PaneLocation, from: PaneLocation?, targetName: String, offersReturn: Bool = false) {
        self.address = address; self.target = target; self.from = from; self.targetName = targetName; self.offersReturn = offersReturn
    }

    /// What the question says under its title: the target, and the way back where there is one.
    public var message: String {
        offersReturn ? targetName + "\n\n" + L10n.t("herdrLink.returnNote") : targetName
    }
}

/// "Don't ask again" of the jump confirmation, kept on this device; Settings › Chat turns the question back on.
@MainActor @Observable public final class HerdrLinkPreference {
    /// A click on a Herdr address jumps without asking.
    public private(set) var jumpsWithoutAsking: Bool
    @ObservationIgnored private let storage: PreferenceStorage

    public init(storage: PreferenceStorage) {
        self.storage = storage
        jumpsWithoutAsking = storage.load(Bool.self, forKey: PreferenceKey.herdrJumpWithoutAsking) ?? false
    }

    public func setJumpsWithoutAsking(_ on: Bool) {
        guard on != jumpsWithoutAsking else { return }
        jumpsWithoutAsking = on
        storage.save(on, forKey: PreferenceKey.herdrJumpWithoutAsking)
    }

    /// Settings' "Ask before jumping to a pane": the same preference, said the positive way.
    public var asksBeforeJumping: Bool {
        get { !jumpsWithoutAsking }
        set { setJumpsWithoutAsking(!newValue) }
    }
}

extension MachineInfo {
    /// The machine's name in a Herdr address (`AppModel.herdrAddress`): Herdr's own name of it, else Yahui's label.
    var herdrAddressName: String { herdrName ?? label }
}

extension AppModel {
    /// What `address` (as a message wrote it) names, from the pane `paneId` of `machineId` the message is shown in.
    public func resolveHerdrAddress(_ address: String, machineId: String, paneId: String) -> HerdrAddressMatch {
        let workspace = catalog.catalog(machineId)?.pane(paneId)?.workspaceId
            ?? window.selectedWorkspace.flatMap { $0.machineId == machineId ? $0.workspaceId : nil }
        return HerdrAddressRules.resolve(address, machineId: machineId, workspaceId: workspace,
                                         machines: connection.machines.map { HerdrAddressMachine(id: $0.id, label: $0.label, herdrName: $0.herdrName) },
                                         catalogs: Array(catalog.catalogs.values))
    }

    /// A Herdr address clicked in a chat message of the pane `paneId`: the one pane it names, after the
    /// confirmation (`dialogs.herdrJump`) unless the user chose not to be asked; no unique pane: one sentence
    /// in a toast, and nothing moves.
    public func openHerdrAddress(_ address: String, machineId: String, paneId: String) {
        switch resolveHerdrAddress(address, machineId: machineId, paneId: paneId) {
        case .none:
            commands.toasts.show(.info, L10n.t("herdrLink.noPane", address), key: "herdr:link")
        case .several:
            commands.toasts.show(.info, L10n.t("herdrLink.severalPanes", address), key: "herdr:link")
        case .pane(let target):
            let from = catalog.catalog(machineId)?.pane(paneId).map {
                PaneLocation(machineId: machineId, workspaceId: $0.workspaceId, tabId: $0.tabId, paneId: paneId)
            } ?? currentLocation
            if herdrLinks.jumpsWithoutAsking {
                jump(to: target, from: from)
            } else {
                dialogs.herdrJump = HerdrJumpAsk(address: address, target: target, from: from, targetName: herdrTargetName(target),
                                                 offersReturn: from != nil && jumpOffersReturn())
            }
        }
    }

    /// Jump (and, with `dontAskAgain`, never ask on this device again).
    public func confirmHerdrJump(dontAskAgain: Bool = false) {
        guard let ask = dialogs.herdrJump else { return }
        dialogs.herdrJump = nil
        dialogs.closed(.succeeded)
        if dontAskAgain { herdrLinks.setJumpsWithoutAsking(true) }
        jump(to: ask.target, from: ask.from)
    }

    public func cancelHerdrJump() {
        guard dialogs.herdrJump != nil else { return }
        dialogs.herdrJump = nil
        dialogs.closed(.cancelled)
    }

    /// The window shows `target`: the platform's own way (`paneJump`: the iPhone's screens), else this window's
    /// selection (workspace, tab, focused pane), which Back then leads away from.
    func jump(to target: PaneLocation, from: PaneLocation?) {
        if let paneJump, paneJump(target, from) { return }
        select(workspace: WorkspaceRef(machineId: target.machineId, workspaceId: target.workspaceId))
        window.selectTab(target.tabId, in: target.workspaceId)
        window.focusPane(target.paneId, in: target.tabId)
        focusArea = .panes
    }

    /// The pane in words, as the confirmation shows it.
    func herdrTargetName(_ l: PaneLocation) -> String {
        let c = catalog.catalog(l.machineId)
        return [machineName(l.machineId), workspaceName(c?.workspace(l.workspaceId)), tabName(c?.tab(l.tabId)),
                paneName(l.paneId, machineId: l.machineId)].joined(separator: " › ")
    }
}
