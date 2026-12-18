import AppState
import SwiftUI

/// A `RuntimeLabel` drawn: one line, its pieces side by side, each on one line cut at its end. The runtime
/// is laid out at its full width (`fixedSize`), so it never wraps or truncates; the machine's name has the
/// lowest layout priority and gives way first. `stacked` (the iPad sidebar's machine headers): the machine's
/// name on its line, cut at its end, and the runtime as a smaller second line.
public struct RuntimeLabelText: View {
    let label: RuntimeLabel
    let stacked: Bool

    public init(_ label: RuntimeLabel, stacked: Bool = false) {
        self.label = label
        self.stacked = stacked
    }

    public var body: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: label.machine).lineLimit(1).truncationMode(.tail)
                    if let runtime = label.runtime {
                        Text(verbatim: runtime).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    ForEach(Array(label.pieces.enumerated()), id: \.offset) { _, p in
                        Text(verbatim: p.text).lineLimit(1).truncationMode(.tail)
                            .fixedSize(horizontal: p.fit == .whole, vertical: false)
                            .layoutPriority(Double(p.fit.rawValue))
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label.text))
        .accessibilityAddTraits(.isStaticText)
    }
}
