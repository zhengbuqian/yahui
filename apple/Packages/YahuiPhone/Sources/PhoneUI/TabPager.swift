#if os(iOS)
import SwiftUI

// The tab pager itself (`TabPager`, `PagerSlot`) is SharedUI's.

/// A pager page: its pane (chat page, terminal) once the pager has been at
/// rest with the page in it, then for as long as the page stays one of the
/// three. A tab that only passes by during quick swipes makes no web view
/// and opens no terminal view; the tab they stop on loads when they stop.
struct PagerPage<Content: View>: View {
    /// The pager is at rest (no finger on the capsule, no spring).
    let atRest: Bool
    @ViewBuilder let content: () -> Content
    @State private var loaded = false

    var body: some View {
        ZStack {
            if loaded || atRest {
                content()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("pane.pending")
            }
        }
        .onAppear { if atRest { loaded = true } }
        .onChange(of: atRest) { _, rest in if rest { loaded = true } }
    }
}
#endif
