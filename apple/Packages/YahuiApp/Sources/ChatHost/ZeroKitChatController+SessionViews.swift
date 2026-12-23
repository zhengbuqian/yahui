import AppState
import CoreGraphics
import DesignSystem
import Foundation
import ZeroKitCore

/// A button at the trailing edge of a queue row.
struct QueueRowButton {
    let hitId: String
    let label: String
    let primary: Bool
}

/// What a control of the session views does.
enum SessionAction: Equatable {
    case openTerminal
    case launchAnswer(requestId: String, optionId: String, inTerminal: Bool)
    case launchDetails
    case heldEdit(String)
    case heldDismiss(String)
    case heldUnblock(String)
    case queuedEdit(String)
    case queuedSteer
}

/// The session's state around the transcript (`ZeroKitSessionViews.swift`): the launch drawn in place of the
/// conversation and the messages held for it, the banner above the transcript, the sign-in card and the messages
/// queued at the agent at the transcript's end. Shared by the Mac and the touch host; taps come through `handleAction`.
extension ZeroKitChatController {
    // MARK: - The launch and its held messages

    /// A message the composer sends now waits for the agent (the launch is starting, asking or ready).
    public var launchHoldsSends: Bool { launch?.holds == true && !(session?.viewOnly ?? false) }

    /// The composer's text, sent while the launch holds: it waits here and goes by itself, in order, one at a time.
    /// False when nothing holds it.
    @discardableResult
    public func holdForLaunch(_ text: String) -> Bool {
        guard launchHoldsSends, let launch, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        heldSeq += 1
        heldMessages.append(ZeroKitHeldMessage(id: "h\(heldSeq)", text: text, state: nil, launchId: launch.id))
        pumpLaunch()
        requestRender(immediateWake: true)
        return true
    }

    /// The launch changed (`attach`). A new one: the placeholder's messages are this launch's, messages typed for
    /// another launch are never sent by this one, and one that needs the terminal gives the waiting messages back.
    /// Gone with a conversation bound (`handedOver`): they go to that conversation. Gone without one: they go back
    /// into the composer.
    func applyLaunch(_ next: ZeroKitLaunch?, handedOver: Bool) {
        let was = launch
        launch = next
        composer.launch = next
        launchDetailsOpen = launchDetailsOpen && next?.view == .terminal
        if launchAnswering != nil && next?.view != .ask { launchAnswering = nil }
        if let l = next {
            launchCarried = false
            if was?.id.isEmpty == true {
                for i in heldMessages.indices where heldMessages[i].launchId.isEmpty { heldMessages[i].launchId = l.id }
            }
            heldMessages.removeAll { $0.launchId != l.id && $0.state == "sent" }
            returnWaiting { $0.launchId != l.id }
            if !l.holds { returnWaiting() }
        } else if handedOver {
            launchStall = nil
            launchCarried = true
            heldMessages.removeAll { $0.state == "sent" }
        } else {
            launchStall = nil
            launchCarried = false
            returnWaiting()
            heldMessages.removeAll()
        }
        pumpLaunch()
    }

    /// Waiting messages (those `of` keeps, else all) back into the composer, in their order, above its text.
    func returnWaiting(_ of: (ZeroKitHeldMessage) -> Bool = { _ in true }) {
        let back = heldMessages.filter { $0.state == nil && of($0) }
        guard !back.isEmpty else { return }
        heldMessages.removeAll { m in back.contains { $0.id == m.id } }
        if let cb = onTakeBackToComposer { cb(back.map(\.text), []) } else { composer.takeBack(back.map(\.text)) }
    }

