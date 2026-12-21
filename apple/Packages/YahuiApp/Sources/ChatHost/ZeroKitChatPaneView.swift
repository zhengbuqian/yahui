#if os(macOS)
import AppKit
import AppState
import DesignSystem
import SwiftUI
import ZeroKitMac

/// SwiftUI bridge mounting `ZeroKitChatContainerView` inside a Yahui pane plate.
public struct ZeroKitChatCanvasRepresentable: NSViewRepresentable {
    let controller: ZeroKitChatController
    let session: ChatSession?
    let launchJSON: String?
    let theme: Theme
    let messageWidth: MessageWidth
    let zoomPercent: Int
    let contextMenu: (@MainActor () -> [NSMenuItem])?

    public func makeNSView(context: Context) -> ZeroKitChatContainerView {
        let container = try! ZeroKitChatContainerView(controller: controller)
        controller.canvasView = container.canvasView
        return container
    }

    public func updateNSView(_ container: ZeroKitChatContainerView, context: Context) {
        if container.canvasView.controller !== controller {
            container.canvasView.controller = controller
            controller.canvasView = container.canvasView
        }
        let appearanceChanged = controller.theme.id != theme.id
            || controller.messageWidth != messageWidth
            || controller.zoomPercent != zoomPercent
        controller.theme = theme
        controller.messageWidth = messageWidth
        controller.zoomPercent = zoomPercent
        controller.paneMenu = contextMenu
        container.canvasView.isLightMode = (theme.appearance == .light)
        controller.attach(session: session, launchJSON: launchJSON)
        if appearanceChanged {
            controller.requestRender()
        }
    }

    public static func dismantleNSView(_ container: ZeroKitChatContainerView, coordinator: ()) {
        if let ctrl = container.canvasView.controller as? ZeroKitChatController,
           ctrl.canvasView === container.canvasView {
            ctrl.canvasView = nil
        }
    }
}

/// Experimental ZeroKit Metal chat pane: ZeroKit Metal transcript above + lightweight native
/// SwiftUI composer below. Preserves Yahui's translucent plate glass underneath.
public struct ZeroKitChatPaneContent: View {
    let model: AppModel
    let machineId: String
    let paneId: String
    let session: ChatSession?
    let launchJSON: String?
    let focused: Bool
    let automaticallyHideComposer: Bool
    let contextMenu: (@MainActor () -> [NSMenuItem])?
    let onActivatePane: (() -> Void)?

    @State private var headerState = ZeroKitChatTimeline.HeaderState()
    @State private var outbox: [OutboxEntryValue] = []
    @State private var composerState = ComposerState(mode: "send", canSend: false)
    @State private var draftText = ""
    @State private var composerHeight: CGFloat = 22
    @State private var sendError: String?
    @State private var sending = false
    @State private var mediaModal: (items: [ZeroKitMediaModalItem], index: Int)?
    @Environment(\.theme) private var theme

    public init(
        model: AppModel,
        machineId: String,
        paneId: String,
        session: ChatSession?,
        launchJSON: String? = nil,
        focused: Bool,
        automaticallyHideComposer: Bool = false,
        contextMenu: (@MainActor () -> [NSMenuItem])? = nil,
        onActivatePane: (() -> Void)? = nil
    ) {
        self.model = model
        self.machineId = machineId
        self.paneId = paneId
        self.session = session
        self.launchJSON = launchJSON
        self.focused = focused
        self.automaticallyHideComposer = automaticallyHideComposer
        self.contextMenu = contextMenu
        self.onActivatePane = onActivatePane
    }

    private var controller: ZeroKitChatController {
        ZeroKitChatRegistry.shared.controller(machineId: machineId, paneId: paneId, model: model)
    }

    private var draftKey: String {
        if let conv = session?.conversationId {
            return "\(machineId)/\(conv)"
        }
        return "\(machineId)/\(paneId)"
    }

