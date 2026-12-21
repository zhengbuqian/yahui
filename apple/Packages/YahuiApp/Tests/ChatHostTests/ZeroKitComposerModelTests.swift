@testable import AppState
import Foundation
import Testing
@testable import ChatHost

/// A conversation that records what the composer asks of it and answers as told.
@MainActor final class RecordingComposerSession: ZeroKitComposerSession {
    var calls: [String] = []
    var sendReceipt = SendReceipt(receipt: "delivered", commandId: "c1")
    var settingReceipt = "delivered"

    func send(_ text: String, attachments: [String], force: Bool) async -> SendReceipt {
        calls.append("send:\(text):\(force)")
        return sendReceipt
    }
    func stop() async -> (receipt: String, reason: String?, message: String?) { calls.append("stop"); return ("delivered", nil, nil) }
    func setSetting(category: String, value: String) async -> (receipt: String, reason: String?, message: String?, resultJSON: String?) {
        calls.append("set:\(category)=\(value)")
        return (settingReceipt, nil, nil, nil)
    }
    func verifySession() async -> (commandId: String?, receipt: String, reason: String?, message: String?, resultJSON: String?) {
        calls.append("verify")
        return (nil, "delivered", nil, nil, #"{"outcome":"not_verified","reason":"panel_not_seen"}"#)
    }
    func check(_ id: String) async { calls.append("check:\(id)") }
    func resolve(_ id: String) async -> String? { calls.append("resolve:\(id)"); return nil }
    func retry(_ id: String) async -> (receipt: String, reason: String?, message: String?, commandId: String?) {
        calls.append("retry:\(id)")
        return ("delivered", nil, nil, "c2")
    }
    func dismiss(_ id: String) { calls.append("dismiss:\(id)") }
}

@MainActor
@Suite("ZeroKit composer model and the touch box's state", .serialized)
struct ZeroKitComposerModelTests {
    typealias Header = ZeroKitChatTimeline.HeaderState

    private func header(available: Set<String> = ["prompt.submit"], unavailable: [String: String] = [:],
                        overridable: Set<String> = [], gate: String? = nil, working: Bool = false) -> Header {
        var h = Header()
        h.agentName = "Agent"
        h.capabilities.available = available
        h.capabilities.unavailable = unavailable
        h.capabilities.overridable = overridable
        h.capabilities.gateCommand = gate
        h.isWorking = working
        return h
    }

    private func make(_ h: Header, outbox: [OutboxEntryValue] = [], composer: ComposerState = ComposerState(mode: "send", canSend: true),
                      draft: String = "") -> (ZeroKitComposerModel, RecordingComposerSession) {
        let m = ZeroKitComposerModel(), s = RecordingComposerSession()
        m.session = s
        m.reset(draft: draft)
        m.update(header: h, outbox: outbox, composer: composer)
        return (m, s)
    }

    private func box(_ m: ZeroKitComposerModel) -> ComposerBox {
        guard let b = ComposerBox.decode(m.boxJSON()) else {
            Issue.record("the box state does not decode: \(m.boxJSON())")
            return .initial
        }
        return b
    }

    // MARK: - Mode, placeholder, Send and Stop

    @Test func idleWithAnEmptyDraftOffersSendOffAndTheAgentsPlaceholder() {
        let (m, _) = make(header())
        let b = box(m)
        #expect(b.mode == "send")
        #expect(b.placeholder == "Message Agent")
        #expect(b.fieldEditable)
        #expect(b.control == ComposerBox.Control(look: .send, enabled: false, label: "Send"))
        #expect(b.hintLine == nil)
        m.input("hello")
        let typed = box(m)
        #expect(typed.text == "hello")
        #expect(typed.control.enabled)
    }

    @Test func workingWithAnEmptyDraftIsStopAndATypedDraftIsSend() {
        let (m, s) = make(header(available: ["prompt.submit", "agent.interrupt"], working: true))
        #expect(box(m).control == ComposerBox.Control(look: .stop, enabled: true, label: "Stop response"))
        m.sendOrStop()
        m.input("more")
        #expect(box(m).control.look == .send)
        m.update(header: header(available: ["prompt.submit", "agent.interrupt"], working: true),
                 outbox: [OutboxEntryValue(commandId: "i1", kind: "agent.interrupt", receipt: "pending")], composer: ComposerState(mode: "send", canSend: true))
        m.input("")
        #expect(box(m).control.look == .stopping)
        _ = s
    }

    @Test func stopSendsTheInterrupt() async {
        let (m, s) = make(header(available: ["prompt.submit", "agent.interrupt"], working: true))
        await m.sendOrStop()?.value
        #expect(s.calls == ["stop"])
    }

