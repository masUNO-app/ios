import CoreGraphics
import Foundation

/// A country or a city on the Online view's drawing (`online_map_places`). The drawing is the world
/// from 180°W to 180°E and from 80°N to 60°S, flat: `x` runs west to east and `y` north to south,
/// each 0 to 1. Positions come from the server, so a new city needs no release.
nonisolated struct OnlineMapPlace: Identifiable, Hashable, Sendable {
    nonisolated enum Kind: String, Hashable, Sendable {
        case country, city
    }

    /// A country's ISO 3166 code in lower case ("us"); a city's own id ("chicagoland").
    let id: String
    var kind: Kind
    /// A city's country.
    var parentID: String?
    /// "United States", "Chicagoland". A country is named in the app's language instead.
    var name: String
    var x: Double
    var y: Double
    /// How much of the drawing's width the map shows when it zooms to this country.
    var span: Double?

    var point: CGPoint { CGPoint(x: x, y: y) }

    /// The country's flag ("🇺🇸"), from its code. Empty for a city or a code that isn't two letters.
    var flag: String {
        guard kind == .country, id.count == 2 else { return "" }
        let base: UInt32 = 0x1F1E6 - 0x61
        return String(String.UnicodeScalarView(id.unicodeScalars.compactMap { UnicodeScalar(base + $0.value) }))
    }
}

extension OnlineMapPlace {
    /// "Estados Unidos" in Spanish: a country in the app's language, a city as the server names it.
    var displayName: String {
        guard kind == .country else { return name }
        return Self.countryName(id) ?? name
    }

    /// A country's name in the app's language, from its ISO code.
    static func countryName(_ code: String) -> String? {
        LanguageSettings.shared.locale.localizedString(forRegionCode: code.uppercased())
    }
}

/// The drawing's proportions: 360° of longitude across, 140° of latitude down.
nonisolated enum OnlineDrawing {
    static let aspect: CGFloat = 140.0 / 360.0
}

/// Online lobbies, open and full, counted by country and city for the Online view's bubbles. The
/// counts are open lobbies only; a city's list shows the full ones too.
nonisolated struct OnlineLobbies {
    let places: [OnlineMapPlace]
    /// Online plans on the map, open and full, already filtered.
    let games: [Game]
    /// Where to put a lobby whose host campus the server doesn't name (the hidden demo campus,
    /// whose own plans only its accounts see): the viewer's own city and country.
    let homeCountry: String?
    let homeCity: String?
    /// Campus-only lobbies at another school (`GameStore.isClosedToMe`): listed like full ones, not counted.
    let closedIDs: Set<UUID>

    init(places: [OnlineMapPlace], games: [Game], homeCountry: String?, homeCity: String?, closedIDs: Set<UUID> = []) {
        self.places = places
        self.games = games.filter(\.place.isVirtual)
        self.homeCountry = homeCountry
        self.homeCity = homeCity
        self.closedIDs = closedIDs
    }

    /// Room for you: not full, and not kept to another school.
    func isOpen(_ game: Game) -> Bool { !game.isFull && !closedIDs.contains(game.id) }

    var countries: [OnlineMapPlace] { places.filter { $0.kind == .country } }

    func cities(in country: String) -> [OnlineMapPlace] {
        places.filter { $0.kind == .city && $0.parentID == country }
    }

    func place(_ id: String?) -> OnlineMapPlace? {
        guard let id else { return nil }
        return places.first { $0.id == id }
    }

    func country(of game: Game) -> String? { game.hostCountry ?? homeCountry }
    func city(of game: Game) -> String? { game.hostCountry == nil ? homeCity : game.hostCity }

    /// The lobbies in a country or a city, open and full.
    func games(in place: OnlineMapPlace) -> [Game] {
        switch place.kind {
        case .country: games.filter { country(of: $0) == place.id }
        case .city: games.filter { city(of: $0) == place.id }
        }
    }

    /// Open lobbies in a country or a city: the bubble's "2 open".
    func count(in place: OnlineMapPlace) -> Int { games(in: place).count(where: isOpen) }

    /// Open lobbies everywhere.
    var openCount: Int { games.count(where: isOpen) }

    /// The busiest place's count among `places`, for scaling the bubbles' heat. At least 1.
    func busiest(_ places: [OnlineMapPlace]) -> Int {
        max(places.map(count(in:)).max() ?? 0, 1)
    }
}

extension Game {
    /// An online plan hosted from another country than `viewerCountry`: players far away often get
    /// high ping. False when either country isn't known.
    func isFarAway(from viewerCountry: String?) -> Bool {
        guard place.isVirtual, let hostCountry, let viewerCountry else { return false }
        return hostCountry != viewerCountry
    }

    /// "Mexico", the host's country in the app's language, for the Far away tag and question.
    var hostCountryName: String? {
        hostCountry.map { OnlineMapPlace.countryName($0) ?? $0.uppercased() }
    }
}