    private var boxMaxWidth: CGFloat? {
        let zoom = CGFloat(max(70, min(200, model.preferences.chatZoomPercent))) / 100.0
        return ChatColumn.boxMaxWidth(model.preferences.messageWidth, zoom: zoom)
    }

    public var body: some View {
        let ctrl = controller
        VStack(spacing: 0) {
            ZeroKitChatCanvasRepresentable(
                controller: ctrl,
                session: session,
                launchJSON: launchJSON,
                theme: theme,
                messageWidth: model.preferences.messageWidth,
                zoomPercent: model.preferences.chatZoomPercent,
                contextMenu: contextMenu
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !automaticallyHideComposer {
                composerMount(controller: ctrl)
            }
        }
        .overlay {
            if let modal = mediaModal, !modal.items.isEmpty {
                let idxBinding = Binding<Int>(
                    get: { mediaModal?.index ?? 0 },
                    set: { newIdx in
                        if var cur = mediaModal {
                            cur.index = newIdx
                            mediaModal = cur
                        }
                    }
                )
                ZeroKitPaneMediaModal(
                    items: modal.items,
                    selectedIndex: idxBinding,
                    isLocalOnThisMac: model.isThisMac(machineId),
                    onClose: { mediaModal = nil }
                )
                .transition(.opacity)
            }
        }
        .onAppear {
            syncInitial(controller: ctrl)
        }
        .onChange(of: draftKey) { _, _ in
            draftText = model.chats.draft(key: draftKey)
        }
        .onChange(of: mediaModal?.items.count ?? -1) { _, _ in
            ctrl.isMediaModalOpen = (mediaModal != nil)
        }
        .onChange(of: draftText) { _, newValue in
            model.chats.setDraft(newValue, key: draftKey)
        }
        .onChange(of: automaticallyHideComposer) { _, hidden in
            if hidden, let tv = ctrl.composerTextView, let w = tv.window,
               w.firstResponder === tv, let canvas = ctrl.canvasView {
                w.makeFirstResponder(canvas)
            }
        }
    }

    private func syncInitial(controller ctrl: ZeroKitChatController) {
        draftText = model.chats.draft(key: draftKey)
        headerState = ctrl.timeline.header
        outbox = ctrl.timeline.outbox
        composerState = ctrl.timeline.composer
        ctrl.onComposerEvent = { h, o, c in
            headerState = h
            outbox = o
            composerState = c
        }
        ctrl.onPresentMediaModal = { items, index in
            guard !items.isEmpty else { return }
            mediaModal = (items, max(0, min(items.count - 1, index)))
            ctrl.isMediaModalOpen = true
        }
        if !automaticallyHideComposer && focused && model.focusArea == .panes {
            DispatchQueue.main.async { ctrl.focusComposer() }
        }
    }

    @ViewBuilder
    private func composerMount(controller ctrl: ZeroKitChatController) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sendError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.color(.danger))
                    Text(sendError)
                        .font(.caption)
                        .foregroundStyle(theme.color(.danger))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Dismiss") { self.sendError = nil }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(theme.color(.secondary))
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }

            if composerState.mode == "readonly" {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.footnote)
                    Text(composerState.reason.isEmpty ? "Read only" : composerState.reason)
                        .font(.callout)
                    Spacer(minLength: 0)
                    Button("Web View") {
                        model.toggleChatRenderer(machineId, paneId)
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.color(.link))
                }
                .foregroundStyle(theme.color(.secondary))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            } else {
                ZeroKitComposerTextView(
                    text: $draftText,
                    measuredHeight: $composerHeight,
                    textColor: NSColor(theme.color(.text)),
                    placeholderColor: NSColor(theme.color(.secondary)),
                    accentColor: NSColor(theme.color(.link)),
                    isDisabled: sending,
                    controller: ctrl,
                    onActivatePane: { onActivatePane?() },
                    onSubmit: { submitPrompt(controller: ctrl) }
                )
                .frame(height: composerHeight)
                .padding(.horizontal, 10)
                .padding(.top, 10)

                HStack(spacing: 8) {
                    if !headerState.settings.isEmpty {
                        Text(headerState.settings.map(\.label).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(theme.color(.secondary))
                            .lineLimit(1)
                    }
                    if let used = headerState.usedTokens, let win = headerState.windowTokens, win > 0 {
                        let pct = Int((Double(used) / Double(win) * 100.0).rounded())
                        Text("\(pct)% ctx")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(theme.color(.secondary))
                    }
                    if let reason = composerState.sendReason, !composerState.canSend {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(theme.color(.secondary))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    if headerState.isWorking || session?.liveWorking == true {
                        Button {
                            stopAgent()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(theme.color(.danger))
                        }
                        .buttonStyle(.plain)
                        .help("Stop agent")
                    }

                    let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let canClickSend = !trimmed.isEmpty && !sending && session != nil && composerState.canSend
                    Button {
                        submitPrompt(controller: ctrl)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(canClickSend ? theme.color(.link) : theme.color(.nativeTertiary))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canClickSend)
                    .help("Send message (Return · Shift+Return for newline)")
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onActivatePane?()
            ctrl.focusComposer()
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.bubble, style: .continuous))
        .frame(maxWidth: boxMaxWidth ?? .infinity)
        .padding(.horizontal, DesignTokens.Spacing.chatContentGutter)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private func submitPrompt(controller ctrl: ZeroKitChatController) {
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending, let session else { return }
        sending = true
        sendError = nil
        let original = draftText
        draftText = ""
        if model.preferences.scrollToBottomOnSend {
            ctrl.snapToLatest()
        }
        Task { @MainActor in
            let receipt = await session.send(text)
            sending = false
            if receipt.receipt == "refused" {
                draftText = original
                sendError = receipt.message ?? receipt.reason ?? "Send refused"
            } else {
                model.chats.setDraft("", key: draftKey)
            }
        }
    }

    private func stopAgent() {
        guard let session else { return }
        Task { @MainActor in
            let r = await session.stop()
            if r.receipt == "refused" {
                sendError = r.message ?? r.reason ?? "Stop refused"
            }
        }
    }
}

/// AppKit NSTextView composer supporting Return to submit (when IME is idle),
/// Shift+Return / Option+Return to insert newlines, and auto-growing 1..8 lines.
private struct ZeroKitComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let textColor: NSColor
    let placeholderColor: NSColor
    let accentColor: NSColor
    let isDisabled: Bool
    weak var controller: ZeroKitChatController?
    let onActivatePane: () -> Void
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> ComposerScrollView {
        let scroll = ComposerScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false

        let tv = ZeroKitInputTextView(frame: .zero)
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.allowsUndo = true
        tv.font = .systemFont(ofSize: 13.5)
        tv.textColor = textColor
        tv.placeholderColor = placeholderColor
        tv.insertionPointColor = accentColor
        tv.textContainerInset = NSSize(width: 4, height: 2)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.minSize = NSSize(width: 0, height: 20)
        tv.delegate = context.coordinator
        tv.onSubmit = { [weak coord = context.coordinator] in coord?.parent.onSubmit() }
        tv.onActivatePane = { [weak coord = context.coordinator] in coord?.parent.onActivatePane() }
        tv.string = text

        scroll.documentView = tv
        scroll.textView = tv
        scroll.onLayoutWidthChanged = { [weak coord = context.coordinator] in
            coord?.recomputeHeight()
        }
        controller?.composerTextView = tv
        DispatchQueue.main.async {
            context.coordinator.recomputeHeight()
        }
        return scroll
    }

    func updateNSView(_ scroll: ComposerScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.textView else { return }
        if controller?.composerTextView !== tv {
            controller?.composerTextView = tv
        }
        if tv.string != text && !tv.hasMarkedText() {
            let sel = tv.selectedRanges
            tv.string = text
            let maxLen = (text as NSString).length
            let clamped = sel.compactMap { v -> NSValue? in
                let r = v.rangeValue
                if r.location <= maxLen {
                    return NSValue(range: NSRange(location: r.location, length: min(r.length, maxLen - r.location)))
                }
                return nil
            }
            if !clamped.isEmpty { tv.selectedRanges = clamped }
            context.coordinator.recomputeHeight()
        }
        tv.isEditable = !isDisabled
        tv.textColor = textColor
        tv.placeholderColor = placeholderColor
        tv.insertionPointColor = accentColor
        tv.onSubmit = { [weak coord = context.coordinator] in coord?.parent.onSubmit() }
        tv.onActivatePane = { [weak coord = context.coordinator] in coord?.parent.onActivatePane() }
    }

    static func dismantleNSView(_ scroll: ComposerScrollView, coordinator: Coordinator) {
        if let tv = scroll.textView, coordinator.parent.controller?.composerTextView === tv {
            coordinator.parent.controller?.composerTextView = nil
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ZeroKitComposerTextView
        init(parent: ZeroKitComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if parent.text != tv.string {
                parent.text = tv.string
            }
            recomputeHeight()
        }

        func recomputeHeight() {
            guard let tv = parent.controller?.composerTextView,
                  let lm = tv.layoutManager,
                  let tc = tv.textContainer else { return }
            if tv.string.isEmpty {
                let target: CGFloat = 22
                if abs(parent.measuredHeight - target) > 0.5 {
                    parent.measuredHeight = target
                }
                if let sv = tv.enclosingScrollView, sv.hasVerticalScroller {
                    sv.hasVerticalScroller = false
                }
                return
            }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            let raw = ceil(used.height + tv.textContainerInset.height * 2 + 2)
            let target = min(166, max(22, raw))
            if abs(parent.measuredHeight - target) > 0.5 {
                parent.measuredHeight = target
            }
            if let sv = tv.enclosingScrollView {
                let needsScroll = raw > 168
                if sv.hasVerticalScroller != needsScroll {
                    sv.hasVerticalScroller = needsScroll
                }
            }
        }
    }

    final class ComposerScrollView: NSScrollView {
        weak var textView: ZeroKitInputTextView?
        var onLayoutWidthChanged: (() -> Void)?
        private var lastW: CGFloat = 0

        override func layout() {
            super.layout()
            let w = contentSize.width
            if abs(w - lastW) > 1 {
                lastW = w
                textView?.frame.size.width = w
                textView?.textContainer?.containerSize.width = w
                if let tv = textView, !tv.string.isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        self?.onLayoutWidthChanged?()
                    }
                }
            }
        }
    }

    final class ZeroKitInputTextView: NSTextView {
        var placeholderColor: NSColor = .secondaryLabelColor
        var onSubmit: (() -> Void)?
        var onActivatePane: (() -> Void)?

        override var acceptsFirstResponder: Bool { isEditable }

        override func mouseDown(with event: NSEvent) {
            if let w = window, w.firstResponder !== self {
                w.makeFirstResponder(self)
            }
            onActivatePane?()
            super.mouseDown(with: event)
        }

        override func keyDown(with event: NSEvent) {
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if mods.contains(.shift) || mods.contains(.option) {
                    insertNewlineIgnoringFieldEditor(nil)
                    return
                }
                if !mods.contains(.command) && !mods.contains(.control) {
                    onSubmit?()
                    return
                }
            }
            super.keyDown(with: event)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font ?? NSFont.systemFont(ofSize: 13.5),
                    .foregroundColor: placeholderColor.withAlphaComponent(0.68)
                ]
                let x = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5)
                let y = textContainerInset.height
                ("Message…" as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
            }
        }
    }
}
#endif