    @Test func disabledAndReadOnlyModesSayWhyAndOfferNothing() {
        let (m, _) = make(header(), composer: ComposerState(mode: "disabled", reason: "Sending is not available"))
        var b = box(m)
        #expect(b.mode == "disabled")
        #expect(b.placeholder == "Sending is not available")
        #expect(!b.control.enabled)
        m.update(header: header(), outbox: [], composer: ComposerState(mode: "readonly", reason: "View only on this device"))
        b = box(m)
        #expect(b.readOnly)
        #expect(b.reason == "View only on this device")
        #expect(b.chips.isEmpty && b.context == nil && b.links.isEmpty)
    }

    @Test func aDialogOpenAsksForTheAnswerNotAMessage() {
        let (m, _) = make(header(available: [], unavailable: ["prompt.submit": "request_pending"]),
                          composer: ComposerState(mode: "send", canSend: false, sendReason: "request_pending"), draft: "x")
        let b = box(m)
        #expect(b.asking)
        #expect(!b.editable)
        #expect(b.placeholder == "Answer the request above first")
        #expect(b.hint == nil)
        #expect(!b.control.enabled)
    }

    // MARK: - The send gate and Send anyway

    @Test func aBlockedSendSaysWhyWithOpenTerminalAndSendAnyway() async {
        let (m, s) = make(header(available: [], unavailable: ["prompt.submit": "draft_present"], overridable: ["prompt.submit"]),
                          composer: ComposerState(mode: "send", canSend: false, sendReason: "draft_present"), draft: "fix it")
        let b = box(m)
        #expect(!b.control.enabled)
        #expect(b.hint?.text == "Agent's input box in the terminal has text you haven't sent")
        #expect(b.hint?.terminal == true)
        #expect(b.hint?.acts.map(\.act) == ["open-terminal", "anyway"])
        m.act("anyway")
        #expect(box(m).anywayQuestion == "Yahui can't check Agent's screen, so the text is typed as is, added to what is already in the terminal's input box.")
        await m.act("anyway-go")?.value
        #expect(box(m).confirm == nil)
        #expect(s.calls == ["send:fix it:true"])
    }

    @Test func sendAnywayWithAnEmptyDraftAsksNothing() {
        let (m, _) = make(header(available: [], unavailable: ["prompt.submit": "menu_open"], overridable: ["prompt.submit"]),
                          composer: ComposerState(mode: "send", canSend: false, sendReason: "menu_open"))
        m.act("anyway")
        #expect(box(m).confirm == nil)
    }

    @Test func anotherDevicesUnknownWriteOffersUnblock() async {
        let (m, s) = make(header(available: [], unavailable: ["prompt.submit": "outcome_unknown"], gate: "g1"),
                          composer: ComposerState(mode: "send", canSend: false, sendReason: "outcome_unknown"))
        #expect(box(m).hint?.acts.map(\.act) == ["resolve-gate"])
        await m.act("resolve-gate")?.value
        #expect(s.calls == ["resolve:g1"])
    }

    @Test func checkSessionIsOffWithItsReasonOrSaysWhatTheCheckFound() async {
        let (m, s) = make(header(available: ["agent.verify_session"], unavailable: ["prompt.submit": "session_unclear"]),
                          composer: ComposerState(mode: "send", canSend: false, sendReason: "session_unclear"))
        #expect(box(m).hint?.acts.first == ComposerBox.Status.Act(act: "verify-session", label: "Check session", enabled: true))
        await m.act("verify-session")?.value
        #expect(s.calls == ["verify"])
        #expect(box(m).hint?.note == "Agent didn't show which session it's in. Look at the terminal: the command may be in its input box")
        m.update(header: header(available: [], unavailable: ["prompt.submit": "session_unclear", "agent.verify_session": "agent_busy"]),
                 outbox: [], composer: ComposerState(mode: "send", canSend: false, sendReason: "session_unclear"))
        let off = box(m).hint
        #expect(off?.acts.first?.on == false)
        #expect(off?.note == "Can't do this while Agent is working")
    }

    // MARK: - Its own send

    @Test func itsOwnSendLocksTheTextThenClearsItWhenDelivered() async {
        let (m, s) = make(header(), draft: "hello")
        let t = m.send(force: false)
        let sending = box(m)
        #expect(sending.locked && !sending.fieldEditable)
        #expect(sending.control == ComposerBox.Control(look: .sending, enabled: false, label: "Sending"))
        await t?.value
        let done = box(m)
        #expect(!done.locked)
        #expect(done.text == "")
        #expect(s.calls == ["send:hello:false"])
    }

