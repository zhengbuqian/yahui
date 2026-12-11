#if os(iOS)
import SwiftUI

// The tab pager itself (`TabPager`, `PagerSlot`) is SharedUI's.

/// A pager page: its pane (chat page, terminal) once it has loaded
/// (`TabPagerPages`: the pager at rest with the page shown or a direct
/// neighbour), then for as long as the page stays one of the five. A tab that
/// only passes by during quick swipes, or is two away, makes no web view and
/// opens no terminal view; the tab they stop on loads when they stop.
struct PagerPage<Content: View>: View {
    let loaded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            if loaded {
                content()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("pane.pending")
            }
        }
    }
}
#endif
