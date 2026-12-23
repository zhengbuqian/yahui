import Foundation
import Testing
@testable import ChatHost

/// A streaming message grows by one update after another. Each update changes only what the message says, so the rows
/// built from the items stay as they are with that message's row taking the update; the rows are built again only when
/// an update changes how they are grouped or placed.
@Suite("ZeroKit streaming rows")
struct ZeroKitStreamingRowsTests {
    static let items = [
        #"{"id":"u1","position":"100","revision":"1","turn_id":"t1","kind":"user_message","blocks":[{"type":"text","body":{"text":"Check the loader."}}]}"#,
        #"{"id":"w:1","position":"200","revision":"1","turn_id":"t1","kind":"work","last_position":"220","tool_calls":1,"reasoning":1,"files_changed":0,"added_lines":0,"removed_lines":0}"#,
        #"{"id":"c1","position":"210","revision":"1","turn_id":"t1","kind":"tool_call","call_id":"call-1","name":"Read","tool_kind":"read","state":"succeeded","summary":"src/loader.swift"}"#,
        #"{"id":"r1","position":"220","revision":"1","turn_id":"t1","kind":"reasoning","body":{"text":"Reading the order of calls."}}"#,
        #"{"id":"a1","position":"300","revision":"1","turn_id":"t1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"The cache opens twice."}}]}"#
    ]

    static func tail(_ revision: Int, _ text: String, streaming: Bool = true) -> String {
        #"{"id":"a2","position":"400","revision":"\#(revision)","turn_id":"t1","kind":"assistant_message","streaming":\#(streaming),"blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#
    }

    /// The rows a timeline fed `upserts` from nothing builds.
    static func freshRows(_ upserts: [String]) -> [ZeroKitChatTimeline.DisplayRow] {
        let tl = ZeroKitChatTimeline()
        tl.apply(.apply(headerJSON: #"{"info":{"title":"Stream"}}"#, upserts: upserts, removed: []))
        return tl.visibleRows()
    }

    @Test func streamingStepsKeepTheRowsAndPutEachUpdateIntoTheMessageRow() {
        let tl = ZeroKitChatTimeline()
        tl.apply(.apply(headerJSON: #"{"info":{"title":"Stream"}}"#, upserts: Self.items + [Self.tail(1, "First")], removed: []))
        _ = tl.visibleRows()
        #expect(tl.rowBuilds == 1)

        var text = "First"
        for s in 2...6 {
            text += " part \(s)"
            tl.apply(.apply(headerJSON: "{}", upserts: [Self.tail(s, text)], removed: []))
            let rows = tl.visibleRows()
            #expect(rows == Self.freshRows(Self.items + [Self.tail(s, text)]), "step \(s)")
        }
        #expect(tl.rowBuilds == 1)

        // The message is complete: no longer streaming, the rows are built again.
        tl.apply(.apply(headerJSON: "{}", upserts: [Self.tail(7, text, streaming: false)], removed: []))
        #expect(tl.visibleRows() == Self.freshRows(Self.items + [Self.tail(7, text, streaming: false)]))
        #expect(tl.rowBuilds == 2)

        // An update of a call in a fold, a new item, and a header that changes build the rows again.
        tl.apply(.apply(headerJSON: "{}", upserts: [Self.items[2].replacingOccurrences(of: #""revision":"1""#, with: #""revision":"2""#)], removed: []))
        _ = tl.visibleRows()
        #expect(tl.rowBuilds == 3)
        tl.apply(.apply(headerJSON: "{}", upserts: [#"{"id":"u2","position":"500","revision":"1","turn_id":"t2","kind":"user_message","blocks":[{"type":"text","body":{"text":"Next."}}]}"#], removed: []))
        _ = tl.visibleRows()
        #expect(tl.rowBuilds == 4)
        tl.apply(.apply(headerJSON: #"{"info":{"title":"Renamed"}}"#, upserts: [Self.tail(8, text + " more", streaming: false)], removed: []))
        _ = tl.visibleRows()
        #expect(tl.rowBuilds == 5)
    }
}
