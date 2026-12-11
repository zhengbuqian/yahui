import AppState
import Foundation
import DesignSystem
import Testing
@testable import SharedUI

/// Row density (Settings › Appearance › Sidebar) → how Home rows and the inspector's rows are drawn.
@Suite struct RowMetricsTests {
    @Test func compactIsOneLineInAPlainList() {
        let m = RowDensity.compact.metrics
        #expect(!m.cards && !m.twoLines && m.rowInset == nil)
        #expect(m.inspectorRow == 32)
    }

    @Test func standardIsTwoLinesInAPlainListWithTighterInsets() {
        let m = RowDensity.standard.metrics
        #expect(!m.cards && m.twoLines && m.rowInset == 4)
        #expect(m.inspectorRow == 38)
    }

    @Test func roomyIsTodaysCards() {
        let m = RowDensity.roomy.metrics
        #expect(m.cards && m.twoLines && m.rowInset == nil)
        #expect(m.inspectorRow == DesignTokens.Layout.touchRow)
        #expect(m.inspectorRow == 44)
    }

    @Test func inspectorRowsGrowWithEachStep() {
        let rows = RowDensity.allCases.map(\.metrics.inspectorRow)
        #expect(rows == rows.sorted() && Set(rows).count == 3)
    }

    /// Kept with the other appearance preferences; Standard until chosen, and a saved value a
    /// build does not know falls back to Standard.
    @MainActor @Test func persistsWithTheAppearancePreferences() {
        let storage = MemoryStorage()
        #expect(AppPreferences(storage: storage).rowDensity == .standard)
        AppPreferences(storage: storage).rowDensity = .compact
        #expect(AppPreferences(storage: storage).rowDensity == .compact)
        storage.set(Data(#"{"rowDensity":"huge","showHooks":true}"#.utf8), forKey: PreferenceKey.appearance)
        let p = AppPreferences(storage: storage)
        #expect(p.rowDensity == .standard && p.showHooks)
    }
}
