#if os(macOS)
import AppKit
#endif
import AppState
import DesignSystem
import PaneLayout
import Observation
import SwiftUI

/// The toast stack: bottom trailing, at most three, one
/// sentence each with up to two text buttons and ×; errors stay, info
/// counts down (a bar) and hovering pauses it. It lives in a child panel of
/// the main window so it shows above sheets.
struct ToastStack: View {
    let center: ToastCenter
    /// The stack's size (the panel follows it, so empty space never takes clicks).
    let sized: @MainActor (CGSize) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = PerfProbe.count("ToastStack")
        VStack(alignment: .trailing, spacing: DesignTokens.Layout.macToastStackSpacing) {
            ForEach(center.toasts) { t in
                ToastView(center: center, toast: t)
                    // Appearing and leaving: dur-slow with ease-enter / ease-exit.
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .bottom))
                            .animation(.timingCurve(DesignTokens.Easing.easeEnter, duration: DesignTokens.Motion.durSlow)),
                        removal: .opacity.animation(.timingCurve(DesignTokens.Easing.easeExit, duration: DesignTokens.Motion.durSlow))))
            }
        }
        .padding(DesignTokens.Layout.macToastMargin)
        .fixedSize()
        // Nothing moves with Reduce Motion.
        .transaction { if reduceMotion { $0.disablesAnimations = true; $0.animation = nil } }
        .animation(reduceMotion ? nil : .timingCurve(DesignTokens.Easing.easeStandard, duration: DesignTokens.Motion.durSlow),
                   value: center.toasts.map(\.id))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sized($0) }
    }
}

private struct ToastView: View {
    let center: ToastCenter
    let toast: Toast
    @Environment(\.theme) private var theme

    private typealias Layout = DesignTokens.Layout

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.toast)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: Layout.macToastSpacing) {
                Group {
                    switch toast.level {
                    case .progress: ProgressView().controlSize(.small)
                    case .info:
                        Image(systemName: "info.circle.fill").font(.yahui(.macToastSymbol)).foregroundStyle(theme.color(.nativeAccent))
                    case .error:
                        Image(systemName: "exclamationmark.circle.fill").font(.yahui(.macToastSymbol)).foregroundStyle(theme.color(.danger))
                    }
                }
                .frame(width: Layout.macToastSymbol, height: Layout.macToastSymbol)
                VStack(alignment: .leading, spacing: 6) {
                    Text(toast.message)
                        .font(.yahui(.macCallout))
                        .foregroundStyle(theme.color(.nativeText))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !toast.actions.isEmpty {
                        HStack(spacing: 12) {
                            ForEach(toast.actions) { a in
                                Button(a.title) { center.perform(a, on: toast.id) }
                                    .linkButtonStyle()
                                    .font(.yahui(.macCallout))
                                    .debugFrame("toast-action:\(toast.id):\(a.kind.rawValue)")
                            }
                        }
                    }
                }
                Button { center.dismiss(toast.id) } label: {
                    Image(systemName: "xmark").font(.yahui(.macToastDismissGlyph))
                        .frame(width: Layout.macToastDismiss, height: Layout.macToastDismiss)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.color(.nativeSecondary))
                .accessibilityLabel(L10n.t("toast.action.dismiss"))
                .debugFrame("toast-dismiss:\(toast.id)")
            }
            .padding(Layout.macToastPadding)
            if toast.level == .info, let deadline = toast.dismissAt {
                Countdown(deadline: deadline, total: ToastCenter.infoDuration)
            }
        }
        .frame(width: Layout.macToastWidth, alignment: .leading)
        .yahuiSurface(.toast, in: shape)
        .overlay(shape.strokeBorder(theme.color(.nativeToastBorder), lineWidth: Layout.macToastBorder))
        .clipShape(shape)
        .yahuiShadow(.toast)
        .onHover { center.hover(toast.id, $0) }
        .task(id: toast.dismissAt) {
            guard let deadline = toast.dismissAt else { return }
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            if !Task.isCancelled { center.expire() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("operation-toast")
        .debugFrame("toast:\(toast.id)")
    }
}

