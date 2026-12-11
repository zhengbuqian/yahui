#if os(macOS)
import AppKit
import AppState
import CoreGraphics
import Testing
@testable import PaneLayout

/// The Mac's header drag once the window tracks it (`PointerTracking`): Esc, the release and the
/// focus lost end it from the application's events, also after its header left the window; the
/// header's own gesture then begins or ends nothing.
@Suite("Pane drag handler") @MainActor
struct PaneDragHandlerTests {
    static let start = CGPoint(x: 40, y: 60)

    /// A model showing tab t1 of w1 on m1 (no catalog: nothing is a target), and a handler whose drags
    /// `window` tracks (nil: none does).
    func handler(window: NSWindow?) -> (AppModel, PaneDragHandler) {
        let m = AppModel(storage: MemoryStorage())
        m.window.select(row: nil, workspace: WorkspaceRef(machineId: "m1", workspaceId: "w1"))
        m.window.selectTab("t1", in: "w1")
        let d = PaneDragHandler()
        d.window = { window }
        d.show(TabInfo(id: "t1", workspaceId: "w1", runtimeId: "r1", label: "one", paneIds: ["p1"], layout: .pane("p1")),
               plates: ["p1": CGRect(x: 0, y: 0, width: 400, height: 300)], model: m)
        return (m, d)
    }

    @Test func escEndsTheDragAndTheRestOfItsGestureBeginsNothing() {
        let (m, d) = handler(window: nil)
        d.changed("p1", CGPoint(x: 60, y: 60), from: Self.start)
        #expect(d.dragging == "p1")
        m.window.springOpen("t2", in: "w1")
        #expect(d.handle(.escape), "Esc is taken from the views")
        #expect(d.dragging == nil && m.window.selectedTabs["w1"] == "t1", "back to the tab the drag began in")
        d.changed("p1", CGPoint(x: 90, y: 60), from: Self.start)
        #expect(d.dragging == nil, "the same gesture goes on: no new drag")
        #expect(!d.handle(.escape), "nothing under way: Esc goes to the views")
        d.ended("p1", CGPoint(x: 90, y: 60), from: Self.start)
        d.changed("p1", CGPoint(x: 70, y: 80), from: CGPoint(x: 50, y: 80))
        #expect(d.dragging == "p1", "the next gesture begins one")
        d.cancel()
        #expect(d.dragging == nil)
    }

    @Test func theFocusLostEndsTheDragAndTheWindowGoesBack() {
        let (m, d) = handler(window: nil)
        d.changed("p1", CGPoint(x: 60, y: 60), from: Self.start)
        m.window.springOpen("t2", in: "w1")
        #expect(!d.handle(.lost))
        #expect(d.dragging == nil && m.window.selectedTabs["w1"] == "t1" && !m.window.sprangOpen)
    }

    @Test func whileTheWindowTracksTheDragTheHeadersGestureEndsNothing() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        let (m, d) = handler(window: w)
        d.changed("p1", CGPoint(x: 60, y: 60), from: Self.start)
        m.window.springOpen("t2", in: "w1")
        // A tab opened: the header left the window and its gesture ended with it.
        d.ended("p1", CGPoint(x: 250, y: 25), from: Self.start)
        #expect(d.dragging == "p1" && m.window.selectedTabs["w1"] == "t2", "the drag goes on")
        d.changed("p1", CGPoint(x: 300, y: 300), from: Self.start)
        #expect(!d.handle(.moved(CGPoint(x: 900, y: 700))))
        #expect(!d.handle(.released(CGPoint(x: 900, y: 700))), "the release reaches the views too")
        #expect(d.dragging == nil && m.window.selectedTabs["w1"] == "t1", "let go over nothing: back")
    }

    @Test func theWindowSpaceIsTopLeftInTheContentView() {
        #expect(PointerTracking.windowSpace(CGPoint(x: 10, y: 20), height: 600, flipped: true) == CGPoint(x: 10, y: 20))
        #expect(PointerTracking.windowSpace(CGPoint(x: 10, y: 20), height: 600, flipped: false) == CGPoint(x: 10, y: 580))
    }
}
#endif
