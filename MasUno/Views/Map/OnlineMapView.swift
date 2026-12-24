import SwiftUI

/// The Online view: a drawn world (not Apple Maps) where online lobbies are grouped by country and
/// then city, so players find lobbies near them and not on a far-away server. Countries → a
/// country's cities → a city's lobbies, in a sheet. It opens on your own country, whose bubble is
/// the bright one; other countries are dimmed, since their lobbies may lag.
struct OnlineMapView: View {
    @Environment(GameStore.self) private var store
    @Environment(AppViewModel.self) private var appViewModel
    @Bindable var model: OnlineMapViewModel
    /// The real map's filters: the activities, day and "Starting soon" apply here too.
    var mapViewModel: EventMapViewModel
    var now: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let lobbies = lobbies
        let home = homeCountry(in: lobbies)

        OnlineMapDrawing(model: model, lobbies: lobbies, home: home)
            .contentShape(.rect)
            .simultaneousGesture(pan)
            .simultaneousGesture(pinch(country: lobbies.place(model.openCountry)))
            .ignoresSafeArea()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { model.sizeChanged($0, home: home) }
            .onChange(of: home?.id) { _, _ in model.openIfNeeded(home: home) }
            .overlay(alignment: .top) {
                header(lobbies, home: home)
                    .frame(maxWidth: Theme.columnWidth)
                    .padding(.horizontal, Theme.gutter)
                    .padding(.top, 8)
                    .dynamicTypeSize(...EventMapView.overlayTypeCap)
            }
            .overlay { emptyOrFailedCard(lobbies) }
            #if DEBUG
            // `-screen online-us`: the United States' cities; `online-city`: Chicagoland's lobbies.
            .task(id: lobbies.places.count) {
                let screen = UserDefaults.standard.string(forKey: "screen")
                guard screen == "online-us" || screen == "online-city", let us = lobbies.place("us") else { return }
                try? await Task.sleep(for: .seconds(1))
                model.showCountry(us, cities: lobbies.cities(in: "us"))
                if screen == "online-city", let city = lobbies.place("chicagoland") {
                    try? await Task.sleep(for: .seconds(1))
                    model.showCity(city)
                }
            }
            #endif
            .sheet(item: $model.listedCity) { city in
                OnlineLobbyListView(city: city, mapViewModel: mapViewModel) { appViewModel.path.append(.game($0)) }
            }
    }

    // MARK: Data

    private var lobbies: OnlineLobbies {
        let games = mapViewModel.onlineGames(in: store, now: now)
        return OnlineLobbies(
            places: store.onlinePlaces, games: games,
            homeCountry: store.campus?.country, homeCity: store.campus?.city,
            closedIDs: store.closedToMeIDs(games)
        )
    }

    /// Your campus's country; the first one on the drawing before the server says which.
    private func homeCountry(in lobbies: OnlineLobbies) -> OnlineMapPlace? {
        lobbies.place(store.campus?.country) ?? lobbies.countries.first
    }

    // MARK: Header

    private func header(_ lobbies: OnlineLobbies, home: OnlineMapPlace?) -> some View {
        let country = lobbies.place(model.openCountry)
        let total = country.map { lobbies.count(in: $0) } ?? lobbies.openCount

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if let country {
                        Text(verbatim: [country.flag, country.displayName].filter { !$0.isEmpty }.joined(separator: " "))
                    } else {
                        Text("Online lobbies")
                    }
                }
                .font(.rounded(.headline, .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                Text(verbatim: country == nil
                     ? String.app("\(total) open · Pick a country")
                     : String.app("\(total) open · Pick a city"))
                    .font(.rounded(.footnote))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                model.showWorld(lobbies.countries)
            } label: {
                Label("World", systemImage: "globe")
                    .font(.rounded(.subheadline, .bold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .appGlass(in: .capsule, interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows every country")
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, typeSize.isAccessibilitySize ? 10 : 6)
        .appGlass(in: .rect(cornerRadius: Theme.Radius.card))
    }

    // MARK: Empty and failed

    @ViewBuilder
    private func emptyOrFailedCard(_ lobbies: OnlineLobbies) -> some View {
        Group {
            switch store.mapState {
            case .failed:
                RetryCard(message: "Couldn't load lobbies.") { await store.refreshMap() }
            case .loaded where lobbies.places.isEmpty:
                EmptyCard(title: "No online lobbies yet", message: "Host one and players near you can find it here.") {
                    Button("Host one") { appViewModel.presentOnlineGameForm() }
                        .pill(.primary)
                }
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: 354)
        .padding(.horizontal, 24)
        .shadow(color: Theme.shadowInk.opacity(0.1), radius: 16, y: 6)
    }

    // MARK: Gestures

    private var pan: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { model.dragChanged($0.translation) }
            .onEnded { _ in model.dragEnded() }
    }

    private func pinch(country: OnlineMapPlace?) -> some Gesture {
        MagnifyGesture()
            .onChanged { model.magnifyChanged($0.magnification, anchor: $0.startLocation, country: country) }
            .onEnded { _ in model.magnifyEnded() }
    }
}

/// The sea, the land and the bubbles. Its own view because it reads the camera, which moves on every
/// frame of a pan or zoom: only this is redrawn then, and the lobbies aren't sorted out again.
private struct OnlineMapDrawing: View {
    var model: OnlineMapViewModel
    var lobbies: OnlineLobbies
    /// Your campus's country, the bright one.
    var home: OnlineMapPlace?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Theme.background
            // The sea: a soft blue wash.
            LinearGradient(
                colors: [Color(.sportPadel).opacity(0.2), Color(.sportVolleyball).opacity(0.14)],
                startPoint: .top, endPoint: .bottom
            )
            ForEach(WorldLand.Region.allCases) { region in
                LandDots(camera: model.camera, region: region)
                    .fill(Self.color(of: region).opacity(colorScheme == .dark ? 0.6 : 0.85))
            }
            .accessibilityHidden(true)
            OnlineMapLayout(camera: model.camera) {
                ForEach(shownPlaces) { place in
                    bubble(place)
                        .layoutValue(key: DrawingPoint.self, value: place.point)
                }
            }
        }
    }

    /// Countries, or the open country's cities.
    private var shownPlaces: [OnlineMapPlace] {
        guard let country = model.openCountry else { return lobbies.countries }
        return lobbies.cities(in: country)
    }

    /// Each continent's dots.
    private static func color(of region: WorldLand.Region) -> Color {
        switch region {
        case .farNorth: Color(.person6)
        case .northAmerica: Color(.person3)
        case .centralAmerica: Color(.person1)
        case .southAmerica: Color(.person4)
        case .europe: Color(.person2)
        case .africa: Color(.person7)
        case .asia: Color(.person5)
        case .oceania: Color(.sportPadel)
        }
    }

    private func bubble(_ place: OnlineMapPlace) -> some View {
        let count = lobbies.count(in: place)
        let peers = place.kind == .country ? lobbies.countries : lobbies.cities(in: place.parentID ?? "")
        let country = place.kind == .country ? place.id : place.parentID
        return OnlineBubble(
            place: place, count: count,
            heat: Double(count) / Double(lobbies.busiest(peers)),
            isDimmed: home != nil && country != home?.id,
            isHighlighted: model.highlightedCity == place.id
        ) {
            switch place.kind {
            case .country: model.showCountry(place, cities: lobbies.cities(in: place.id))
            case .city: model.showCity(place)
            }
        }
    }
}

