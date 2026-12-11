import AppState
import ChatHost
import Testing

/// The native message box in a wide chat plate: the page's text column, not the plate's width.
@Suite("Chat column")
struct ChatColumnTests {
    /// The page's measures (chat.css reads the same tokens), gutters included.
    @Test func theColumnFollowsTheMessageWidth() {
        #expect(ChatColumn.maxWidth(.narrow) == 760)
        #expect(ChatColumn.maxWidth(.standard) == 948)
        #expect(ChatColumn.maxWidth(.wide) == 1240)
        #expect(ChatColumn.maxWidth(.full) == nil)
    }

    /// The box is the column less its two 24 pt gutters (the tray's width), scaled with the page's
    /// zoom; Full leaves it the plate's width.
    @Test func theBoxTakesTheColumnsTextWidth() {
        #expect(ChatColumn.boxMaxWidth(.standard, zoom: 1) == 900)
        #expect(ChatColumn.boxMaxWidth(.narrow, zoom: 1) == 712)
        #expect(ChatColumn.boxMaxWidth(.wide, zoom: 1) == 1192)
        #expect(ChatColumn.boxMaxWidth(.full, zoom: 1) == nil)
        #expect(ChatColumn.boxMaxWidth(.standard, zoom: 1.5) == 1350)
    }
}
