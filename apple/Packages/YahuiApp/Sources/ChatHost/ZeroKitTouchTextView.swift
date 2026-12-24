#if os(iOS)
import UIKit
import ZeroKitCore
import ZeroKitIOS

/// A place in the conversation's text for the system's text interaction.
final class ZeroKitTouchTextPosition: UITextPosition {
    let location: ZeroKitTextLocation

    init(_ location: ZeroKitTextLocation) {
        self.location = location
    }

    override var description: String { location.description }
}

final class ZeroKitTouchTextRange: UITextRange {
    let from: ZeroKitTouchTextPosition
    let to: ZeroKitTouchTextPosition

    init(_ from: ZeroKitTouchTextPosition, _ to: ZeroKitTouchTextPosition) {
        self.from = from
        self.to = to
    }

    override var start: UITextPosition { from }
    override var end: UITextPosition { to }
    override var isEmpty: Bool { from.location == to.location }
}

final class ZeroKitTouchSelectionRect: UITextSelectionRect {
    private let r: ZeroKitTextRangeRect
    private let shift: CGFloat

    init(_ r: ZeroKitTextRangeRect, shift: CGFloat) {
        self.r = r
        self.shift = shift
    }

    override var rect: CGRect { r.rect.offsetBy(dx: 0, dy: shift) }
    override var writingDirection: NSWritingDirection { .leftToRight }
    override var containsStart: Bool { r.containsStart }
    override var containsEnd: Bool { r.containsEnd }
    override var isVertical: Bool { false }
}