    /// The first waiting message goes when it can: with `launch.send` while the launch is ready, with `prompt.submit`
    /// once the conversation it was handed over to lists it; never while one is on its way or one's result is unknown.
    func pumpLaunch() {
        guard let next = heldMessages.first(where: { $0.state == nil }),
              !heldMessages.contains(where: { $0.state == "sending" || $0.state == "unknown" }) else { return }
        if let l = launch {
            guard l.ready, launchStall != launchJSON, let model else { return }
            setHeld(next.id) { $0.state = "sending" }
            let mid = machineId, pid = paneId, id = next.id
            let input: [String: JSONValue] = ["launch_id": .string(l.id), "text": .string(next.text)]
            Task { @MainActor [weak self] in
                let r = await model.submitLaunchCommand("launch.send", machineId: mid, paneId: pid, input: input,
                                                        done: { [weak self] final in self?.launchSent(id, final) })
                self?.launchSent(id, r)
            }
        } else if launchCarried, let session {
            guard timeline.header.capabilities.canSubmitPrompt, composer.own == nil,
                  !timeline.outbox.contains(where: { $0.kind == "prompt.submit" && $0.unconfirmed == nil
                      && ($0.receipt == "pending" || ($0.receipt == "unknown" && !$0.resolved)) }) else { return }
            setHeld(next.id) { $0.state = "sending" }
            let id = next.id, text = next.text
            Task { @MainActor [weak self] in
                let r = await session.send(text, attachments: [], force: false)
                guard let self else { return }
                // Taken: the outbox follows it from here. Refused: the text is the user's again.
                self.heldMessages.removeAll { $0.id == id }
                if r.receipt == "refused" {
                    if let cb = self.onTakeBackToComposer { cb([text], []) } else { self.composer.takeBack([text]) }
                }
                if self.heldMessages.isEmpty { self.launchCarried = false }
                self.pumpLaunch()
                self.requestRender(immediateWake: true)
            }
        }
        requestRender(immediateWake: true)
    }

    /// A `launch.send`'s receipt: delivered, sent; on its way, its result unknown until it resolves; refused, it and
    /// the messages after it go back into the composer, and nothing goes again until the launch changes.
    func launchSent(_ id: String, _ r: AppModel.LaunchReceipt) {
        guard heldMessages.contains(where: { $0.id == id }) else { return }
        switch r.receipt {
        case "delivered":
            setHeld(id) { $0.state = "sent"; $0.commandId = r.commandId }
        case "refused":
            if let m = heldMessages.first(where: { $0.id == id }) {
                heldMessages.removeAll { $0.id == id }
                heldMessages.insert(ZeroKitHeldMessage(id: m.id, text: m.text, state: nil, launchId: m.launchId), at: 0)
            }
            launchStall = launchJSON
            returnWaiting()
        default:
            setHeld(id) { $0.state = "unknown"; $0.commandId = r.commandId }
        }
        pumpLaunch()
        requestRender(immediateWake: true)
    }

    private func setHeld(_ id: String, _ change: (inout ZeroKitHeldMessage) -> Void) {
        guard let i = heldMessages.firstIndex(where: { $0.id == id }) else { return }
        change(&heldMessages[i])
    }

