#if os(macOS)
import AppKit
import DesignSystem
import Foundation
import Observation
import SwiftUI
import Testing
@testable import ChatHost

/// The row under the Mac message box laid out in panes of several widths, with the chips' real looks: each chip is
/// whole or gone, the model keeps eight characters, the effort and the context reading are whole, the row keeps its
/// height, and a pane dragged narrower and wider passes through the same states. `YAHUI_CHIP_SHOTS_DIR` set: pictures.
@Suite("ZeroKit Mac chip strip", .serialized)
@MainActor
struct ZeroKitChipStripTests {
    @MainActor @Observable final class Stage {
        var pane: CGFloat
        var fit: ZeroKitChipFit.Fit?
        var rowHeight: CGFloat = 0
        var fullModel: CGFloat?
        /// Frames in the box, by item ("attach", "send", "strip", "reading", or a chip's id).
        var frames: [String: CGRect] = [:]
        init(pane: CGFloat) { self.pane = pane }
    }

    static let entries: [ZeroKitChipEntry] = [
        .init(id: "model", text: "GPT-6-Luna", kind: .shortens),
        .init(id: "effort", text: "low", kind: .fixed),
        .init(id: "approval", text: "on-request", kind: .label),
        .init(id: "sandbox", text: "workspace-write", kind: .label),
        .init(id: "profile", text: "default", kind: .label),
    ]

