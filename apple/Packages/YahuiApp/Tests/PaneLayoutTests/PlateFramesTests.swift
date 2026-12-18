import Testing
@testable import PaneLayout

/// The frames the app reads itself are recorded in every launch, not only under the control socket
/// (`DebugFrames.recordsAll`): a dragged unplaced terminal finds the plates by them (`UnplacedRowDrag`).
@Suite("Plate frames") @MainActor
struct PlateFramesTests {
    @Test func plateFramesAreRecordedWithoutTheControlSocket() {
        #expect(DebugFrames.records("plate:p1", all: false))
        #expect(DebugFrames.records("tab:t1", all: false) && DebugFrames.records("new-tab", all: false))
        #expect(!DebugFrames.records("row:workspace:w1", all: false), "a frame only the control socket reads")
    }
}
