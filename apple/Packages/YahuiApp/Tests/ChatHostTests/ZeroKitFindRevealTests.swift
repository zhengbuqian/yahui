import AppKit
import Foundation
import Testing
@testable import ChatHost
import ZeroKitMac

/// Find's current match brought on screen: into the band between what lies over the top and over the bottom of
/// the view (the bars, the find bar, the keyboard), and by its line, not its row, in a long message.
@MainActor
struct ZeroKitFindRevealTests {
    private static func message(_ id: String, _ pos: Int, _ text: String) -> String {
        let body = String(decoding: try! JSONSerialization.data(withJSONObject: [text], options: []), as: UTF8.self).dropFirst().dropLast()
        return #"{"id":"\#(id)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":\#(body)}}]}"#
    }

    private static func chat(_ upserts: [String], height: CGFloat) throws -> (ZeroKitChatController, ZeroKitCanvasView) {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"Find"}}"#, upserts: upserts, removed: []))
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 720, height: height)))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        return (controller, canvas)
    }

    private static let filler = "Filler message with a few words to give the transcript some height.\nA second line for spacing."

    /// A match on screen but under what lies over the bottom (the find bar and the keyboard) is brought up into
    /// the band above it, and stays below what lies over the top.
    @Test func aMatchUnderTheBottomInsetComesIntoTheBand() throws {
        var upserts: [String] = []
        for i in 0..<24 {
            upserts.append(Self.message("a\(i)", (i + 1) * 100, i == 14 ? "The row with needleLow in its line." : "\(Self.filler) \(i)"))
        }
        let (controller, canvas) = try Self.chat(upserts, height: 600)
        controller.contentInsetTop = 100
        controller.contentInsetBottom = 300
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        // The match's row on screen at 450, under the bottom inset (300 from the bottom of 600).
        let top = try #require(controller.screenTop(ofRow: "a14"))
        controller.isAutoFollow = false
        controller.scroll.snapTo(controller.scroll.offset + top - 450)
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        let shown = try #require(controller.screenTop(ofRow: "a14"))
        #expect(shown > 310 && shown < 560, "on screen, under the bottom inset: \(shown)")

        controller.updateSearchQuery("needleLow", jumpToFirst: true)
        controller.stepSearchMatch(delta: 1)
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        let rect = try #require(controller.drawnSearchMatchRect, "the current match drawn")
        #expect(rect.minY >= 100, "below the top inset: \(rect)")
        #expect(rect.maxY <= 300, "above the bottom inset: \(rect)")
    }

    /// The current match between the bars, then the keyboard coming over it: once the band has settled the match is
    /// brought back between the bars, as it was there before. A reader who had scrolled away from it: the keyboard
    /// coming leaves the chat where it is. Before: the match was brought back whenever the keyboard came, also for a
    /// reader who had scrolled away from it.
    @Test func aBandChangeBringsTheMatchBackOnlyIfItWasShown() throws {
        var upserts: [String] = []
        // The match far enough down that the reader scrolling to the conversation's start takes it out of the view.
        for i in 0..<36 {
            upserts.append(Self.message("b\(i)", (i + 1) * 100, i == 24 ? "The row with needleKeep in its line." : "\(Self.filler) \(i)"))
        }
        let (controller, canvas) = try Self.chat(upserts, height: 600)
        func frame() throws { _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0) }
        controller.contentInsetTop = 100
        controller.contentInsetBottom = 60
        try frame()
        controller.updateSearchQuery("needleKeep", jumpToFirst: true)
        controller.stepSearchMatch(delta: 1)
        try frame(); try frame()
        let shown = try #require(controller.drawnSearchMatchRect, "the current match drawn")
        #expect(shown.minY >= 100 && shown.maxY <= 540, "between the bars: \(shown)")

        // The keyboard comes over the lower part, where the match is.
        controller.isAutoFollow = false
        controller.scroll.snapTo(controller.scroll.offset + Float(shown.minY) - 420)
        try frame()
        let low = try #require(controller.drawnSearchMatchRect, "the current match drawn")
        #expect(low.minY > 300 && low.maxY <= 540, "low between the bars, where the keyboard will come: \(low)")
        controller.contentInsetBottom = 300
        try frame(); try frame()
        controller.searchBandSettled(animated: false)
        try frame(); try frame()
        let back = try #require(controller.drawnSearchMatchRect, "the current match drawn")
        #expect(back.minY >= 100 && back.maxY <= 300, "back between the bars: \(back)")

        // The keyboard goes and its end is not told; the reader scrolls the match away; the keyboard comes again: the
        // chat stays.
        controller.contentInsetBottom = 60
        try frame()
        controller.scroll.snapTo(max(0, controller.scroll.offset - 900))
        controller.searchReaderScrolled()
        try frame()
        let away = controller.scroll.offset
        #expect(controller.drawnSearchMatchRect.map { $0.maxY < 100 || $0.minY > 540 } ?? true,
                "scrolled away: the match is not between the bars: \(String(describing: controller.drawnSearchMatchRect))")
        controller.contentInsetBottom = 300
        try frame(); try frame()
        controller.searchBandSettled(animated: false)
        try frame()
        #expect(controller.scroll.offset == away, "where the reader left it: \(controller.scroll.offset) vs \(away)")
    }

    /// In a message taller than the view, the current match is brought on screen by its line: its row's top first
    /// (the row is not drawn yet), then its line once the row is drawn.
    @Test func aMatchDeepInALongMessageComesOnScreenByItsLine() throws {
        let long = (1...60).map { $0 == 50 ? "Paragraph \($0) holds needleDeep here." : "Paragraph \($0) of the long answer." }
            .joined(separator: "\n\n")
        var upserts = [Self.message("long", 100, long)]
        for i in 1...20 { upserts.append(Self.message("f\(i)", (i + 1) * 100, "\(Self.filler) \(i)")) }
        let (controller, canvas) = try Self.chat(upserts, height: 360)
        controller.snapToLatest()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(controller.screenTop(ofRow: "long").map { $0 < -1000 } ?? true, "the long message far above the view")

        controller.updateSearchQuery("needleDeep", jumpToFirst: true)
        controller.stepSearchMatch(delta: 1)
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        let rect = try #require(controller.drawnSearchMatchRect, "the current match drawn")
        #expect(rect.minY >= 12 && rect.maxY <= 348, "in the view: \(rect)")
        #expect((controller.screenTop(ofRow: "long") ?? 0) < -200, "by its line, not its row's top")
    }
}