/// The info toast's remaining time.
private struct Countdown: View {
    let deadline: Date
    let total: TimeInterval
    @Environment(\.theme) private var theme

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1)) { ctx in
            let left = max(0, deadline.timeIntervalSince(ctx.date)) / total
            GeometryReader { g in
                // The 3 pt accent bar, at full strength.
                Rectangle().fill(theme.color(.nativeAccent))
                    .frame(width: g.size.width * left)
            }
        }
        .frame(height: DesignTokens.Layout.macToastCountdown)
    }
}

#if os(macOS)
/// A borderless child panel at the main window's bottom trailing corner,
/// sized to the stack, above the window and its sheets.
@MainActor final class ToastPanel {
    private(set) var panel: NSPanel?
    private weak var parent: NSWindow?
    private weak var center: ToastCenter?
    private var size: CGSize = .zero
    private var observers: [NSObjectProtocol] = []

    func attach(to window: NSWindow, center: ToastCenter) {
        guard parent !== window else { return }
        parent = window
        self.center = center
        let p = ToastNSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.identifier = NSUserInterfaceItemIdentifier("yahui-toasts")
        // The panel is never key, so every click in it is a first click: the hosting view takes it
        // and the buttons act on it (with neither, a click only offered to activate the panel and
        // no button ever ran).
        let host = ToastHostingView(rootView: ToastStack(center: center) { [weak self] s in self?.resize(s) }
            .allowsWindowActivationEvents(true)
            .yahuiThemeRoot())
        host.sizingOptions = []
        p.contentView = host
        self.host = host
        observe(center)
        window.addChildWindow(p, ordered: .above)
        panel = p
        let nc = NotificationCenter.default
        // The panel resized itself (its content grew): keep it in the window's corner.
        observers.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.panel, let w = self.parent else { return }
                let want = NSPoint(x: w.frame.maxX - p.frame.width, y: w.frame.minY)
                if p.frame.origin != want { p.setFrameOrigin(want) }
            }
        })
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didEndSheetNotification,
                     NSWindow.willBeginSheetNotification] {
            observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        place()
    }

    private var host: NSView?

    /// The panel follows the stack's fitting size whenever the toasts change
    /// (a zero-sized hosting view never lays its content out by itself).
    private func observe(_ center: ToastCenter) {
        withObservationTracking {
            _ = center.toasts.map { "\($0.id)\($0.message)\($0.actions.count)" }
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.fit()
                    self?.observe(center)
                }
            }
        }
        fit()
    }

    /// Lays the stack out, so it reports its size (`sized`). The hosting view has no sizing
    /// options, so its `fittingSize` is always zero: never read as the stack's size, which it
    /// would overwrite.
    private func fit() {
        guard let host else { return }
        host.layoutSubtreeIfNeeded()
        // Once more after the insertion animation settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated { self?.host?.layoutSubtreeIfNeeded() }
        }
    }

    private func resize(_ s: CGSize) {
        size = s
        place()
    }

    private func place() {
        guard let p = panel, let w = parent else { return }
        // Clicks reach the panel only while it shows notices; empty, the corner
        // of the window under it takes them.
        p.ignoresMouseEvents = center?.toasts.isEmpty ?? true
        let f = w.frame
        p.setFrame(NSRect(x: f.maxX - size.width, y: f.minY, width: max(1, size.width), height: max(1, size.height)), display: true)
        if p.parent == nil { w.addChildWindow(p, ordered: .above) }
        // Just above its window, never raising it: `orderFront` on a child
        // window brings its parent forward too, over Settings while Settings is
        // in use (a toast that changes then hid Settings behind the main window).
        p.order(.above, relativeTo: w.windowNumber)
    }
}

/// The toast panel's content: it takes the first click (the panel is never key).
final class ToastHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The toast panel never takes the key window: after a click on a toast's
/// button the main window is key again, so the next shortcut reaches it.
final class ToastNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        if event.type == .leftMouseUp, let p = parent, !p.isKeyWindow {
            p.makeKey()
        }
    }
}
#endif