    @Test func aRefusedSendKeepsTheTextAndSaysNotSentWithItsActions() async {
        let (m, s) = make(header(), draft: "hello")
        s.sendReceipt = SendReceipt(receipt: "refused", reason: "menu_open", commandId: "c9", overridable: true)
        await m.send(force: false)?.value
        let b = box(m)
        #expect(b.text == "hello" && b.fieldEditable)
        #expect(b.status?.bad == true)
        #expect(b.status?.head == "Not sent")
        #expect(b.status?.words == "A menu is open in Agent's terminal")
        #expect(b.status?.acts.map(\.act) == ["open-terminal", "anyway", "dismiss-receipt"])
        #expect(s.calls == ["send:hello:false", "dismiss:c9"])
        m.act("dismiss-receipt")
        #expect(box(m).status == nil)
    }

    @Test func aRefusalForAnUnsupportedVersionSaysSoWithItsDetails() async {
        let (m, s) = make(header(), draft: "hello")
        s.sendReceipt = SendReceipt(receipt: "refused", reason: "screen_unknown", commandId: nil,
                                    diagnosis: ScreenDiagnosisValue(screenShape: "box:3", agentVersion: "1.2.0"))
        await m.send(force: false)?.value
        let b = box(m)
        #expect(b.status?.words == "Yahui doesn't support Agent 1.2 yet")
        #expect(b.status?.details == ComposerBox.Status.Details(screenShape: "box:3", agentVersion: "1.2.0"))
    }

    @Test func anUnknownResultOffersCheckAndUnblockThenUnconfirmedOffersRetry() async {
        let (m, s) = make(header(), draft: "hello")
        s.sendReceipt = SendReceipt(receipt: "unknown", commandId: "c3")
        let entry = OutboxEntryValue(commandId: "c3", kind: "prompt.submit", text: "hello", receipt: "unknown")
        let task = m.send(force: false)
        m.update(header: header(), outbox: [entry], composer: ComposerState(mode: "send", canSend: true))
        await task?.value
        var b = box(m)
        #expect(b.locked)
        #expect(b.status?.head == "Result unknown")
        #expect(b.status?.acts.map(\.act) == ["check", "resolve"])
        await m.act("check")?.value
        #expect(s.calls.last == "check:c3")
        var lost = entry; lost.unconfirmed = "source_lost"
        m.update(header: header(), outbox: [lost], composer: ComposerState(mode: "send", canSend: true))
        b = box(m)
        #expect(b.status?.head == "Couldn't confirm delivery")
        #expect(b.status?.words == "Agent may not have it")
        #expect(b.status?.acts.map(\.act) == ["retry", "dismiss"])
        await m.act("retry")?.value
        #expect(s.calls.last == "retry:c3")
        #expect(box(m).text == "" && !box(m).locked)
    }

    // MARK: - Model, effort, context, links

    private var catalog: ZeroKitCommandCatalog {
        ZeroKitCommandCatalog(settings: [
            .init(category: "model", switchKind: "command", scope: "default",
                  options: [.init(value: "model-a", label: "Model A"), .init(value: "model-b", label: "Model B", description: "Faster")]),
            .init(category: "effort", switchKind: "terminal", terminalCommand: "/effort"),
        ])
    }