/// A country or city on the Online view: a glow sized and strengthened by its open lobbies (the
/// "heatmap"), under a label with its name and count, all in the place's own color. Your own
/// country is bright; others dimmed.
struct OnlineBubble: View {
    var place: OnlineMapPlace
    var count: Int
    /// 0 for none open, 1 for the busiest of its kind on screen.
    var heat: Double
    var isDimmed: Bool
    /// Just got a plan you posted.
    var isHighlighted: Bool
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The glow sits beside the button, not in it, so the button (and VoiceOver's frame) is
        // just the label and bubbles don't overlap to a tap.
        ZStack {
            glow
            label
        }
    }

    /// The place's own color, the same every time: its glow, ring and count.
    private var tint: Color {
        let palette: [Color] = [
            Color(.person3), Color(.person6), Color(.person2), Color(.person1),
            Color(.person5), Color(.person4), Color(.person7)
        ]
        let seed = place.id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[seed % palette.count]
    }

    private var label: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if !place.flag.isEmpty {
                    Text(verbatim: place.flag).accessibilityHidden(true)
                }
                Text(verbatim: place.displayName)
                    .font(.rounded(.subheadline, .bold))
                    .foregroundStyle(Theme.ink)
                Text(verbatim: countLine)
                    .font(.rounded(.footnote, .bold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tint.opacity(count == 0 ? 0.2 : 0.5), in: .capsule)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.leading, 14)
            .padding(.trailing, 7)
            .frame(minHeight: 40)
            .background(Theme.card, in: .capsule)
            .overlay {
                Capsule().strokeBorder(isHighlighted ? Theme.accent : tint, lineWidth: isHighlighted ? 3 : 2)
            }
            .shadow(color: Theme.shadowInk.opacity(0.14), radius: 6, y: 3)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .opacity(isDimmed ? 0.75 : 1)
        .scaleEffect(isHighlighted && !reduceMotion ? 1.1 : 1)
        .animation(.spring(duration: 0.5, bounce: 0.4), value: isHighlighted)
        .accessibilityLabel(Text(verbatim: "\(place.displayName), \(accessibilityCount)"))
        .accessibilityHint(place.kind == .country ? Text("Shows its cities") : Text("Lists its lobbies"))
    }

    /// Bigger and stronger with more lobbies open; just a faint ring with none.
    private var glow: some View {
        let size = 84 + 96 * heat
        return Circle()
            .fill(RadialGradient(
                colors: [tint.opacity((count == 0 ? 0.15 : 0.45 + 0.45 * heat) * (isDimmed ? 0.6 : 1)), tint.opacity(0)],
                center: .center, startRadius: 0, endRadius: size / 2
            ))
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// "14 open", "None open".
    private var countLine: String {
        count == 0 ? String.app("None open") : String.app("\(count) open")
    }

    private var accessibilityCount: String {
        switch count {
        case 0: String.app("no open lobbies")
        case 1: String.app("1 open lobby")
        default: String.app("\(count) open lobbies")
        }
    }
}

/// Where a bubble goes on the drawing, as fractions of it.
private nonisolated struct DrawingPoint: LayoutValueKey {
    static let defaultValue: CGPoint? = nil
}

/// Places each bubble's center on its point of the drawing, for the camera. A layout animates its
/// `animatableData`, so the bubbles move in step with `LandDots` as the camera zooms.
private nonisolated struct OnlineMapLayout: Layout {
    var camera: OnlineCamera

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { camera.animatableData }
        set { camera.animatableData = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            guard let point = subview[DrawingPoint.self] else { continue }
            let spot = camera.screenPoint(point, in: bounds.size)
            subview.place(at: CGPoint(x: bounds.minX + spot.x, y: bounds.minY + spot.y), anchor: .center, proposal: .unspecified)
        }
    }
}
