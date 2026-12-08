import SwiftUI

/// Figma "Filter plans": activities, when, how far, "Starting soon", "Only open plans" and "Only my
/// campus". The filters apply as you change
/// them, so the button can say how many games are left. On the Online view distance doesn't apply, so
/// How far is left out and the count is of lobbies.
struct FilterSheet: View {
    @Environment(GameStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: EventMapViewModel

    var body: some View {
        let count = viewModel.isOnline ? viewModel.onlineGames(in: store).count : viewModel.mapEvents(in: store).count

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SheetHeader(title: Text("Filter plans"), subtitle: Text("Show me plans that fit.")) { dismiss() }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Activities")
                        .font(.rounded(.footnote, .bold))
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    ActivitySections(activities: store.postableActivities, spacing: 10) { group in
                        FlowLayout(spacing: 8) {
                            ForEach(group) { sport in
                                SportToggle(sport: sport, isOn: viewModel.sportFilter.contains(sport)) {
                                    viewModel.toggleSport(sport)
                                }
                            }
                        }
                    }
                }

                Menu {
                    Picker("When", selection: $viewModel.whenFilter) {
                        ForEach(EventMapViewModel.WhenFilter.allCases) { Text($0.label).tag($0) }
                    }
                } label: {
                    FieldBox("When", showsChevron: true) { Text(viewModel.whenFilter.label) }
                }

                if !viewModel.isOnline {
                    Menu {
                        Picker("How far", selection: $viewModel.distanceFilter) {
                            ForEach(EventMapViewModel.DistanceFilter.allCases) { Text($0.label).tag($0) }
                        }
                    } label: {
                        FieldBox("How far", showsChevron: true) { Text(viewModel.distanceFilter.label) }
                    }
                }

                Toggle(isOn: $viewModel.startingSoonOnly) {
                    HStack(spacing: 12) {
                        IconTile(systemImage: "alarm", color: Color(.person1).opacity(0.45))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Starting soon")
                                .font(.rounded(.body))
                                .foregroundStyle(Theme.ink)
                            Text("Only plans in the next hour")
                                .font(.rounded(.footnote))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }
                .tint(Theme.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .cardSurface(radius: Theme.Radius.field)

                Toggle(isOn: $viewModel.openOnly) {
                    HStack(spacing: 12) {
                        IconTile(systemImage: "person.badge.plus", color: Color(.person4).opacity(0.45))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Only open plans")
                                .font(.rounded(.body))
                                .foregroundStyle(Theme.ink)
                            Text("Hide plans that are full")
                                .font(.rounded(.footnote))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }
                .tint(Theme.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .cardSurface(radius: Theme.Radius.field)

                // A guest's plans don't say whose campus they're from.
                if !store.isGuest, let school = store.campus?.shortName {
                    Toggle(isOn: $viewModel.myCampusOnly) {
                        HStack(spacing: 12) {
                            IconTile(systemImage: "building.columns", color: Color(.person2).opacity(0.45))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Only my campus")
                                    .font(.rounded(.body))
                                    .foregroundStyle(Theme.ink)
                                Text("Plans hosted at \(school)")
                                    .font(.rounded(.footnote))
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    .tint(Theme.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .cardSurface(radius: Theme.Radius.field)
                    .accessibilityIdentifier("my-campus-filter")
                }

                VStack(spacing: 10) {
                    Button(viewModel.isOnline
                           ? (count == 1 ? "Show 1 lobby" : "Show \(count) lobbies")
                           : (count == 1 ? "Show 1 plan" : "Show \(count) plans")) { dismiss() }
                        .pill(.primary)
                    Button("Reset") { withAnimation(.snappy) { viewModel.resetFilters() } }
                        .pill(.quiet)
                        .disabled(viewModel.activeFilterCount == 0)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 22)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        #if DEBUG
        // `-screen filter-campus`: opens at the bottom, on Only my campus.
        .defaultScrollAnchor(UserDefaults.standard.string(forKey: "screen") == "filter-campus" ? .bottom : .top)
        #endif
        // Taller with Only my campus, so Show and Reset stay in view.
        .sheetChrome(detents: [.height(store.isGuest ? 636 : 712), .large])
    }
}
