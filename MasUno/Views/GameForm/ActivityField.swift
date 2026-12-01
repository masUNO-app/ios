import SwiftUI

/// Make a plan's Activity: a field you type into, with the matches in a list under it and the best
/// one filled in ahead of the cursor. Return takes that one. Sports and esports are one list, so
/// there are no tabs; with nothing typed it shows everything under Sports and Esports.
struct ActivityField: View {
    @Binding var selection: Activity
    /// What can be picked, in catalog order.
    var activities: [Activity]
    /// The same activities under their kinds, for the list before anything's typed.
    var groups: [ActivityGroup]

    @State private var query = ""
    @FocusState private var isFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var matches: [Activity] {
        ActivitySearch.matches(query, in: activities, name: \.name)
    }

    /// What Return picks: the best match, once something's typed.
    private var top: Activity? {
        query.trimmingCharacters(in: .whitespaces).isEmpty ? nil : matches.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field
            if isFocused { suggestions.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .animation(.snappy(duration: 0.2), value: isFocused)
        #if DEBUG
        .onAppear {
            // `-screen add-search`: the list open with "ma" typed.
            if UserDefaults.standard.string(forKey: "screen") == "add-search" {
                isFocused = true
                query = "ma"
            }
        }
        #endif
    }

    // MARK: Field

    private var field: some View {
        FieldBox("Activity", showsChevron: !isFocused, isFocused: isFocused) {
            HStack(spacing: 8) {
                Text(verbatim: (isFocused ? top : nil)?.emoji ?? selection.emoji)
                    .accessibilityHidden(true)
                ZStack(alignment: .leading) {
                    // The rest of the best match, after what's typed, in grey.
                    if isFocused, let top, let rest = ActivitySearch.completion(of: query, to: top.name) {
                        (Text(verbatim: query).foregroundStyle(.clear) + Text(verbatim: rest).foregroundStyle(Theme.muted))
                            .lineLimit(1)
                            .accessibilityHidden(true)
                    }
                    TextField(
                        "Activity", text: $query,
                        prompt: Text(verbatim: isFocused ? String.app("Search sports and games") : selection.name)
                            .foregroundStyle(isFocused ? Theme.muted : Theme.ink)
                    )
                    .focused($isFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { if let top { pick(top) } }
                    .accessibilityValue(Text(verbatim: selection.name))
                    .accessibilityHint("Type to search sports and games")
                    .accessibilityIdentifier("activity-field")
                }
            }
        }
        .contentShape(.rect)
        .onTapGesture { isFocused = true }
        .onChange(of: isFocused) { if !isFocused { query = "" } }
    }

    // MARK: Suggestions

    @ViewBuilder
    private var suggestions: some View {
        let isSearching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(alignment: .leading, spacing: 0) {
            if isSearching {
                if matches.isEmpty {
                    Text("No sport or game called that yet")
                        .font(.rounded(.subheadline))
                        .foregroundStyle(Theme.muted)
                        .padding(14)
                } else {
                    ForEach(matches) { row($0, showsKind: groups.count > 1, isTop: $0 == top) }
                }
            } else {
                ForEach(groups) { group in
                    if groups.count > 1 {
                        Text(verbatim: group.kind.name)
                            .font(.rounded(.footnote, .bold))
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 14)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.activities) { row($0, showsKind: false, isTop: false) }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(radius: Theme.Radius.field)
    }

    private func row(_ activity: Activity, showsKind: Bool, isTop: Bool) -> some View {
        let isSelected = activity == selection
        return Button {
            pick(activity)
        } label: {
            HStack(spacing: 10) {
                Text(verbatim: activity.emoji)
                    .accessibilityHidden(true)
                Text(verbatim: activity.name)
                    .font(.rounded(.body, isSelected || isTop ? .bold : .regular))
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsKind {
                    Text(verbatim: groups.first { $0.id == activity.kind }?.kind.name ?? "")
                        .font(.rounded(.caption))
                        .foregroundStyle(Theme.muted)
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Theme.accentText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, typeSize.isAccessibilitySize ? 10 : 0)
            .frame(minHeight: 44)
            .background(isTop ? Theme.accentSoft.opacity(0.35) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func pick(_ activity: Activity) {
        selection = activity
        query = ""
        isFocused = false
    }
}