/// The system's highlight of the selection, replaced by nothing: the canvas draws the highlight with the text. The
/// rects the system gives it are those of the range it shows, which while a handle is dragged is ahead of
/// `selectedTextRange` (the system sets that only once the finger lifts): they go to the text view
/// (`systemShows`), whose selection the canvas draws.
final class ZeroKitTouchNoHighlightView: UIView, UITextSelectionHighlightView {
    weak var text: ZeroKitTouchTextView?
    var selectionRects: [UITextSelectionRect] = [] {
        didSet { text?.systemShows(selectionRects) }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The conversation's text for the system's text interaction, which selects it by touch (the long press, the double
/// tap, the handles, the loupe and the edit menu): a view that draws nothing, in the conversation's scroll view and as
/// large as its content, so its coordinates are the content's and what the system draws in it scrolls with the
/// content. Its text, order and geometry are the controller's (`ZeroKitChatController+TextRanges`); its selection is
/// the controller's touch selection, which the canvas highlights (the system's highlight is replaced by nothing, its
/// handles, loupe and menu stay) and copy reads. It is read-only: it takes no text, and as first responder (which the
/// edit menu needs) it shows no keyboard. Losing first responder (the message box taking it, a tap that puts the
/// keyboard away) selects nothing.
final class ZeroKitTouchTextView: UIView, UITextInput, UITextInteractionDelegate {
    weak var chat: ZeroKitChatController? {
        didSet {
            guard oldValue !== chat else { return }
            oldValue?.clearTouchSelection()
            seenGeneration = chat?.touchSelectionGeneration ?? 0
            lastRects = []
            showsOwnRange = false
        }
    }
    /// The canvas, whose last scene's hit regions are the controls.
    weak var canvas: ZeroKitIOSCanvasView?
    /// The chat's touch handling, which knows the finger that came down last.
    weak var touches: ZeroKitTouchChatAdapter?
    weak var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?

    private let interaction = UITextInteraction(for: .nonEditable)
    /// The system's display of the selection that the text interaction added (nil: none found).
    private(set) weak var display: UITextSelectionDisplayInteraction?
    /// Stands in for the keyboard while this view is first responder.
    private let noKeyboard = UIView(frame: .zero)
    /// The controller's selection change last seen, and the selection's rects as the system last had them.
    private var seenGeneration = 0
    private var lastRects: [ZeroKitTextRangeRect] = []
    private var lastShift: CGFloat = 0
    #if DEBUG
    /// The text the last copy put on the pasteboard, and the lifts of the last finger seen (the UI tests' reading).
    var lastCopied: String?
    private(set) var liftsSeen = 0
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = false
        interaction.textInput = self
        interaction.delegate = self
        addInteraction(interaction)
        // A long press on a link or an image: its menu (`ZeroKitTouchMenus`); elsewhere it selects.
        addInteraction(UIContextMenuInteraction(delegate: self))
        takeOverDisplay()
    }

    /// Replaces the highlight of the system's display of the selection, once the text interaction has added it.
    private func takeOverDisplay() {
        guard display == nil, let found = interactions.lazy.compactMap({ $0 as? UITextSelectionDisplayInteraction }).first else { return }
        let highlight = ZeroKitTouchNoHighlightView(frame: .zero)
        highlight.text = self
        found.highlightView = highlight
        display = found
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeOverDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The rows are drawn at `lastDrawnScrollOffset`: a point of this view (the content's) is that much lower than the
    /// canvas's point.
    var shift: CGFloat { CGFloat(chat?.lastDrawnScrollOffset ?? 0) }

    func canvasPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: p.y - shift) }

    private func pos(_ l: ZeroKitTextLocation?) -> ZeroKitTouchTextPosition? { l.map(ZeroKitTouchTextPosition.init) }

    private func loc(_ p: UITextPosition) -> ZeroKitTextLocation? { (p as? ZeroKitTouchTextPosition)?.location }

    var hasSelection: Bool { chat?.touchSelection != nil }

    /// After each frame: a selection the controller changed (cleared, or its text changed) and geometry that moved
    /// (content shifted above it, its rows drawn or no longer drawn) are given to the system, which asks again.
    func controllerDidDraw() {
        guard let chat else { return }
        if chat.touchSelectionGeneration != seenGeneration {
            seenGeneration = chat.touchSelectionGeneration
            showsOwnRange = false
            inputDelegate?.selectionWillChange(self)
            inputDelegate?.selectionDidChange(self)
            if chat.touchSelection == nil && isFirstResponder { _ = resignFirstResponder() }
            invalidateSelectionGeometry()
            return
        }
        guard let sel = chat.touchSelection else { return }
        let rects = chat.textRects(from: sel.start, to: sel.end)
        if rects != lastRects || shift != lastShift { invalidateSelectionGeometry() }
    }

    private func invalidateSelectionGeometry() {
        if let sel = chat?.touchSelection, let chat {
            lastRects = chat.textRects(from: sel.start, to: sel.end)
        } else {
            lastRects = []
        }
        lastShift = shift
        if let display { display.setNeedsSelectionUpdate() } else { inputDelegate?.selectionDidChange(self) }
    }

    // MARK: Responder

    /// Where the last finger came down, in this view's points: the pans of the zones' scroll views in it begin only
    /// for a finger that came down inside them.
    private(set) var touchDown: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let t = touches.first { touchDown = t.location(in: self) }
        super.touchesBegan(touches, with: event)
    }

    override var canBecomeFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        takeOverDisplay()
        return became
    }
    override var inputView: UIView? { noKeyboard }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, hasSelection {
            inputDelegate?.selectionWillChange(self)
            chat?.clearTouchSelection()
            seenGeneration = chat?.touchSelectionGeneration ?? 0
            showsOwnRange = false
            inputDelegate?.selectionDidChange(self)
            invalidateSelectionGeometry()
        }
        return resigned
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)): return hasSelection
        case #selector(cut(_:)), #selector(paste(_:)), #selector(delete(_:)), #selector(selectAll(_:)): return false
        default: return super.canPerformAction(action, withSender: sender)
        }
    }

    /// The selection's edit menu, built through the responder chain: the chat's copy items after Copy
    /// (`ZeroKitTouchMenus`).
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        addCopyItems(to: builder)
    }

    /// Copies as the Mac copies the same range. ⌘C on a hardware keyboard arrives with its key command as the
    /// sender and is the copy shortcut, which alternates the format on the same selection (`copyReadOnlySelection`);
    /// the edit menu's Copy copies in the setting's format.
    override func copy(_ sender: Any?) {
        guard let chat else { return }
        chat.resolveTouchSelection()
        if sender is UIKeyCommand {
            _ = chat.copyReadOnlySelection()
        } else {
            _ = chat.copySelection(markdown: chat.copiesMarkdown)
        }
        #if DEBUG
        lastCopied = UIPasteboard.general.string
        #endif
    }

    // MARK: UITextInteractionDelegate

    /// A held finger (the long press, a handle's drag) is the system's, except on a link or an image while nothing is
    /// selected (its long press shows its menu). A lifted finger (a tap) is the chat's (`ZeroKitTouchChatAdapter`:
    /// controls act, the keyboard goes) while nothing is selected, and on a control that acts on a tap (a link, a
    /// button) also while text is selected; elsewhere it is the system's, which ends the selection.
    func interactionShouldBegin(_ interaction: UITextInteraction, at point: CGPoint) -> Bool {
        guard touches?.fingerLifted == true else { return hasSelection || menuTarget(at: point) == nil }
        guard hasSelection else { return false }
        guard let hit = canvas?.lastScene?.hitTest(pointPt: canvasPoint(point)) else { return true }
        return !ZeroKitTouchTargets.acts(hit.role)
    }

    func interactionWillBegin(_ interaction: UITextInteraction) {
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    /// The last finger on the chat lifted or was cancelled (a handle's drag ended): once the system's gestures have
    /// handled it, the canvas draws the range the system set, not one it showed while the finger moved
    /// (`systemShows`) and then did not set.
    func fingersLifted() {
        #if DEBUG
        liftsSeen += 1
        #endif
        DispatchQueue.main.async { [weak self] in self?.settleShownRange() }
    }

    private func settleShownRange() {
        guard showsOwnRange, let chat else { return }
        showsOwnRange = false
        inputDelegate?.selectionWillChange(self)
        if let r = systemRange { chat.setTouchSelection(from: r.from, to: r.to) } else { chat.clearTouchSelection() }
        seenGeneration = chat.touchSelectionGeneration
        inputDelegate?.selectionDidChange(self)
        invalidateSelectionGeometry()
    }

    // MARK: UITextInput: the selection

    var selectedTextRange: UITextRange? {
        get {
            guard let sel = chat?.touchSelection else { return nil }
            return ZeroKitTouchTextRange(ZeroKitTouchTextPosition(sel.start), ZeroKitTouchTextPosition(sel.end))
        }
        set {
            takeOverDisplay()
            guard let chat else { return }
            if let r = newValue as? ZeroKitTouchTextRange, !r.isEmpty {
                chat.setTouchSelection(from: r.from.location, to: r.to.location)
            } else {
                chat.clearTouchSelection()
            }
            seenGeneration = chat.touchSelectionGeneration
            showsOwnRange = false
            if let sel = chat.touchSelection { lastRects = chat.textRects(from: sel.start, to: sel.end) } else { lastRects = [] }
            lastShift = shift
            // Nothing selected (the system's tap ended the selection): first responder goes, once the gesture is over.
            if chat.touchSelection == nil, isFirstResponder {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.chat?.touchSelection == nil, self.isFirstResponder else { return }
                    _ = self.resignFirstResponder()
                }
            }
        }
    }

    /// The ranges the system last asked the rects of (`selectionRects(for:)`), with those rects.
    private var asked: [(from: ZeroKitTextLocation, to: ZeroKitTextLocation, rects: [CGRect])] = []
    /// The selection is one the system showed (`systemShows`), not one it set; the range it had before (nil: none).
    private var showsOwnRange = false
    private var systemRange: (from: ZeroKitTextLocation, to: ZeroKitTextLocation)?

    /// The system shows the selection over `rects` (given to its highlight, as copies of the rects of a range it asked
    /// for). The range they are the rects of, when it is other than the selection (as while a handle is dragged),
    /// becomes the selection, so the canvas draws the highlight where the handles are, frame by frame. The system is
    /// not told of it: it is the system's own range.
    func systemShows(_ rects: [UITextSelectionRect]) {
        let shown = rects.map(\.rect)
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.maxX - b.maxX) < 0.5 && abs(a.maxY - b.maxY) < 0.5
        }
        guard let chat, let first = shown.first, let last = shown.last,
              let r = asked.last(where: { near($0.rects[0], first) && near($0.rects[$0.rects.count - 1], last) }) else { return }
        let lo = chat.compareText(r.from, r.to) == .orderedDescending ? r.to : r.from
        let hi = lo == r.from ? r.to : r.from
        guard lo != hi, chat.touchSelection.map({ $0.start != lo || $0.end != hi }) ?? true else { return }
        if !showsOwnRange {
            systemRange = chat.touchSelection.map { ($0.start, $0.end) }
            showsOwnRange = true
        }
        chat.setTouchSelection(from: lo, to: hi)
        seenGeneration = chat.touchSelectionGeneration
        if let sel = chat.touchSelection { lastRects = chat.textRects(from: sel.start, to: sel.end) } else { lastRects = [] }
        lastShift = shift
    }

    var markedTextRange: UITextRange? { nil }
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {}
    func unmarkText() {}

    // MARK: UITextInput: the text

    var isEditable: Bool { false }
    var hasText: Bool { chat?.textStart != nil }
    func insertText(_ text: String) {}
    func deleteBackward() {}
    func replace(_ range: UITextRange, withText text: String) {}

    func text(in range: UITextRange) -> String? {
        guard let chat, let a = loc(range.start), let b = loc(range.end) else { return nil }
        return chat.documentText(from: a, to: b)
    }

    /// With no text, both ends are a place in no row.
    var beginningOfDocument: UITextPosition {
        ZeroKitTouchTextPosition(chat?.textStart ?? ZeroKitTextLocation(row: "", offset: 0))
    }

    var endOfDocument: UITextPosition {
        ZeroKitTouchTextPosition(chat?.textEnd ?? ZeroKitTextLocation(row: "", offset: 0))
    }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let a = fromPosition as? ZeroKitTouchTextPosition, let b = toPosition as? ZeroKitTouchTextPosition else { return nil }
        return chat?.compareText(a.location, b.location) == .orderedDescending ? ZeroKitTouchTextRange(b, a) : ZeroKitTouchTextRange(a, b)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let chat, let l = loc(position) else { return nil }
        return pos(chat.textLocation(l, movedBy: offset))
    }

    /// Left and right by characters; up and down by drawn lines (nil where no line is drawn).
    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left: return self.position(from: position, offset: -offset)
        case .right: return self.position(from: position, offset: offset)
        case .up, .down:
            let caret = caretRect(for: position)
            guard !caret.isNull else { return nil }
            let dy = caret.height * CGFloat(offset) * (direction == .up ? -1 : 1)
            return closestPosition(to: CGPoint(x: caret.midX, y: caret.midY + dy))
        @unknown default: return nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let chat, let a = loc(position), let b = loc(other) else { return .orderedSame }
        return chat.compareText(a, b)
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        guard let chat, let a = loc(from), let b = loc(toPosition) else { return 0 }
        return chat.textDistance(from: a, to: b)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let other = self.position(from: position, in: direction, offset: 1) else { return nil }
        return textRange(from: position, to: other)
    }

    /// The text is laid out left to right.
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    // MARK: UITextInput: geometry (this view's points: the content's)

    var textInputView: UIView { self }

    func firstRect(for range: UITextRange) -> CGRect {
        guard let chat, let a = loc(range.start), let b = loc(range.end), let first = chat.textRects(from: a, to: b).first else { return .null }
        return first.rect.offsetBy(dx: 0, dy: shift)
    }

    func caretRect(for position: UITextPosition) -> CGRect {
        guard let chat, let l = loc(position), let r = chat.caretRect(at: l) else { return .null }
        return r.offsetBy(dx: 0, dy: shift)
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let chat, let a = loc(range.start), let b = loc(range.end) else { return [] }
        let s = shift
        let rects = chat.textRects(from: a, to: b).map { ZeroKitTouchSelectionRect($0, shift: s) }
        if !rects.isEmpty {
            asked.append((a, b, rects.map(\.rect)))
            if asked.count > 8 { asked.removeFirst(asked.count - 8) }
        }
        return rects
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
        pos(chat?.textLocation(atViewPoint: canvasPoint(point)))
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        guard let p = closestPosition(to: point) else { return nil }
        if compare(p, to: range.start) == .orderedAscending { return range.start }
        if compare(p, to: range.end) == .orderedDescending { return range.end }
        return p
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
        guard let p = closestPosition(to: point) else { return nil }
        if let next = position(from: p, offset: 1) { return textRange(from: p, to: next) }
        return textRange(from: p, to: p)
    }

    #if DEBUG
    /// The end of the highlight as the canvas draws it now (the selection's last rect: its right edge, its middle),
    /// window points; nil: none drawn.
    var highlightEnd: CGPoint? {
        guard let chat, let sel = chat.touchSelection, let last = chat.textRects(from: sel.start, to: sel.end).last else { return nil }
        let w = convert(last.rect.offsetBy(dx: 0, dy: shift), to: nil)
        return CGPoint(x: w.maxX, y: w.midY)
    }

    /// The system's selection handles: direction and frame (window points).
    var handleFrames: [(dir: UInt, frame: CGRect)] {
        (display?.handleViews ?? []).filter { !$0.isHidden && $0.alpha > 0 && $0.window != nil }
            .map { ($0.direction.rawValue, $0.convert($0.bounds, to: nil)) }
    }

    /// The UI tests' reading: the selection, first responder, whether the system's highlight was replaced, the last
    /// copied text (base64), the selection's rects, the system's handles, the lifts seen and the
    /// first drawn line of each row (window points).
    var debugState: String {
        func f(_ r: CGRect) -> String {
            let w = convert(r.offsetBy(dx: 0, dy: shift), to: nil)
            return String(format: "%.1f,%.1f,%.1f,%.1f", w.minX, w.minY, w.width, w.height)
        }
        guard let chat else { return "sel=none" }
        var firstLines: [String] = []
        var seen = Set<String>()
        for line in chat.textSelection.lines where !seen.contains(line.blockID) {
            seen.insert(line.blockID)
            firstLines.append("\(line.blockID)@\(f(line.rectPt))")
        }
        let sel = chat.touchSelection
        let rects = sel.map { chat.textRects(from: $0.start, to: $0.end).map { f($0.rect) } } ?? []
        let copied = Data((lastCopied ?? "").utf8).base64EncodedString()
        let handles = handleFrames.map { String(format: "%.1f,%.1f,%.1f,%.1f", $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height) }
        return "sel=\(sel.map { "\($0.start)-\($0.end)" } ?? "none") fr=\(isFirstResponder ? 1 : 0) hl=\(display == nil ? 0 : 1) "
            + "copied=\(copied.isEmpty ? "-" : copied) selRects=\(rects.isEmpty ? "-" : rects.joined(separator: ";")) "
            + "handles=\(handles.isEmpty ? "-" : handles.joined(separator: ";")) lifts=\(liftsSeen) fl=\(firstLines.joined(separator: ";"))"
    }
    #endif
}
#endif
