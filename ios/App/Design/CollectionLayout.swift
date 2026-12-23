import SwiftUI

/// One consistent, labelled layout switch; preferences are owned by each collection.
struct CollectionLayoutToggle: View {
    @Binding var grid: Bool
    let collection: String
    /// A 36 pt circle for sort rows; the tap target stays 44 pt.
    var small = false
    /// Home uses a horizontal card shelf; other collections keep their existing grid label.
    var gridName = "grid"
    var body: some View {
        StudioLayoutSwitch(grid: $grid, identifier: collection + "-layout", gridTitle: gridName.capitalized)
    }
}

/// Use the same lazy container in both modes so row identity and loaded metadata survive.
struct CollectionLayout<Content: View>: View {
    let grid: Bool
    var spacing: CGFloat = 12
    /// Grid columns: two wide cards, or three for poster grids.
    var columns = 2
    let content: Content
    init(grid: Bool, spacing: CGFloat = 12, columns: Int = 2, @ViewBuilder content: () -> Content) {
        self.grid = grid; self.spacing = spacing; self.columns = max(1, columns); self.content = content()
    }
    var body: some View {
        LazyVGrid(columns: grid ? Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columns) : [GridItem(.flexible(), alignment: .top)], alignment: .leading, spacing: spacing) { content }
    }
}

/// A Done action belongs to the stack that presented the page, including nested sheets.
struct DiaryBackAction: Sendable {
    let perform: @MainActor @Sendable () -> Bool
}
private struct DiaryBackKey: EnvironmentKey {
    static let defaultValue: DiaryBackAction? = nil
}
extension EnvironmentValues {
    var diaryBack: DiaryBackAction? {
        get { self[DiaryBackKey.self] }
        set { self[DiaryBackKey.self] = newValue }
    }
}
