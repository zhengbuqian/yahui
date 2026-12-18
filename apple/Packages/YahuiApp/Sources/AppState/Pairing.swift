import Foundation

/// Where the paired invites live (the Keychain in the app, memory in tests).
/// The text holds device private keys: it is never logged or shown.
public protocol InviteVault: AnyObject {
    func load() -> String?
    func save(_ text: String) throws
    func clear()
}

public final class MemoryVault: InviteVault {
    public var text: String?
    public init(_ text: String? = nil) { self.text = text }
    public func load() -> String? { text }
    public func save(_ text: String) throws { self.text = text }
    public func clear() { text = nil }
}

/// What the app may show of one credential (no key).
public struct InviteSummary: Equatable, Sendable, Identifiable {
    public var gatewayId: String
    public var deviceId: String
    public var addresses: [String]
    public var readOnly: Bool
    /// The hub whose directory gave this credential (a machine hub); nil: paired on this device.
    public var manager: String? = nil
    public var id: String { "\(gatewayId)/\(deviceId)" }
}

public enum PairingError: Error, Equatable, Sendable {
    case empty
    case notJSON
    case missing(String)
    /// The vault did not keep the pairing (the Keychain refused it): the system's words, when it has them.
    case notSaved(String?)

    public var message: String {
        switch self {
        case .empty: "Paste a hub credential (`yahui-gateway hub device add --generate-key`)."
        case .notJSON: "This is not a hub credential. Phones pair with the Mac's pairing code instead."
        case .missing(let f): "This credential has no \(f)."
        case .notSaved(let why?): L10n.t("pairing.notSavedBecause", why)
        case .notSaved(nil): L10n.t("pairing.notSaved")
        }
    }

    /// A vault's failed save as a pairing error, with the system's words when the error carries them (the
    /// description it was given, not a generic one made up from its code).
    public static func notSaved(from error: any Error) -> PairingError {
        if let e = error as? PairingError, case .notSaved = e { return e }
        let why = (error as NSError).userInfo[NSLocalizedDescriptionKey] as? String
        return .notSaved(why.flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// Pairing with an invite (paste for now, QR later): the text is checked,
/// merged with the invites already paired (one per hub and device; a new
/// invite for the same device replaces the old one) and kept in the vault.
public enum Pairing {
    static let required = ["gateway_id", "addresses", "cert_sha256", "device_id", "device_key"]

    /// The invite objects of a text: a JSON array, one object, or one object per line.
    static func objects(_ text: String) throws(PairingError) -> [[String: Any]] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw .empty }
        let any: [Any]
        if let a = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [Any] {
            any = a
        } else if let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] {
            any = [o]
        } else {
            var lines: [Any] = []
            for l in t.split(whereSeparator: \.isNewline) where !l.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let o = try? JSONSerialization.jsonObject(with: Data(l.utf8)) else { throw .notJSON }
                lines.append(o)
            }
            any = lines
        }
        let objects = any.compactMap { $0 as? [String: Any] }
        guard !objects.isEmpty, objects.count == any.count else { throw .notJSON }
        for o in objects {
            for f in required where o[f] == nil { throw .missing(f.replacingOccurrences(of: "_", with: " ")) }
            // A machine hub reached only through the relay has no direct address.
            guard let a = o["addresses"] as? [String], !a.isEmpty || hasRelay(o) else { throw .missing("address") }
        }
        return objects
    }

    /// The record names a relay (`relay {u, t, i}`, the library's shape).
    static func hasRelay(_ o: [String: Any]) -> Bool {
        guard let r = o["relay"] as? [String: Any], let u = r["u"] as? String, let i = r["i"] as? String else { return false }
        return !u.isEmpty && !i.isEmpty
    }

    /// The relay of a kept record (for tests and Settings: never the credential itself).
    public static func relayURL(_ text: String, gatewayId: String) -> String? {
        guard let all = try? objects(text), let o = all.first(where: { ($0["gateway_id"] as? String) == gatewayId }),
              let r = o["relay"] as? [String: Any] else { return nil }
        return r["u"] as? String
    }

    /// Checks an invite text and returns what may be shown of it.
    public static func summaries(_ text: String) throws(PairingError) -> [InviteSummary] {
        try objects(text).map(summary)
    }

    static func summary(_ o: [String: Any]) -> InviteSummary {
        InviteSummary(gatewayId: o["gateway_id"] as? String ?? "", deviceId: o["device_id"] as? String ?? "",
                      addresses: o["addresses"] as? [String] ?? [], readOnly: (o["permission"] as? String) == "read",
                      manager: (o["manager"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The hubs paired on this device (Settings › Machines › Unpair), one per hub, in pairing
    /// order: machine hubs a Mac's directory gave are not listed (they go with that Mac).
    public static func pairedHubs(_ invites: [InviteSummary]) -> [InviteSummary] {
        var seen = Set<String>()
        return invites.filter { $0.manager == nil && seen.insert($0.gatewayId).inserted }
    }

    /// A paired hub's name for its Unpair button: the hub's own name (its Mac's), else, until
    /// the hub has answered, the start of its id.
    public static func hubName(_ gatewayId: String, hubs: [HubInfo]) -> String {
        if let n = hubs.first(where: { $0.gatewayId == gatewayId })?.name, !n.isEmpty { return n }
        return String(gatewayId.prefix(8))
    }

    /// The invites already kept plus the new ones, as the JSON array the
    /// client library reads (sorted keys; the new invite wins for its hub and device).
    public static func merged(existing: String?, adding text: String) throws(PairingError) -> String {
        let new = try objects(text)
        var out: [[String: Any]] = []
        if let existing, let old = try? objects(existing) { out = old }
        for o in new {
            let key = summary(o).id
            out.removeAll { summary($0).id == key }
            out.append(o)
        }
        guard let d = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes]) else { throw .notJSON }
        return String(decoding: d, as: UTF8.self)
    }

    /// Keeps a credential: merged with the ones in `vault` and saved there. A save that fails is
    /// `PairingError.notSaved`, never taken for a bad credential.
    public static func keep(_ text: String, in vault: InviteVault) throws(PairingError) {
        let all = try merged(existing: vault.load(), adding: text)
        do { try vault.save(all) } catch { throw PairingError.notSaved(from: error) }
    }

    /// The kept invites without one hub (Settings › Machines › Forget), and
    /// without the machine hubs whose credential came through that hub's
    /// directory (`manager`): a machine another Mac also manages comes back
    /// with that Mac's credential on its next connection.
    public static func removing(gatewayId: String, from text: String) -> String? {
        guard let all = try? objects(text) else { return nil }
        let kept = all.filter {
            ($0["gateway_id"] as? String) != gatewayId && ($0["manager"] as? String) != gatewayId
        }
        guard !kept.isEmpty, let d = try? JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
}
