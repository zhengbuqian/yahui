import Foundation
import Testing
@testable import AppState

/// Touch: the sidebar beside the plates (it takes its room) or over them (it takes none); the room
/// is the inspector rule's input.
@Suite("Sidebar overlay")
struct SidebarOverlayTests {
    /// Over the plates the sidebar takes no room.
    @Test func anOverlayTakesNoRoom() {
        var c = SidebarColumnWidth(sidebarVisible: true, width: 320)
        c.takes(0)
        #expect(c.width == 0)
    }

    /// The room follows the placement while the sidebar is hidden or moving too (a rotation while it is
    /// put away), so the inspector's rule has it.
    @Test func theRoomFollowsThePlacementWhileHidden() {
        var c = SidebarColumnWidth(sidebarVisible: false, width: 0)
        c.takes(320)
        #expect(c.width == 320, "hidden: the room it will take")
        c.takes(0)
        #expect(c.width == 0, "moving: at once")
        c.takes(-1)
        #expect(c.width == 0, "no negative room")
    }
}
