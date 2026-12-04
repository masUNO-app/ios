import SwiftUI

/// Activities under a small heading per kind, "Sports" then "Esports", in the interest pickers
/// and the map filter. With only one kind (a sports-only catalog) there's no heading.
struct ActivitySections<Content: View>: View {
    @Environment(GameStore.self) private var store
    var activities: [Activity]
    var spacing: CGFloat = 14
    @ViewBuilder var content: ([Activity]) -> Content

    var body: some View {
        let groups = store.grouped(activities)
        if groups.count > 1 {
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: group.kind.name)
                            .font(.rounded(.footnote, .bold))
                            .foregroundStyle(Theme.muted)
                            .accessibilityAddTraits(.isHeader)
                        content(group.activities)
                    }
                }
            }
        } else {
            content(activities)
        }
    }
}