    /// The message box as the pane draws it: the field, then attach, the chips and the reading, send.
    struct Box: View {
        @Bindable var stage: Stage
        @Environment(\.theme) private var theme
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("Message…")
                    .foregroundStyle(theme.color(.secondary))
                    .frame(height: 22)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 16))
                        .foregroundStyle(theme.color(.secondary))
                        .modifier(Track(stage: stage, id: "attach"))
                    ZeroKitChipStrip(
                        entries: ZeroKitChipStripTests.entries,
                        chip: { e in
                            ZeroKitSettingChipLabel(text: e.text, interactive: e.kind != .label, busy: false)
                                .modifier(Track(stage: stage, id: e.id))
                        },
                        look: { e, text in ZeroKitSettingChipLabel(text: text, interactive: e.kind != .label, busy: false) },
                        hasTrailing: true,
                        trailing: { withText in
                            ZeroKitContextRingLabel(used: 4, window: 100, estimated: false, showsText: withText)
                                .modifier(Track(stage: stage, id: "reading"))
                        },
                        trailingLook: { withText in ZeroKitContextRingLabel(used: 4, window: 100, estimated: false, showsText: withText) },
                        onFit: { stage.fit = $0 }
                    )
                    .modifier(Track(stage: stage, id: "strip"))
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(theme.color(.nativeTertiary))
                        .frame(width: 24, height: 24)
                        .modifier(Track(stage: stage, id: "send"))
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stage.rowHeight = $0 }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A plain fill in place of the glass, which a cached picture does not draw.
            .background(Color(white: scheme == .dark ? 0.2 : 0.99),
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.bubble, style: .continuous))
            .padding(.horizontal, DesignTokens.Spacing.chatContentGutter)
            .padding(.vertical, 10)
            .frame(width: stage.pane)
            .background(Color(white: scheme == .dark ? 0.12 : 0.9))
            .coordinateSpace(.named("box"))
        }
    }

    /// Records the view's frame in the box.
    struct Track: ViewModifier {
        let stage: Stage
        let id: String
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("box")) } action: { stage.frames[id] = $0 }
        }
    }

    @MainActor final class Host {
        let stage: Stage
        let view: NSHostingView<AnyView>
        let window: NSWindow

        init(pane: CGFloat, dark: Bool = false) {
            stage = Stage(pane: pane)
            let theme = Theme.system(for: dark ? .dark : .light)
            view = NSHostingView(rootView: AnyView(Box(stage: stage).environment(\.theme, theme)
                .environment(\.colorScheme, theme.appearance.colorScheme)))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: pane, height: 80), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.backgroundColor = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)
            window.contentView = view
            window.orderFront(nil)
            resize(pane)
        }

        func resize(_ pane: CGFloat) {
            stage.pane = pane
            window.setContentSize(NSSize(width: pane, height: 80))
            view.frame = NSRect(x: 0, y: 0, width: pane, height: 80)
        }

        /// Lets the measuring and the fit settle (no change for a few turns).
        func settle() async {
            var last = stage.fit, same = 0
            for _ in 0..<60 where same < 3 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                try? await Task.sleep(for: .milliseconds(5))
                if stage.fit == last { same += 1 } else { same = 0; last = stage.fit }
            }
        }
    }

    /// At the narrow pane of the report (366 pt): the model reads eight characters or more, the effort "low" whole,
    /// the labels are whole or listed by the "…" item; the row is as tall as at 720 pt.
    @Test func narrowPaneShowsWholeItems() async throws {
        let h = Host(pane: 720)
        await h.settle()
        let wide = try #require(h.stage.fit)
        let wideHeight = h.stage.rowHeight
        #expect(wide.left.isEmpty, "720 pt shows every chip: \(wide.shown.map(\.id))")
        let full = Dictionary(uniqueKeysWithValues: wide.shown.map { ($0.id, $0.width) })

        h.resize(366)
        await h.settle()
        let f = try #require(h.stage.fit)
        let minimum = ZeroKitSettingChipMeasure.width(text: "GPT-6-Lu…", interactive: true)
        #expect((f.width(of: "model") ?? 0) >= minimum - 0.5, "model \(f.width(of: "model") ?? 0), minimum \(minimum)")
        #expect(f.width(of: "effort") == full["effort"])
        for id in ["approval", "sandbox", "profile"] {
            #expect(f.left.contains(id) || f.width(of: id) == full[id], "\(id) whole or gone")
        }
        #expect(f.left.isEmpty || f.more, "labels that left are listed")
        #expect(h.stage.rowHeight == wideHeight, "row height \(h.stage.rowHeight) against \(wideHeight)")

        // 320 pt: the "…" item leaves before the model gives up a character.
        h.resize(320)
        await h.settle()
        let narrow = try #require(h.stage.fit)
        #expect(!narrow.more && narrow.left.count == 3, "labels and the \"…\" item gone: \(narrow.shown.map(\.id))")
        #expect(narrow.width(of: "model") == full["model"], "the model whole: \(narrow.width(of: "model") ?? 0)")
        h.window.close()
    }

    /// Below 320 pt (280, 240, 200): no shown item reaches attach or send (the strip ends a gap before send), every
    /// chip is whole or the model at its minimum, the row keeps its height.
    @Test func veryNarrowPanesNeverOverlapOrCut() async throws {
        let h = Host(pane: 720)
        await h.settle()
        let height = h.stage.rowHeight
        let full = Dictionary(uniqueKeysWithValues: ZeroKitChipStripTests.entries.map {
            ($0.id, ZeroKitSettingChipMeasure.width(text: $0.text, interactive: $0.kind != .label))
        })
        let minimum = ZeroKitSettingChipMeasure.width(text: "GPT-6-Lu…", interactive: true)
        var readings: [ZeroKitChipFit.ReadingShown] = []
        for pane in [CGFloat(280), 240, 200] {
            h.resize(pane)
            await h.settle()
            let f = try #require(h.stage.fit)
            readings.append(f.reading)
            let attach = try #require(h.stage.frames["attach"]), send = try #require(h.stage.frames["send"])
            let strip = try #require(h.stage.frames["strip"])
            #expect(strip.maxX <= send.minX - 8 + 0.5, "\(pane): the strip ends \(strip.maxX), send starts \(send.minX)")
            var drawn = f.shown.map(\.id)
            if f.reading != .none { drawn.append("reading") }
            for id in drawn {
                let r = try #require(h.stage.frames[id], "\(pane): \(id) has a frame")
                #expect(!r.intersects(send) && !r.intersects(attach), "\(pane): \(id) \(r) against send \(send), attach \(attach)")
                #expect(r.maxX <= strip.maxX + 0.5, "\(pane): \(id) inside the strip")
                // The measured widths are rounded up to whole points: a whole chip is within a point of them.
                if let w = full[id] {
                    if id == "model" {
                        #expect(r.width > minimum - 1 && r.width <= w, "\(pane): model \(r.width)")
                    } else {
                        #expect(r.width > w - 1 && r.width <= w, "\(pane): \(id) whole, \(r.width) against \(w)")
                    }
                }
            }
            #expect(h.stage.rowHeight == height, "\(pane): height \(h.stage.rowHeight) against \(height)")
        }
        #expect(readings[0] != .full || readings[1] != .full, "the narrow panes reach the reading's steps: \(readings)")
        h.window.close()
    }

    /// Dragged from 720 pt to 200 pt and back: the same fit at the same width both ways; the height never changes.
    @Test func dragNarrowerAndWiderPassesTheSameStates() async throws {
        let h = Host(pane: 720)
        await h.settle()
        let height = h.stage.rowHeight
        h.stage.fullModel = h.stage.fit?.width(of: "model")
        var down: [CGFloat: ZeroKitChipFit.Fit] = [:]
        for w in stride(from: CGFloat(720), through: 200, by: -8) {
            h.resize(w)
            await h.settle()
            down[w] = h.stage.fit
            if let f = h.stage.fit, let m = f.width(of: "model"), m < (h.stage.fullModel ?? m) {
                #expect(!f.more && !f.shown.contains { ["approval", "sandbox", "profile"].contains($0.id) },
                        "\(w): the model shortens only with no label and no \"…\" item shown")
            }
            #expect(h.stage.rowHeight == height, "\(w): height \(h.stage.rowHeight)")
        }
        for w in stride(from: CGFloat(200), through: 720, by: 8) {
            h.resize(w)
            await h.settle()
            #expect(h.stage.fit == down[w], "\(w): \(String(describing: h.stage.fit?.shown.map(\.id))) against \(String(describing: down[w]?.shown.map(\.id)))")
        }
        h.window.close()
    }

    /// A bare row: an optional 16 pt leading item, the strip with the given chips and no reading, a 24 pt trailing
    /// item, at a fixed width.
    struct BareRow: View {
        @Bindable var stage: Stage
        let entries: [ZeroKitChipEntry]
        let leading: Bool

        var body: some View {
            HStack(spacing: 8) {
                if leading {
                    Color.clear.frame(width: 16, height: 16).modifier(Track(stage: stage, id: "attach"))
                }
                ZeroKitChipStrip(
                    entries: entries,
                    chip: { e in ZeroKitSettingChipLabel(text: e.text, interactive: e.kind != .label, busy: false) },
                    look: { e, text in ZeroKitSettingChipLabel(text: text, interactive: e.kind != .label, busy: false) },
                    hasTrailing: false,
                    trailing: { _ in EmptyView() },
                    trailingLook: { _ in EmptyView() },
                    onFit: { stage.fit = $0 }
                )
                .modifier(Track(stage: stage, id: "strip"))
                Color.clear.frame(width: 24, height: 24).modifier(Track(stage: stage, id: "send"))
            }
            .frame(width: stage.pane)
            .modifier(Track(stage: stage, id: "row"))
            .coordinateSpace(.named("box"))
            .environment(\.theme, Theme.system(for: .light))
        }
    }

    /// The trailing item sits at the row's right edge whatever the strip holds: nothing, with or without a leading
    /// item, one short chip, or more chips than fit.
    @Test(arguments: [(false, 0), (true, 0), (false, 1), (true, 5)])
    func trailingItemAtTheRightEdge(leading: Bool, chips: Int) async throws {
        let stage = Stage(pane: 400)
        let entries: [ZeroKitChipEntry] = switch chips {
        case 0: []
        case 1: [.init(id: "effort", text: "low", kind: .fixed)]
        default: ZeroKitChipStripTests.entries + [.init(id: "extra", text: "a-long-extra-label-here", kind: .label)]
        }
        let view = NSHostingView(rootView: BareRow(stage: stage, entries: entries, leading: leading))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 40), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 40)
        for _ in 0..<20 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            try? await Task.sleep(for: .milliseconds(5))
        }
        let row = try #require(stage.frames["row"]), send = try #require(stage.frames["send"])
        let strip = try #require(stage.frames["strip"])
        #expect(abs(send.maxX - row.maxX) < 0.5, "send ends at \(send.maxX), the row at \(row.maxX)")
        #expect(abs(strip.maxX - (send.minX - 8)) < 0.5, "the strip ends \(strip.maxX), send starts \(send.minX)")
        if leading, let attach = stage.frames["attach"] {
            #expect(abs(attach.minX - row.minX) < 0.5, "attach starts at \(attach.minX), the row at \(row.minX)")
        }
        window.close()
    }

    @MainActor @Observable final class AttachStage {
        var attach: ZeroKitBoxChips.Attach
        var entries: [ZeroKitChipEntry]
        var frames: [String: CGRect] = [:]
        init(attach: ZeroKitBoxChips.Attach, entries: [ZeroKitChipEntry]) { self.attach = attach; self.entries = entries }
    }

    /// The row's start as the pane draws it: the attach control in its state, then the chips, then send.
    struct AttachRow: View {
        @Bindable var stage: AttachStage
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            HStack(spacing: 8) {
                ZeroKitAttachControl(state: stage.attach) {}
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("row")) } action: { stage.frames["attach"] = $0 }
                ZeroKitChipStrip(
                    entries: stage.entries,
                    chip: { e in
                        ZeroKitSettingChipLabel(text: e.text, interactive: e.kind != .label, busy: false)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("row")) } action: { stage.frames[e.id] = $0 }
                    },
                    look: { e, text in ZeroKitSettingChipLabel(text: text, interactive: e.kind != .label, busy: false) },
                    hasTrailing: false,
                    trailing: { _ in EmptyView() },
                    trailingLook: { _ in EmptyView() }
                )
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)).frame(width: 24, height: 24)
            }
            .padding(.horizontal, 12)
            .frame(width: 420, height: 40)
            .background(Color(white: scheme == .dark ? 0.2 : 0.99))
            .coordinateSpace(.named("row"))
        }
    }

    /// The model chip's frame with the attach control in each state, and the row's picture.
    func attachRow(_ states: [ZeroKitBoxChips.Attach], entries: [ZeroKitChipEntry], dark: Bool = false,
                   shot: String? = nil) async throws -> [CGRect] {
        let stage = AttachStage(attach: states[0], entries: entries)
        let theme = Theme.system(for: dark ? .dark : .light)
        let view = NSHostingView(rootView: AttachRow(stage: stage).environment(\.theme, theme)
            .environment(\.colorScheme, theme.appearance.colorScheme))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 40), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderFront(nil)
        view.frame = NSRect(x: 0, y: 0, width: 420, height: 40)
        var out: [CGRect] = []
        for (i, state) in states.enumerated() {
            stage.attach = state
            for _ in 0..<20 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                try? await Task.sleep(for: .milliseconds(5))
            }
            out.append(try #require(stage.frames["model"]))
            if let shot, let dir = ProcessInfo.processInfo.environment["YAHUI_CHIP_SHOTS_DIR"], !dir.isEmpty {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "\(dir)/\(shot)-\(i)-\(dark ? "dark" : "light").png"))
            }
        }
        window.close()
        return out
    }

    /// A ready launch's row (the attach control off, the launch's chips) and the row once the conversation binds and
    /// takes attachments (the control live, the conversation's chips with the same ids): the model chip does not
    /// move. Only a conversation that takes none moves it, by the control's width and the gap.
    @Test func bindingWithAttachmentsMovesNothing() async throws {
        let launched: [ZeroKitChipEntry] = [.init(id: "model", text: "provider/example-model", kind: .shortens),
                                            .init(id: "effort", text: "low", kind: .label)]
        let bound: [ZeroKitChipEntry] = [.init(id: "model", text: "provider/example-model", kind: .shortens),
                                         .init(id: "effort", text: "low", kind: .fixed)]
        for dark in [false, true] {
            let before = try await attachRow([.waiting], entries: launched, dark: dark, shot: "attach-launch")
            let after = try await attachRow([.live, .none], entries: bound, dark: dark, shot: "attach-bound")
            #expect(after[0].minX == before[0].minX, "live: \(after[0].minX) against \(before[0].minX)")
            #expect(after[0].midY == before[0].midY)
            #expect(after[1].minX < before[0].minX - 16, "none: \(after[1].minX)")
        }
    }

    @Test func pictures() async throws {
        guard let dir = ProcessInfo.processInfo.environment["YAHUI_CHIP_SHOTS_DIR"], !dir.isEmpty else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let shots: [(CGFloat, Bool)] = [(720, false), (480, false), (420, false), (366, false), (320, false), (280, false), (240, false), (200, false), (366, true)]
        for (pane, dark) in shots {
            let h = Host(pane: pane, dark: dark)
            await h.settle()
            let rep = try #require(h.view.bitmapImageRepForCachingDisplay(in: h.view.bounds))
            h.view.cacheDisplay(in: h.view.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/row-\(Int(pane))-\(dark ? "dark" : "light").png"))
            h.window.close()
        }
    }
}

/// A chip's look measured alone.
@MainActor enum ZeroKitSettingChipMeasure {
    static func width(text: String, interactive: Bool) -> CGFloat {
        let v = NSHostingView(rootView: ZeroKitSettingChipLabel(text: text, interactive: interactive, busy: false)
            .environment(\.theme, Theme.system(for: .light)))
        return ceil(v.fittingSize.width)
    }
}
#endif
