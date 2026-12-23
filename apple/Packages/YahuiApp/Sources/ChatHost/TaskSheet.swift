#if os(iOS)
import AppState
import DesignSystem
import SharedUI
import SwiftUI

/// The message box's tasks sheet (its tasks button): every task of the conversation, in sections that open
/// and close on their own: Running (open), Waiting on Background Work (open, only while it has a row) and
/// Finished (closed; the latest first, a page at a time with Load more). A task is drawn under the row the page
/// nests it beneath, indented, in that row's section (`ComposerBox.Tasks.sections`). Each row has its kind's
/// mark, its name, and its kind, state and time under it. A sub-agent's row pushes its conversation inside
/// this sheet (the native back returns to the list); a command's or a shell's row only says what it is. No row
/// offers to stop a task. Where the row says so, ↑ closes the sheet and shows the call that launched the task in
/// the conversation, and ✕ dismisses a finished one; Dismiss Completed under Finished (Dismiss All once every row
/// has finished) takes every finished one, open or closed, and leaves the bar to the title. The sheet closes when
/// such an action leaves no row. The sheet's own glass shows through the list.
struct TaskSheet: View {
    let app: AppModel
    let model: ComposerBoxModel
    let link: ChatComposerLink
    @State private var path: [String] = []
    @State private var detent: PresentationDetent = .medium
    @State private var runningOpen = true
    @State private var waitingOpen = true
    @State private var finishedOpen = false
    @State private var finishedShown = ComposerBox.Tasks.pageSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sheets: SubagentSheets { SubagentSheets.shared }
    private var tasks: ComposerBox.Tasks { model.box.tasks ?? .empty }

    var body: some View {
        let stack = sheets.stack
        NavigationStack(path: $path) {
            list
                .navigationTitle(L10n.t("tasks.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }.accessibilityIdentifier("taskSheet.close")
                    }
                }
                .navigationDestination(for: String.self) { id in
                    if let e = stack.first(where: { $0.conversationId == id }) {
                        SubagentLevel(model: app, entry: e) { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("taskSheet")
        .touchSheet(swipe: .closes) { dismiss() }
        // What a link in a sub-agent's chat opens: over this sheet, or this sheet closes first.
        .modifier(ChatSheetFiles(model: app) { dismiss() })
        // A sub-agent row asks the page, which asks the app to show it (`SubagentSheets`): pushed here.
        .onChange(of: stack.map(\.conversationId)) { _, ids in
            path = ids
            if !ids.isEmpty { detent = .large }
        }
        // The back button popped a level: the store follows (its watch ends).
        .onChange(of: path) { _, p in sheets.trim(to: p) }
        .onAppear { sheets.inTasks = true }
        .onDisappear {
            sheets.closeAll()
            sheets.inTasks = false
        }
    }

    private var list: some View {
        let sections = tasks.sections
        let running = sections.running
        let waiting = sections.waiting
        let finished = sections.finished(shown: finishedShown)
        let finishedCount = sections.finishedCount
        return List {
            if !running.isEmpty {
                Section {
                    if runningOpen { ForEach(running) { row($0) } }
                } header: {
                    header(L10n.t("tasks.running"), count: running.count, open: $runningOpen, id: "taskSheet.running")
                }
            }
            if !waiting.isEmpty {
                Section {
                    if waitingOpen { ForEach(waiting) { row($0) } }
                } header: {
                    header(L10n.t("tasks.waiting"), count: waiting.count, open: $waitingOpen, id: "taskSheet.waiting")
                }
            }
            if finishedCount > 0 {
                Section {
                    if finishedOpen {
                        ForEach(finished.rows) { row($0) }
                    }
                } header: {
                    header(L10n.t("tasks.finished"), count: finishedCount, open: $finishedOpen, id: "taskSheet.finished")
                } footer: {
                    let more = finishedOpen && finished.more
                    if more || tasks.dismissFinished != nil {
                        HStack(spacing: 12) {
                            if more {
                                Button(L10n.t("tasks.more")) { finishedShown += ComposerBox.Tasks.pageSize }
                                    .accessibilityIdentifier("taskSheet.more")
                            }
                            if let d = tasks.dismissFinished {
                                Button(L10n.t(d == .all ? "tasks.dismissAll" : "tasks.dismissCompleted")) {
                                    link.dismissFinishedTasks()
                                    // Nothing is left to show.
                                    if d == .all { dismiss() }
                                }
                                    .accessibilityIdentifier("taskSheet.dismissFinished")
                            }
                        }
                        .buttonStyle(.glass)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    /// "Running 6 ⌄": the section's name and count; a tap opens or closes it. A tap gesture, not a Button: a
    /// Button in a section header of this sheet's list got no tap (iOS 26.3).
    private func header(_ title: String, count: Int, open: Binding<Bool>, id: String) -> some View {
        let toggle = {
            withAnimation(reduceMotion ? nil : .default) { open.wrappedValue.toggle() }
        }
        return HStack(spacing: 6) {
            Text(title)
            Text(verbatim: "\(count)").monospacedDigit()
            Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                .font(.footnote.weight(.semibold))
                .accessibilityHidden(true)
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
        .accessibilityValue(open.wrappedValue ? "expanded" : "collapsed")
        .accessibilityIdentifier(id)
    }

    /// One level of nesting: the mark's width and its gap, so a row beneath sets its mark under its parent's name.
    private static let nest: CGFloat = 34

    /// A row, indented by how many levels beneath a top-level row it is drawn.
    private func row(_ p: ComposerBox.Tasks.Placed) -> some View {
        label(p.row)
            #if DEBUG
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { TaskSheetGeometry.rows[p.row.id] = $0 }
            #endif
            .padding(.leading, CGFloat(p.depth) * Self.nest)
    }

    /// The row's label, then its ↑ and ✕ where it offers them; each its own finger-sized target.
    private func label(_ r: ComposerBox.Tasks.Row) -> some View {
        HStack(spacing: 0) {
            if r.opensConversation {
                Button { link.task(r.id) } label: { TaskRowLabel(row: r, opens: true) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("taskSheet.row.\(r.id)")
            } else {
                TaskRowLabel(row: r, opens: false)
                    .accessibilityIdentifier("taskSheet.row.\(r.id)")
            }
            if r.jumps {
                rowAction("arrow.up", label: L10n.t("tasks.jump", r.name), id: "taskSheet.jump.\(r.id)") {
                    link.jumpToTask(r.id)
                    dismiss()
                }
            }
            if r.dismissable {
                rowAction("xmark", label: L10n.t("tasks.dismiss", r.name), id: "taskSheet.dismiss.\(r.id)") {
                    link.dismissTask(r.id)
                    if tasks.rows.count == 1 { dismiss() }
                }
            }
        }
    }

    private func rowAction(_ symbol: String, label: String, id: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                // Grey, as the row's detail: the hierarchical style would follow the button's tint.
                .foregroundStyle(Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// A task: its kind's mark, its name, and its kind, state and time under it; a chevron where it opens a
/// conversation. A running one's time is counted as it runs; no other group's is.
private struct TaskRowLabel: View {
    let row: ComposerBox.Tasks.Row
    let opens: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: row.symbol)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(row.name).lineLimit(4).truncationMode(.middle)
                    if opens {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                detail
                    .font(.subheadline)
                    .foregroundStyle(row.state == "failed" ? Color.red : Color.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(opens ? .isButton : [])
    }

    @ViewBuilder private var detail: some View {
        if row.runningSince == nil {
            Text(row.detail(now: Date()))
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in Text(row.detail(now: ctx.date)).monospacedDigit() }
        }
    }
}
#endif