    /// A launch that ends without a conversation leaves the pane on its terminal, where no view updates this
    /// controller: it is told here, so its waiting messages become a draft and no later launch sends them.
    func followLaunch() {
        guard let model else { return }
        let mid = machineId, pid = paneId
        withObservationTracking {
            _ = model.paneHasChatPage(mid, pid)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let model = self.model else { return }
                if self.launchJSON != nil, !model.paneHasChatPage(self.machineId, self.paneId) {
                    self.attach(session: self.session, launchJSON: nil)
                }
                self.followLaunch()
            }
        }
    }

    func handleSessionAction(_ act: SessionAction, id: String) {
        switch act {
        case .openTerminal:
            model?.showTerminal(machineId, paneId)
        case let .launchAnswer(rid, oid, inTerminal):
            // An option chosen in the terminal answers nothing here.
            if inTerminal { model?.showTerminal(machineId, paneId); return }
            guard let model, let l = launch, launchAnswering == nil else { return }
            launchAnswering = oid
            let mid = machineId, pid = paneId
            let input: [String: JSONValue] = ["launch_id": .string(l.id), "request_id": .string(rid), "option_id": .string(oid)]
            Task { @MainActor [weak self] in
                let r = await model.submitLaunchCommand("launch.answer", machineId: mid, paneId: pid, input: input, done: { [weak self] _ in
                    self?.launchAnswering = nil
                    self?.requestRender(immediateWake: true)
                })
                // Pending: kept until the followed outcome comes; otherwise the launch's next state says what became of it.
                if r.receipt != "pending" { self?.launchAnswering = nil }
                self?.requestRender(immediateWake: true)
            }
        case .launchDetails:
            launchDetailsOpen.toggle()
        case .heldEdit(let hid):
            guard let m = heldMessages.first(where: { $0.id == hid && $0.state == nil }) else { return }
            heldMessages.removeAll { $0.id == hid }
            if let cb = onTakeBackToComposer { cb([m.text], []) } else { composer.takeBack([m.text]) }
        case .heldDismiss(let hid):
            heldMessages.removeAll { $0.id == hid && $0.state == nil }
        case .heldUnblock(let hid):
            // Let go: never sent again; the terminal takes input again once its command is resolved.
            guard let m = heldMessages.first(where: { $0.id == hid && $0.state == "unknown" }) else { return }
            heldMessages.removeAll { $0.id == hid }
            if let c = m.commandId, let model {
                let mid = machineId
                Task { @MainActor in _ = await model.resolveLaunchCommand(machineId: mid, commandId: c) }
            }
            pumpLaunch()
        case .queuedEdit(let text):
            guard let session else { return }
            Task { @MainActor [weak self] in
                let r = await session.editQueued(text)
                guard let self, r.receipt != "refused" else { return }
                if let cb = self.onTakeBackToComposer { cb(r.taken.map(\.text), r.taken.flatMap(\.attachmentIds)) }
                else { self.composer.takeBack(r.taken.map(\.text), attachments: r.taken.flatMap(\.attachmentIds)) }
            }
        case .queuedSteer:
            guard let session else { return }
            Task { @MainActor in _ = await session.steer() }
        }
        requestRender(immediateWake: true)
    }

    // MARK: - Launch views

    /// The launch in place of the conversation: its view in the middle of the pane, the held messages at the bottom.
    func drawLaunch(_ l: ZeroKitLaunch, ctx: RenderContext, vpRect: CGRect, colRect: CGRect, palette: ResolvedColors,
                    zoom: Float, hoveredID: String?) {
        let clip = vpRect
        let cardW = min(colRect.width, 480)
        let cardX = colRect.midX - cardW / 2
        let rows = heldMessages.count
        let heldH = CGFloat(rows) * 48
        let bottom = vpRect.maxY - CGFloat(contentInsetBottom) - 12
        // The middle of the space above the held messages.
        let midY = (vpRect.minY + CGFloat(contentInsetTop) + bottom - heldH) / 2
        switch l.view {
        case .start(let ready):
            let title = ready ? "\(l.name) is ready" : "Starting \(l.name)…"
            let size = CGFloat(15 * zoom)
            let tw = CGFloat(ctx.atlas.measureWidth(text: title, role: .semibold, sizePt: size))
            let ring: CGFloat = ready ? 0 : 26
            let x = colRect.midX - (tw + ring) / 2
            if !ready {
                drawSpinnerRing(ctx: ctx, centerX: Float(x + 8), centerY: Float(midY), radius: 6.5, dotSize: 2.6,
                                color: palette.textSecondary, alpha: 1, clip: clip)
            }
            ctx.drawText(title, xPt: Float(x + ring), yPt: Float(midY) - Float(size) * 0.62, role: .semibold, sizePt: size,
                         color: palette.textPrimary, maxWidthPt: colRect.width - ring, clipPt: clip, layer: .cards)
        case .ask:
            guard let ask = l.ask else { break }
            let card = CGRect(x: cardX, y: midY - 34, width: cardW, height: 68)
            drawPendingRequest(ask, rect: card, ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID, launchAsk: true)
        case .signIn:
            let c = signInCard(name: l.name, auth: ZeroKitAuth(state: "signed_out", detail: l.detail))
            let h = noticeCardHeight(c, width: Float(cardW), zoom: zoom)
            drawNoticeCard(c, rect: CGRect(x: cardX, y: midY - CGFloat(h) / 2, width: cardW, height: CGFloat(h)),
                           ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID)
        case .terminal:
            let c = needsTerminalCard(l)
            let h = noticeCardHeight(c, width: Float(cardW), zoom: zoom)
            let top = max(vpRect.minY + CGFloat(contentInsetTop) + 12, midY - CGFloat(h) / 2)
            drawNoticeCard(c, rect: CGRect(x: cardX, y: top, width: cardW, height: CGFloat(h)),
                           ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID)
        }
        var y = bottom - heldH + 8
        for m in heldMessages {
            drawHeldRow(m, rect: CGRect(x: colRect.minX, y: y, width: colRect.width, height: 40), ctx: ctx, clip: clip,
                        palette: palette, zoom: zoom, hoveredID: hoveredID)
            y += 48
        }
    }

    /// A card of the session views: a kicker with its mark, a title, a detail line, a screen's diagnosis behind
    /// Details, and its buttons (the first one primary).
    struct NoticeCard {
        enum Mark { case bad, spinner }
        var mark: Mark
        var kicker: String
        var title: String?
        var detail: String?
        var diagnosis: [String]?
        var buttons: [(id: String, label: String, action: SessionAction)]
    }

    func signInCard(name: String, auth: ZeroKitAuth) -> NoticeCard {
        let canOpen = composer.canOpenTerminal && !(session?.viewOnly ?? false)
        return NoticeCard(mark: auth.waiting ? .spinner : .bad,
                          kicker: auth.waiting ? "Waiting for sign-in in the terminal…" : "\(name) is signed out",
                          title: auth.waiting ? nil : "\(name) needs you to sign in",
                          detail: auth.detail.flatMap { $0.split(separator: "\n").first.map(String.init) },
                          diagnosis: nil,
                          buttons: canOpen ? [("auth-terminal", auth.waiting ? "Show terminal" : "Open terminal", .openTerminal)] : [])
    }

    func needsTerminalCard(_ l: ZeroKitLaunch) -> NoticeCard {
        let diag = l.screenShape.map { s in
            s.components(separatedBy: "\n") + (l.agentVersion.map { ["", "\(l.name) \($0)"] } ?? [])
        }
        var buttons: [(id: String, label: String, action: SessionAction)] = []
        if composer.canOpenTerminal { buttons.append(("launch-terminal", "Open terminal", .openTerminal)) }
        if diag != nil { buttons.append(("launch-details", launchDetailsOpen ? "Hide details" : "Details", .launchDetails)) }
        return NoticeCard(mark: .bad, kicker: l.name, title: l.terminalText, detail: l.detail,
                          diagnosis: launchDetailsOpen ? diag : nil, buttons: buttons)
    }

    private static let cardPad: Float = 16

    private func cardTitleLines(_ c: NoticeCard, width: Float, zoom: Float) -> [String] {
        c.title.map { wrapLines($0, role: .semibold, sizePt: CGFloat(14.5 * zoom), maxWidthPt: width - Self.cardPad * 2, atlas: lastAtlas) } ?? []
    }

    private func cardDetailLines(_ c: NoticeCard, width: Float, zoom: Float) -> [String] {
        c.detail.map { Array(wrapLines($0, role: .mono, sizePt: CGFloat(11.5 * zoom), maxWidthPt: width - Self.cardPad * 2, atlas: lastAtlas).prefix(3)) } ?? []
    }

    func noticeCardHeight(_ c: NoticeCard, width: Float, zoom: Float) -> Float {
        var h = Self.cardPad + 16 * zoom
        let title = cardTitleLines(c, width: width, zoom: zoom)
        if !title.isEmpty { h += 6 + Float(title.count) * 20 * zoom }
        let detail = cardDetailLines(c, width: width, zoom: zoom)
        if !detail.isEmpty { h += 8 + Float(detail.count) * 16 * zoom }
        if let d = c.diagnosis { h += 10 + Float(min(d.count, 14)) * 15 * zoom + 12 }
        if !c.buttons.isEmpty { h += 14 + 30 }
        return h + Self.cardPad
    }

    func drawNoticeCard(_ c: NoticeCard, rect: CGRect, ctx: RenderContext, clip: CGRect, palette: ResolvedColors,
                        zoom: Float, hoveredID: String?) {
        let width = Float(rect.width)
        ctx.addRect(rect, radiusPt: 12, fill: palette.codeBg, border: c.mark == .bad ? palette.danger.withAlpha(0.45) : palette.line,
                    borderWidthPt: 0.75, continuous: true, clipPt: clip, layer: .cards)
        let x = Float(rect.minX) + Self.cardPad
        var y = Float(rect.minY) + Self.cardPad
        let kSize = CGFloat(12 * zoom)
        switch c.mark {
        case .bad:
            ctx.addRect(CGRect(x: CGFloat(x), y: CGFloat(y + 4 * zoom), width: 8, height: 8), radiusPt: 4, fill: palette.danger,
                        clipPt: clip, layer: .cards)
        case .spinner:
            drawSpinnerRing(ctx: ctx, centerX: x + 4, centerY: y + 8 * zoom, radius: 4.5, dotSize: 2, color: palette.textSecondary,
                            alpha: 1, clip: clip)
        }
        ctx.drawText(c.kicker, xPt: x + 16, yPt: y, role: .medium, sizePt: kSize, color: palette.textSecondary,
                     maxWidthPt: CGFloat(width - Self.cardPad * 2 - 16), clipPt: clip, layer: .cards)
        y += 16 * zoom
        let title = cardTitleLines(c, width: width, zoom: zoom)
        if !title.isEmpty {
            y += 6
            for line in title {
                ctx.drawText(line, xPt: x, yPt: y, role: .semibold, sizePt: CGFloat(14.5 * zoom), color: palette.textPrimary,
                             clipPt: clip, layer: .cards)
                y += 20 * zoom
            }
        }
        let detail = cardDetailLines(c, width: width, zoom: zoom)
        if !detail.isEmpty {
            y += 8
            for line in detail {
                ctx.drawText(line, xPt: x, yPt: y, role: .mono, sizePt: CGFloat(11.5 * zoom), color: palette.textSecondary,
                             clipPt: clip, layer: .cards)
                y += 16 * zoom
            }
        }
        if let d = c.diagnosis {
            y += 10
            let shown = Array(d.prefix(14))
            let box = CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width - Self.cardPad * 2), height: CGFloat(Float(shown.count) * 15 * zoom + 12))
            ctx.addRect(box, radiusPt: 6, fill: palette.isLight ? SIMD4(0, 0, 0, 0.04) : SIMD4(1, 1, 1, 0.05), clipPt: clip, layer: .cards)
            var ly = y + 6
            for line in shown {
                ctx.drawText(line, xPt: x + 8, yPt: ly, role: .mono, sizePt: CGFloat(11 * zoom), color: palette.textPrimary,
                             maxWidthPt: box.width - 16, clipPt: clip, layer: .cards)
                ly += 15 * zoom
            }
            y += Float(box.height)
        }
        guard !c.buttons.isEmpty else { return }
        y += 14
        var bx = x
        for (i, b) in c.buttons.enumerated() {
            let primary = i == 0
            let bw = CGFloat(ctx.atlas.measureWidth(text: b.label, role: .semibold, sizePt: CGFloat(12.5 * zoom))) + 28
            let pill = CGRect(x: CGFloat(bx), y: CGFloat(y), width: bw, height: 30)
            let hover = hoveredID == b.id
            ctx.addRect(pill, radiusPt: 8, fill: primary ? palette.link.withAlpha(hover ? 0.85 : 1) : (hover ? palette.codeHover : palette.codeBg),
                        border: primary ? palette.link : palette.line, borderWidthPt: 0.75, continuous: true, clipPt: clip, layer: .cards)
            ctx.drawText(b.label, xPt: bx + 14, yPt: y + 7.5, role: .semibold, sizePt: CGFloat(12.5 * zoom),
                         color: primary ? (palette.isLight ? SIMD4(1, 1, 1, 1) : SIMD4(0.05, 0.05, 0.07, 1)) : palette.textPrimary,
                         clipPt: clip, layer: .cards)
            sessionActions[b.id] = b.action
            registerButton(ctx, HitRegion(id: b.id, rectPt: pill, clipRectPt: clip, zOrder: 12, role: .button, label: b.label),
                           radiusPt: 8, ink: palette.textPrimary, continuous: true)
            interactiveHitIds.insert(b.id)
            bx += Float(bw) + 8
        }
    }

    // MARK: - Rows: held here, queued at the agent

    /// A row in the look of an outbox row: its badge, its text, its buttons at the trailing edge. `frame`: draws its card.
    func drawQueueRow(badge: String, badgeColor: SIMD4<Float>, body: String, buttons: [QueueRowButton], rect: CGRect,
                      ctx: RenderContext, clip: CGRect, zoom: Float, hoveredID: String?, palette: ResolvedColors,
                      frame: Bool = true, border: SIMD4<Float>? = nil) {
        if frame {
            ctx.addRect(rect, radiusPt: 10, fill: palette.codeBg, border: border ?? palette.line, borderWidthPt: 0.75, clipPt: clip, layer: .cards)
        }
        var btnX = Float(rect.maxX) - 10
        let btnY = Float(rect.midY) - 11
        for btn in buttons.reversed() {
            let bw = Float(ctx.atlas.measureWidth(text: btn.label, role: .medium, sizePt: 11.5)) + 16
            btnX -= bw
            let pill = CGRect(x: CGFloat(btnX), y: CGFloat(btnY), width: CGFloat(bw), height: 22)
            let hover = hoveredID == btn.hitId
            let fill = hover ? palette.codeHover : (btn.primary ? palette.link.withAlpha(0.18) : palette.codeBg)
            ctx.addRect(pill, radiusPt: 6, fill: fill, border: btn.primary ? palette.link : palette.line, borderWidthPt: 0.75, clipPt: clip, layer: .cards)
            ctx.drawText(btn.label, xPt: btnX + 8, yPt: btnY + 4, role: .medium, sizePt: 11.5,
                         color: btn.primary ? palette.link : palette.textPrimary, clipPt: clip, layer: .cards)
            registerButton(ctx, HitRegion(id: btn.hitId, rectPt: pill, clipRectPt: clip, zOrder: 10, role: .button, label: btn.label),
                           radiusPt: 6, ink: palette.textPrimary)
            interactiveHitIds.insert(btn.hitId)
            btnX -= 6
        }
        let badgeW = ctx.drawText(badge, xPt: Float(rect.minX) + 12, yPt: Float(rect.midY) - 7, role: .semibold,
                                  sizePt: CGFloat(11.5 * zoom), color: badgeColor, clipPt: clip, layer: .cards)
        let textX = Float(rect.minX) + 20 + badgeW
        ctx.drawText(body, xPt: textX, yPt: Float(rect.midY) - 7, role: .regular, sizePt: CGFloat(12 * zoom), color: palette.textPrimary,
                     maxWidthPt: max(32, CGFloat(btnX - textX - 6)), clipPt: clip, layer: .cards)
    }

    /// A message held here: waiting, with Edit and Dismiss (it was never typed); on its way; sent; or its result
    /// unknown, with Unblock (never sent again).
    func drawHeldRow(_ m: ZeroKitHeldMessage, rect: CGRect, ctx: RenderContext, clip: CGRect, palette: ResolvedColors,
                     zoom: Float, hoveredID: String?) {
        var buttons: [QueueRowButton] = []
        switch m.state {
        case nil:
            buttons = [QueueRowButton(hitId: "held-edit:\(m.id)", label: "Edit", primary: false),
                       QueueRowButton(hitId: "held-dismiss:\(m.id)", label: "Dismiss", primary: false)]
            sessionActions["held-edit:\(m.id)"] = .heldEdit(m.id)
            sessionActions["held-dismiss:\(m.id)"] = .heldDismiss(m.id)
        case "unknown":
            buttons = [QueueRowButton(hitId: "held-unblock:\(m.id)", label: "Unblock", primary: true)]
            sessionActions["held-unblock:\(m.id)"] = .heldUnblock(m.id)
        default: break
        }
        let color = m.state == "sent" ? palette.success : m.state == "unknown" ? palette.danger : palette.link
        drawQueueRow(badge: m.badge, badgeColor: color, body: m.text, buttons: buttons, rect: rect, ctx: ctx, clip: clip,
                     zoom: zoom, hoveredID: hoveredID, palette: palette, border: palette.link.withAlpha(0.45))
    }

    /// A message the agent holds in its own queue: "At agent" with Edit and Send now where the capabilities offer
    /// them, or "Steering". A quieter fill and badge than Yahui's own rows: it waits at the agent, not in Yahui.
    func drawQueuedRow(_ q: ZeroKitQueuedMessage, rect: CGRect, ctx: RenderContext, clip: CGRect, palette: ResolvedColors,
                       zoom: Float, hoveredID: String?) {
        var buttons: [QueueRowButton] = []
        let caps = timeline.header.capabilities
        let viewOnly = session?.viewOnly ?? false
        if q.delivery == "queued" && !viewOnly {
            if caps.canEditQueued && !q.text.isEmpty {
                buttons.append(QueueRowButton(hitId: "agentq-edit:\(q.id)", label: "Edit", primary: false))
                sessionActions["agentq-edit:\(q.id)"] = .queuedEdit(q.text)
            }
            if caps.canSteer {
                buttons.append(QueueRowButton(hitId: "agentq-steer:\(q.id)", label: "Send now", primary: true))
                sessionActions["agentq-steer:\(q.id)"] = .queuedSteer
            }
        }
        ctx.addRect(rect, radiusPt: 10, fill: palette.codeBg.withAlpha(0.5), border: palette.line, borderWidthPt: 0.75,
                    clipPt: clip, layer: .cards)
        drawQueueRow(badge: q.delivery == "steer" ? "Steering" : "At agent", badgeColor: palette.textSecondary, body: q.text,
                     buttons: buttons, rect: rect, ctx: ctx, clip: clip, zoom: zoom, hoveredID: hoveredID, palette: palette, frame: false)
    }

    /// The messages the agent holds that no outbox row draws.
    var queuedAtAgent: [ZeroKitQueuedMessage] {
        ZeroKitQueuedMessage.atAgent(timeline.header.queue, outbox: timeline.outbox)
    }

    // MARK: - The transcript's end

    /// The height the held messages (handed over), the messages queued at the agent and the sign-in card take after
    /// the outbox rows.
    func sessionFooterHeight(widthPt: Float) -> Float {
        guard launch == nil else { return 0 }
        let zoom = Float(max(70, min(200, zoomPercent))) / 100.0
        var h = Float(heldMessages.count + queuedAtAgent.count) * 48
        if let auth = timeline.header.auth {
            h += noticeCardHeight(signInCard(name: timeline.header.agentName ?? "The agent", auth: auth), width: max(180, widthPt), zoom: zoom) + 8
        }
        return h > 0 ? h + 8 : 0
    }

    /// Draws the session footer from `y`; the y after it.
    func drawSessionFooter(atY start: Float, colRect: CGRect, ctx: RenderContext, clip: CGRect, cull: (Float, Float),
                           palette: ResolvedColors, zoom: Float, hoveredID: String?) -> Float {
        guard launch == nil else { return start }
        var y = start
        func shown(_ r: CGRect) -> Bool { r.maxY >= CGFloat(cull.0) && r.minY <= CGFloat(cull.1) }
        for m in heldMessages {
            let r = CGRect(x: colRect.minX, y: CGFloat(y), width: colRect.width, height: 40)
            if shown(r) { drawHeldRow(m, rect: r, ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID) }
            y += 48
        }
        for q in queuedAtAgent {
            let r = CGRect(x: colRect.minX, y: CGFloat(y), width: colRect.width, height: 40)
            if shown(r) { drawQueuedRow(q, rect: r, ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID) }
            y += 48
        }
        if let auth = timeline.header.auth {
            let c = signInCard(name: timeline.header.agentName ?? "The agent", auth: auth)
            let h = noticeCardHeight(c, width: Float(colRect.width), zoom: zoom)
            let r = CGRect(x: colRect.minX, y: CGFloat(y), width: colRect.width, height: CGFloat(h))
            if shown(r) { drawNoticeCard(c, rect: r, ctx: ctx, clip: clip, palette: palette, zoom: zoom, hoveredID: hoveredID) }
            y += h + 8
        }
        return y
    }

    // MARK: - The banner

    private static let bannerHeight: Float = 30

    /// The space the banner takes above the first row (none while a launch is drawn or no banner is shown).
    var bannerSpace: Float { launch == nil && timeline.header.banner != nil ? Self.bannerHeight + 2 : 0 }

    /// Where rows show while the banner is drawn: below it.
    func bannerRowClip(_ vpRect: CGRect) -> CGRect {
        let top = vpRect.minY + CGFloat(contentInsetTop + 8 + Self.bannerHeight + 2)
        return CGRect(x: vpRect.minX, y: top, width: vpRect.width, height: max(0, vpRect.maxY - top))
    }

    /// The banner at the top of the chat, in its own space: the title in its tone, then what follows it; the end is
    /// cut first on a narrow pane (the clock time before the countdown).
    func drawBanner(ctx: RenderContext, vpRect: CGRect, colRect: CGRect, palette: ResolvedColors, zoom: Float) {
        guard let b = timeline.header.banner else { return }
        let w = b.words(now: now(), windowNames: timeline.header.windowNames)
        let rect = CGRect(x: colRect.minX, y: vpRect.minY + CGFloat(contentInsetTop) + 8, width: colRect.width, height: CGFloat(Self.bannerHeight))
        let tone: SIMD4<Float> = switch w.tone {
        case .bad: palette.danger
        case .warn: palette.isLight ? SIMD4(0.78, 0.48, 0.02, 1) : SIMD4(0.98, 0.74, 0.28, 1)
        case .plain: palette.textSecondary
        }
        ctx.addSoftShadow(rect, radiusPt: 10, sigmaPt: 5, offsetYPt: 1, color: SIMD4(0, 0, 0, palette.isLight ? 0.08 : 0.24),
                          clipPt: vpRect, layer: .overlay)
        ctx.addRect(rect, radiusPt: 10, fill: palette.floatingSurface, border: tone.withAlpha(0.5), borderWidthPt: 0.75,
                    continuous: true, clipPt: vpRect, layer: .overlay)
        var x = Float(rect.minX) + 12
        let midY = Float(rect.midY)
        ctx.addRect(CGRect(x: CGFloat(x + 1), y: CGFloat(midY - 4), width: 8, height: 8), radiusPt: 4, fill: tone, clipPt: vpRect, layer: .overlay)
        x += 18
        let size = CGFloat(12 * zoom)
        let maxX = Float(rect.maxX) - 12
        let tw = ctx.drawText(w.title, xPt: x, yPt: midY - Float(size) * 0.62, role: .semibold, sizePt: size, color: tone,
                              maxWidthPt: CGFloat(maxX - x), clipPt: vpRect, layer: .overlay)
        x += tw + 8
        if !w.detail.isEmpty && x < maxX - 24 {
            let detailRect = CGRect(x: CGFloat(x), y: rect.minY, width: CGFloat(maxX - x), height: rect.height)
            ctx.drawText(w.detail, xPt: x, yPt: midY - Float(size) * 0.62, role: .regular, sizePt: size, color: palette.textSecondary,
                         maxWidthPt: detailRect.width, clipPt: vpRect, layer: .overlay)
            if w.ticks { liveMotion.drewEverySecond(detailRect, clip: vpRect, opacity: 1) }
        }
    }
}

private extension SIMD4 where Scalar == Float {
    func withAlpha(_ a: Float) -> SIMD4<Float> { SIMD4<Float>(x, y, z, a) }
}
