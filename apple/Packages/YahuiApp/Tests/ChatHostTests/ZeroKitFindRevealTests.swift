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
