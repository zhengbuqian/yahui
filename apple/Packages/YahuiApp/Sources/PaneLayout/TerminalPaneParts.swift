#if os(iOS)
import AppState
import DesignSystem
import SwiftUI

// What a terminal pane shows around its surface on a touch screen, the
// iPhone's pane screen and an iPad plate alike: the key bar's pending
// modifiers in a glass capsule, and the placeholders while the view opens,
// after it ended (Try Again), and when there is no terminal to show.

/// The key bar's pending modifier combination (design: Terminal keys), at
/// the bottom of the terminal; nothing while no modifier waits.
public struct TerminalCaption: View {
    let text: String?

    public init(_ text: String?) { self.text = text }

    public var body: some View {
        if let text {
            Text(text).font(.footnote.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 6)
                .glassEffect(.regular, in: Capsule())
                .padding(.bottom, 8)
                .accessibilityIdentifier("terminal.combo")
        }
    }
}

/// A terminal that cannot be shown, or not yet: a symbol (a spinner while it opens), a title, why, and
/// what to do about it, as one group centred in the pane. Every placeholder of a terminal pane is this
/// layout. A pane too short for all of it drops the symbol first, then the message: the title and the
/// action stay together, down to a plate at the fold threshold.
public struct TerminalPlaceholder: View {
    /// The button under the text (Try Again).
    public struct Action {
        let title: String
        let id: String
        let run: () -> Void

        public init(_ title: String, id: String, run: @escaping () -> Void) { self.title = title; self.id = id; self.run = run }
    }

    let symbol: String?
    let progress: Bool
    let title: String
    let message: String?
    let action: Action?
    @Environment(\.theme) private var theme

    public init(symbol: String?, progress: Bool = false, title: String, message: String?, action: Action? = nil) {
        self.symbol = symbol; self.progress = progress; self.title = title; self.message = message; self.action = action
    }

    public var body: some View {
        ViewThatFits(in: .vertical) {
            group(symbol: true, message: true)
            group(symbol: false, message: true)
            group(symbol: false, message: false)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func group(symbol showsSymbol: Bool, message showsMessage: Bool) -> some View {
        VStack(spacing: 10) {
            if showsSymbol {
                if progress {
                    ProgressView()
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(theme.color(.secondary))
                }
            }
            Text(title)
                .font(progress ? .subheadline : .headline)
                .foregroundStyle(progress ? .secondary : .primary)
                .multilineTextAlignment(.center)
            if showsMessage, let message {
                Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let action {
                Button(action.title, action: action.run)
                    .buttonStyle(.glass)
                    .padding(.top, 4)
                    .accessibilityIdentifier(action.id)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(progress ? "terminal.connecting" : "terminal.placeholder")
    }
}

/// The terminal's view is opening.
public struct TerminalProgress: View {
    let title: String

    public init(_ title: String) { self.title = title }

    public var body: some View { TerminalPlaceholder(symbol: nil, progress: true, title: title, message: nil) }
}

/// The terminal's view ended: the reason, and Try Again under it.
public struct TerminalEnded: View {
    let message: String?
    let retry: () -> Void

    public init(message: String?, retry: @escaping () -> Void) { self.message = message; self.retry = retry }

    public var body: some View {
        TerminalPlaceholder(symbol: "exclamationmark.triangle", title: L10n.t("plate.ended"), message: message,
                            action: .init(L10n.t("plate.retry"), id: "terminal.retry", run: retry))
    }
}
#endif