    @Test func settingChipsFollowTheCapabilities() async {
        var h = header(available: ["prompt.submit", "setting.set"])
        h.infoSettings = [.init(category: "model", value: "model-a", label: "model-a"), .init(category: "effort", value: "high", label: "High")]
        let (m, s) = make(h)
        m.setCatalog(catalog)
        var b = box(m)
        #expect(b.chip("model")?.action == "menu")
        #expect(b.chip("model")?.label == "Model A")
        #expect(b.chip("model")?.note == "Also becomes the default for new sessions")
        #expect(b.choice("model") == .options([.init(value: "model-a", label: "Model A", detail: nil, checked: true),
                                               .init(value: "model-b", label: "Model B", detail: "Faster", checked: false)]))
        #expect(b.chip("effort")?.action == "terminal")
        #expect(b.chip("effort")?.command == "/effort")
        let t = m.setting("model", "model-b")
        #expect(box(m).capsule?.busy == true)
        await t?.value
        b = box(m)
        #expect(s.calls == ["set:model=model-b"])
        #expect(b.chip("model")?.unconfirmed == true)
        #expect(b.chip("model")?.label == "Model B")
        // Without `setting.set` the menu is not offered.
        var off = h; off.capabilities.available = ["prompt.submit"]
        m.update(header: off, outbox: [], composer: ComposerState(mode: "send", canSend: true))
        #expect(box(m).chip("model")?.action == "none")
    }

    @Test func aRefusedSettingMarksTheChipFailed() async {
        var h = header(available: ["prompt.submit", "setting.set"])
        h.infoSettings = [.init(category: "model", value: "model-a", label: "model-a")]
        let (m, s) = make(h)
        m.setCatalog(catalog)
        s.settingReceipt = "refused"
        await m.setting("model", "model-b")?.value
        #expect(box(m).capsule?.failed == true)
        #expect(box(m).chip("model")?.label == "Model A")
    }

    @Test func contextUsageAsTheRingAndThePopoversReading() {
        var h = header()
        h.usedTokens = 50_000; h.windowTokens = 200_000
        let (m, _) = make(h)
        var c = box(m).context
        #expect(c?.percent == 25)
        #expect(c?.label == "Context 50k / 200k · 25%")
        #expect(c?.top == ComposerBox.Context.Top(head: "25% used", amount: "50k / 200k"))
        #expect(c?.open == false)
        m.context(true)
        c = box(m).context
        #expect(c?.open == true)
        h.windowEstimated = true; h.usedTokens = 12_345
        m.update(header: h, outbox: [], composer: ComposerState(mode: "send", canSend: true))
        c = box(m).context
        #expect(c?.label == "Context 12k / ~200k · ~6% · window estimated")
        #expect(c?.top?.amount == "12.3k / ~200k")
    }

    @Test func webLinksOnly() {
        var h = header()
        h.links = [.init(url: "https://example.com/pr/1", label: "#1", kind: "pull_request"), .init(url: "file:///tmp/x", label: "x", kind: nil)]
        let (m, _) = make(h)
        #expect(box(m).links == [ComposerBox.Link(url: "https://example.com/pr/1", label: "#1", kind: "pull_request")])
    }

    // MARK: - The backends

    @Test func theZeroKitBackendRoutesEachBoxActionToTheModel() async {
        let (m, s) = make(header(available: ["prompt.submit", "setting.set"]))
        m.setCatalog(catalog)
        var opened: [String] = []
        m.onOpenLink = { opened.append($0) }
        let link = ChatComposerLink()
        link.backend = ZeroKitComposerBackend(model: m, pane: { ("machine-a", "p1") }, hidden: { false })
        m.onState = { [weak link] in link?.update($0) }
        link.input("hi")
        #expect(m.draft == "hi")
        link.context(true)
        #expect(m.contextOpen == false)  // no reading: no popover
        link.open("https://example.com")
        #expect(opened == ["https://example.com"])
        link.dropText("quoted", quote: true)
        #expect(m.draft == "hi\n\n> quoted")
        link.send()
        #expect(m.locked)
        while m.locked { await Task.yield() }
        #expect(s.calls == ["send:hi\n\n> quoted:false"])
        #expect(link.pane?.machineId == "machine-a")
        #expect(ComposerBox.decode(link.stateJSON ?? "")?.text == "")
    }

    @Test func theWebBackendCallsThePageAsBefore() {
        var calls: [String] = []
        let link = ChatComposerLink()
        link.backend = ChatWebComposerBackend(run: { calls.append($0) })
        link.input("a\"b")
        link.send()
        link.act("retry")
        link.setting("model", "m-1")
        link.picker("effort")
        link.context(true)
        link.task("t1")
        link.attach("photos")
        link.removeFile("f1")
        link.retryFile("f2")
        link.cancelQueued()
        link.focused()
        link.dropText("q", quote: true)
        #expect(calls == [
            "yahuiChat.composer.input(\(ChatWebController.js("a\"b")))",
            "yahuiChat.composer.send()",
            "yahuiChat.composer.act(\(ChatWebController.js("retry")))",
            "yahuiChat.composer.setting(\(ChatWebController.js("model")),\(ChatWebController.js("m-1")))",
            "yahuiChat.composer.picker(\(ChatWebController.js("effort")))",
            "yahuiChat.composer.context(true)",
            "yahuiChat.composer.task(\(ChatWebController.js("t1")))",
            "yahuiChat.composer.attach(\(ChatWebController.js("photos")))",
            "yahuiChat.composer.file(\(ChatWebController.js("remove")),\(ChatWebController.js("f1")))",
            "yahuiChat.composer.file(\(ChatWebController.js("retry")),\(ChatWebController.js("f2")))",
            "yahuiChat.composer.cancelQueued()",
            "yahuiChat.composer.focused()",
            "yahuiChat.composer.drop(\(ChatWebController.js("q")),true)",
        ])
    }

    @Test func aZeroKitChatsBoxHasASourceOnceTheConversationSaysWhatItCanDo() async {
        let c = ZeroKitChatController(machineId: "machine-a", paneId: "p1", model: nil)
        c.applyPush(.composer(ComposerState(mode: "send", canSend: true)))
        for _ in 0..<200 where c.composerLink.stateJSON == nil { await Task.yield() }
        let b = ComposerBox.decode(c.composerLink.stateJSON ?? "")
        #expect(b?.mode == "send")
        #expect(b?.fieldEditable == true)
    }
}
