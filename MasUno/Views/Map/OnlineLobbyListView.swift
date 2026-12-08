import SwiftUI

/// A city's online lobbies, from its bubble on the Online view: the usual plan cards, soonest
/// first, full ones last with "Alert me" instead of "Count me in". A lobby in another country is
/// tagged "Far away", and joining it asks first.
struct OnlineLobbyListView: View {
    @Environment(GameStore.self) private var store
    @Environment(AppViewModel.self) private var appViewModel
    @Environment(\.dismiss) private var dismiss
    var city: OnlineMapPlace
    /// The map's filters apply here too.
    var mapViewModel: EventMapViewModel
    /// Opens a lobby's detail.
    var onOpen: (UUID) -> Void
    /// "Join anyway?" for a lobby in another country.
    @State private var farAway: Game?

    var body: some View {
        let lobbies = OnlineLobbies(
            places: store.onlinePlaces, games: mapViewModel.onlineGames(in: store),
            homeCountry: store.campus?.country, homeCity: store.campus?.city,
            closedIDs: store.closedToMeIDs(mapViewModel.onlineGames(in: store))
        )
        // Ones you can join first; full ones and other schools' campus-only ones after.
        let games = lobbies.games(in: city).sorted {
            (lobbies.isOpen($0) ? 0 : 1, $0.startsAt) < (lobbies.isOpen($1) ? 0 : 1, $1.startsAt)
        }
        let open = games.count(where: lobbies.isOpen)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(
                    title: Text("\(city.displayName) lobbies"),
                    subtitle: games.isEmpty ? nil : Text(open == 1 ? "1 open" : "\(open) open")
                ) { dismiss() }

                if games.isEmpty {
                    EmptyCard(
                        title: "No open lobbies in \(city.displayName) yet",
                        message: "Host one and players near you can find it here."
                    ) {
                        Button("Host one") {
                            dismiss()
                            appViewModel.presentOnlineGameForm()
                        }
                        .pill(.primary)
                    }
                }

                ForEach(games) { event in
                    card(event)
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 22)
            .padding(.bottom, 24)
            .animation(.snappy, value: games.map(\.id))
        }
        .task(id: games.map(\.id)) { await store.loadMissingAttendees(for: games.map(\.id)) }
        .farAwayJoinDialog($farAway) { join($0) }
        .sheetChrome(detents: [.oneCard, .large])
    }

    private func card(_ event: Game) -> some View {
        GameCard(
            event: event, lineup: store.lineup(for: event),
            status: event.isGoing ? (event.isHostedByMe ? event.hostingLine : event.goingLine) : fullOrDiscoverLine(event),
            time: EventFormat.cardTime(event), onOpen: { open(event) }
        ) {
            if event.isGoing {
                Button("View plan") { open(event) }
                    .pill(.primary)
                    .accessibilityLabel(String.app("View plan, \(event.title)"))
                    .accessibilityInputLabels([Text("View plan")])
            } else if event.isFull {
                SpotAlertButton(event: event)
            } else {
                CountMeInButton(event: event) {
                    // A guest is asked for an account first, so not whether a far-away lobby suits them.
                    if !store.isGuest, event.isFarAway(from: store.campus?.country) {
                        farAway = event
                    } else {
                        join(event)
                    }
                }
            }
        }
    }

    /// "Full · we'll tell you if a spot opens" once you asked, as in Saved plans.
    private func fullOrDiscoverLine(_ event: Game) -> String {
        guard event.isFull, store.hasSpotAlert(event.id) else { return event.discoverLine() }
        return String.app("Full · we'll tell you if a spot opens")
    }

    private func join(_ event: Game) {
        dismiss()
        appViewModel.joinAndOpen(event.id, in: store)
    }

    private func open(_ event: Game) {
        dismiss()
        onOpen(event.id)
    }
}
