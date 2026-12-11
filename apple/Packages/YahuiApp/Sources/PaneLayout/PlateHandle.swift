#if os(iOS)
import AppState
import DesignSystem
import SwiftUI
import UIKit

/// A plate header by touch, in UIKit, behind the header's content (the
/// header's buttons take their own touches and never lift the plate): a
/// double tap maximizes or restores; a long press lifts the whole plate (a
/// snapshot of it at its place, its corners rounded) and nothing else; any
/// move after that, after any rest, carries the same lifted plate
/// (`UIDragInteraction`); a release without a move puts it back. By touch the
/// pane menu is the header's ••• alone. A pointer the system reports as a
/// mouse puts the header under the pointer's rules, without this view (its
/// context menu is the pane menu). A secondary click that still reaches this
/// view opens the menu here (`UIContextMenuInteraction`, the menu a `UIMenu`
/// of the pane menu's entries), offered only for the compact menu a pointer
/// gets: a finger's long press would get the rich menu beside the lifted
/// plate, and a move into that menu picks its items instead of carrying the
/// plate. Each drag
/// session gets a new item (`PlateLift`); what it carries is
/// lifted when the session begins (`TouchLift.began`), which holds this view
/// until the session ends: the system tells it the end even after a tab
/// sprang open and SwiftUI took the header away.
struct PlateHandle: UIViewRepresentable {
    let paneId: String
    let title: String
    let lift: PlateLift?
    let menu: @MainActor @Sendable () -> [[PaneMenuEntry]]
    let run: @MainActor @Sendable (PaneMenuAction) -> Void
    let maximize: @MainActor @Sendable () -> Void

    func makeUIView(context: Context) -> PlateHandleView {
        let v = PlateHandleView(frame: .zero)
        updateUIView(v, context: context)
        return v
    }

    func updateUIView(_ v: PlateHandleView, context: Context) {
        v.paneId = paneId
        v.title = title
        v.lift = lift
        v.menu = menu
        v.run = run
        v.maximize = maximize
    }
}

final class PlateHandleView: UIView, UIContextMenuInteractionDelegate, UIDragInteractionDelegate {
    var paneId = ""
    var title = ""
    var lift: PlateLift? {
        didSet { drag?.isEnabled = lift != nil }
    }
    var menu: (@MainActor @Sendable () -> [[PaneMenuEntry]])?
    var run: (@MainActor @Sendable (PaneMenuAction) -> Void)?
    var maximize: (@MainActor @Sendable () -> Void)?

    private var drag: UIDragInteraction?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        addInteraction(UIContextMenuInteraction(delegate: self))
        let drag = UIDragInteraction(delegate: self)
        drag.isEnabled = lift != nil
        addInteraction(drag)
        self.drag = drag
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func doubleTapped() { maximize?() }

    // MARK: The lifted plate

    /// The plate as it looks now, at its place in the window: a snapshot taken
    /// by the grid (`PlateGridAnchor.plateSnapshot`, which includes the chat
    /// page and the terminal's layer); nil when the grid does not know it.
    private func plate() -> (view: UIView, center: CGPoint, window: UIWindow)? {
        guard let window, let grid = TouchLift.shared.grid, let p = grid.plateSnapshot(paneId) else { return nil }
        let v = p.view
        v.isAccessibilityElement = true
        v.accessibilityIdentifier = "plate.lifted"
        v.accessibilityLabel = title
        return (v, CGPoint(x: p.rect.midX, y: p.rect.midY), window)
    }

    private func targetedPreview() -> UITargetedPreview? {
        guard let p = plate() else { return nil }
        return UITargetedPreview(view: p.view, parameters: TouchLift.outline(p.view.bounds.size),
                                 target: UIPreviewTarget(container: p.window, center: p.center))
    }

    // MARK: UIContextMenuInteractionDelegate

    /// The menu for a pointer only: the interaction reports the compact menu it is about to present for a
    /// pointer's secondary click, the rich one for a finger's long press. Nil keeps the interaction from beginning.
    /// Each ask is recorded with the appearance reported, for the checks.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        let appearance = interaction.menuAppearance
        DebugFrames.shared.event("pane menu \(paneId) \(appearance == .compact ? "compact" : appearance == .rich ? "rich" : "unknown")")
        guard appearance == .compact, let menu, let run else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            MainActor.assumeIsolated { PaneMenuUIKit.menu(menu(), run: run) }
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        targetedPreview()
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        targetedPreview()
    }

    // MARK: UIDragInteractionDelegate

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        guard let lift else { return [] }
        return [UIDragItem(itemProvider: lift.item(paneId))]
    }

    func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                         session: any UIDragSession) -> UITargetedDragPreview? {
        guard let p = plate() else { return nil }
        return UITargetedDragPreview(view: p.view, parameters: TouchLift.outline(p.view.bounds.size),
                                     target: UIDragPreviewTarget(container: p.window, center: p.center))
    }

    /// Recorded for the checks: the plate lifted.
    func dragInteraction(_ interaction: UIDragInteraction, willAnimateLiftWith animator: any UIDragAnimating,
                         session: any UIDragSession) {
        DebugFrames.shared.event("plate lifted \(paneId)")
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: any UIDragSession) {
        TouchLift.shared.began(session, from: self)
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession, didEndWith operation: UIDropOperation) {
        TouchLift.shared.sourceEnded(session)
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: any UIDragSession) -> Bool {
        true
    }

    /// A drag nothing took (let go over the status bar or beside the window, the app sent away): the plate shows
    /// at its place at once (`TouchLift.cancelled`).
    func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession, willEndWith operation: UIDropOperation) {
        if operation == .cancel || operation == .forbidden { TouchLift.shared.cancelled(session) }
    }

    /// Its preview fades where it was let go. UIKit asks only while this header is in the window; after a tab
    /// sprang open it fades the preview without asking.
    func dragInteraction(_ interaction: UIDragInteraction, previewForCancelling item: UIDragItem,
                         withDefault defaultPreview: UITargetedDragPreview) -> UITargetedDragPreview? {
        nil
    }
}
#endif
