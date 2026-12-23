#if os(macOS)
import AppKit
import AppState
import DesignSystem
import Observation
import PaneLayout
import SwiftUI
import Testing
@testable import ShellUI

extension ShellWindowSuites {
/// The footer's usage meters at any width: a number never wraps; every meter shows its number or none does; the
/// meters keep inside the slot and apart. Swept a point at a time across the width where the numbers go and back:
/// they hide below it and come back only a margin above it.
@Suite("Usage slot layout", .serialized) @MainActor
struct UsageSlotLayoutTests {
    @MainActor @Observable final class Stage {
        var width: CGFloat
        init(width: CGFloat) { self.width = width }
    }

    struct Slot: View {
        let stage: Stage
        let shown: [ProviderUsageInfo]
        let theme: Theme
        var body: some View {
            UsageSlotView(shown: shown, slot: .meters, machineName: { $0 }) { EmptyView() }
                .frame(width: stage.width, height: 30, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.theme, theme)
                .environment(\.colorScheme, theme.appearance.colorScheme)
        }
    }

    /// Three accounts: windows at the given percents (a meter shows a number from 80 %).
    static func providers(_ percents: [[Double]]) -> [ProviderUsageInfo] {
        percents.enumerated().map { i, ps in
            ProviderUsageInfo(machineId: "machine-a", agentKind: i == 1 ? "claude" : "codex", account: "account\(i)@example.com",
                              windows: ps.enumerated().map { j, p in
                                  RateLimitWindowInfo(window: j == 0 ? "five_hour" : "seven_day", usedPercent: p)
                              })
        }
    }

    private func pump(_ seconds: Double = 0.03) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func host(_ shown: [ProviderUsageInfo], width: CGFloat, dark: Bool = false) -> (NSWindow, NSHostingView<Slot>, Stage) {
        DebugFrames.recordsAll = true
        let stage = Stage(width: width)
        let theme = Theme.system(for: dark ? .dark : .light)
        let view = NSHostingView(rootView: Slot(stage: stage, shown: shown, theme: theme))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderFront(nil)
        return (window, view, stage)
    }

    /// The meters' and the numbers' frames now, by provider.
    private func frames(_ shown: [ProviderUsageInfo]) -> (meters: [CGRect], numbers: [CGRect?]) {
        let f = DebugFrames.shared.frames
        return (shown.compactMap { f["usage-meter:\($0.id)"] }, shown.map { f["usage-number:\($0.id)"] })
    }

    /// One line of the meter's number, and a meter's height with its bars.
    private static let lineHeight: CGFloat = 22

    /// Checks the drawn state at `width`; returns whether the numbers show.
    /// The slot spans the window from its left edge to `width`.
    private func check(_ shown: [ProviderUsageInfo], labelled: [Bool], width: CGFloat) -> Bool {
        let (meters, numbers) = frames(shown)
        #expect(meters.count == shown.count, "every meter drawn at \(width)")
        for m in meters { #expect(m.height <= Self.lineHeight, "a meter on one line at \(width): \(m)") }
        for case let n? in numbers { #expect(n.height <= Self.lineHeight, "a number on one line at \(width): \(n)") }
        let present = zip(numbers, labelled).filter { $0.1 }.map { $0.0 != nil }
        #expect(Set(present).count <= 1, "every number or none at \(width): \(present)")
        let sorted = meters.sorted { $0.minX < $1.minX }
        for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(a.maxX <= b.minX + 0.5, "meters apart at \(width): \(a) \(b)") }
        if let first = sorted.first, let last = sorted.last {
            #expect(first.minX >= -0.5, "inside the slot at \(width): \(first)")
            #expect(last.maxX <= width + 0.5, "inside the slot at \(width): \(last)")
        }
        return present.first ?? false
    }

    @Test(arguments: [[[86.0, 40], [92, 10], [100, 100]], [[86.0, 40], [9, 3], [100, 81]]])
    func noNumberWrapsAndTheyGoAndComeBackWithAMargin(percents: [[Double]]) async {
        let shown = Self.providers(percents)
        let labelled = percents.map { $0.contains { $0 >= 80 } }
        let (window, _, stage) = host(shown, width: 330)
        defer { window.close() }
        await pump(0.3)
        #expect(check(shown, labelled: labelled, width: 330), "numbers at 330")

        var hidAt: CGFloat?, backAt: CGFloat?
        var shownNow = true
        for w in stride(from: CGFloat(329), through: 150, by: -1) {
            stage.width = w
            await pump()
            let s = check(shown, labelled: labelled, width: w)
            if shownNow, !s { hidAt = hidAt ?? w }
            if !shownNow, s { Issue.record("the numbers came back while narrowing, at \(w)") }
            shownNow = s
        }
        #expect(!shownNow, "no numbers at 150")
        for w in stride(from: CGFloat(151), through: 330, by: 1) {
            stage.width = w
            await pump()
            let s = check(shown, labelled: labelled, width: w)
            if !shownNow, s { backAt = backAt ?? w }
            if shownNow, !s { Issue.record("the numbers went while widening, at \(w)") }
            shownNow = s
        }
        let hid = try? #require(hidAt), back = try? #require(backAt)
        if let hid, let back { #expect(back - hid >= UsageNumbers.margin - 1, "back at \(back), gone at \(hid)") }
    }

    /// The meters at three widths and the one hover card, light and dark, when `YAHUI_USAGE_SHOTS_DIR` is set.
    @Test func shots() async throws {
        guard let dir = ProcessInfo.processInfo.environment["YAHUI_USAGE_SHOTS_DIR"], !dir.isEmpty else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let shown = Self.providers([[86, 40], [92, 10], [100, 100]])
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            for (name, w) in [("wide", CGFloat(330)), ("narrow", 230), ("very-narrow", 150)] {
                let (window, view, _) = host(shown, width: w, dark: dark)
                await pump(0.4)
                try save(view, to: "\(dir)/row-\(name)-\(mode).png")
                window.close()
            }
            let theme = Theme.system(for: dark ? .dark : .light)
            let card = UsageCard(providers: shown, now: Date(), title: { UsageMeters.title($0, among: shown, machineName: { $0 }) },
                                 machineName: { $0 }, maxHeight: 600)
                .padding(16)
                .environment(\.theme, theme)
                .environment(\.colorScheme, theme.appearance.colorScheme)
            let hosting = NSHostingView(rootView: card)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.orderFront(nil)
            await pump(0.4)
            try save(hosting, to: "\(dir)/card-\(mode).png")
            window.close()
        }
    }

    private func save(_ view: NSView, to path: String) throws {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
    }
}
}
#endif
