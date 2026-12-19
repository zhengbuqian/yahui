import AppState
import SwiftUI

/// One editable view of the effective Ghostty configuration, including
/// the common controls, theme and Yahui defaults. User edits are saved as
/// overrides of the changed entries, so untouched generated values still follow
/// their source.
public struct GhosttyConfigSection: View {
    let settings: TerminalSettings
    let configText: (TerminalPreferences) -> String
    let changes: (String) -> String?
    let check: (String) -> [Int: String]
    @State private var applied = ""
    @State private var draft: String?
    @State private var notApplied: [GhosttyUserConfig.NotApplied] = []
    @State private var unavailable = false

    public init(settings: TerminalSettings, configText: @escaping (TerminalPreferences) -> String,
                changes: @escaping (String) -> String?, check: @escaping (String) -> [Int: String]) {
        self.settings = settings
        self.configText = configText
        self.changes = changes
        self.check = check
    }

    private func refresh() {
        let custom = settings.value.ghosttyConfig
        notApplied = GhosttyUserConfig.notApplied(custom, rejected: check(GhosttyUserConfig.checkedText(custom)))
        guard let effective = changes(configText(settings.value)) else {
            unavailable = true
            return
        }
        unavailable = false
        // Keep rejected user entries editable in the same box so they can
        // be corrected or removed. The footer explains why they did not apply.
        let next = (GhosttyUserConfig.entries(effective).map(\.text) + notApplied.map(\.entry.text)).joined(separator: "\n")
        if let pending = draft {
            let merged = GhosttyUserConfig.updatingDraft(pending, from: applied, to: next)
            draft = merged == next ? nil : merged
        }
        applied = next
    }

    public var body: some View {
        Section {
            TextEditor(text: Binding(get: { draft ?? applied }, set: { draft = $0 == applied ? nil : $0 }))
                .font(.system(.footnote, design: .monospaced))
                .frame(minHeight: 220)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("settings.ghosttyConfig")
                .disabled(unavailable)
            HStack {
                Spacer()
                Button(L10n.t("settings.ghosttyConfigApply")) {
                    guard let d = draft else { return }
                    let next = settings.value.applyingConfigEdit(from: applied, to: GhosttyUserConfig.plainQuotes(d),
                                                                  defaultFontSize: settings.defaultFontSize)
                    draft = nil
                    settings.value = next
                    refresh()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(draft == nil || unavailable)
                .accessibilityIdentifier("settings.ghosttyConfigApply")
            }
        } header: {
            Text(L10n.t("settings.ghosttyConfig"))
        } footer: {
            if unavailable {
                Text(L10n.t("settings.ghosttyConfigUnavailable"))
            }
            if !notApplied.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("settings.ghosttyConfigNotApplied"))
                    ForEach(notApplied) { n in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(n.entry.text).font(.system(.footnote, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Text(Self.words(n.reason)).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("settings.ghosttyConfigNotApplied")
            }
        }
        .onChange(of: configText(settings.value), initial: true) { _, _ in refresh() }
        .onChange(of: settings.value.ghosttyConfig) { _, _ in refresh() }
    }

    static func words(_ r: GhosttyUserConfig.Reason) -> String {
        switch r {
        case .noEffect: L10n.t("settings.ghosttyConfigNoEffect")
        case .setByYahui: L10n.t("settings.ghosttyConfigSetByYahui")
        case .unknown: L10n.t("settings.ghosttyConfigUnknown")
        case .invalid(let message): message
        }
    }
}
