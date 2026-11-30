import Foundation

/// A row in `activities`. The list comes from the server's catalog (`activity_catalog`), kept by
/// `ActivityCatalog` and cached on the phone; `builtIn` is the fallback when it can't be loaded.
nonisolated struct Activity: Identifiable, Hashable, Sendable, Codable {
    let slug: String
    var kind = "sport"
    var labelEN: String
    var labelES: String
    var emoji: String
    var sortOrder: Int
    var postable = true
    var interestSelectable = true
    var active = true
    /// Its pin, header and chip color, "#RRGGBB". Nil uses the asset colors (`SportStyle.color`).
    var colorHex: String?
    /// Dark mode's, when it differs.
    var colorDarkHex: String?
    /// The `CourtKind` it draws. Nil uses the built-in choice for its slug.
    var art: String?

    var id: String { slug }

    /// The cache's keys. `color` is also what the notification extension reads (`CatalogBadges`).
    enum CodingKeys: String, CodingKey {
        case slug, kind, labelEN, labelES, emoji, sortOrder, postable, interestSelectable, active, art
        case colorHex = "color"
        case colorDarkHex = "colorDark"
    }

    static let sportKind = "sport"
    static let esportsKind = "esports"

    var isEsport: Bool { kind == Self.esportsKind }

    /// Display labels follow the in-app choice, independently of the phone's region.
    @MainActor var name: String {
        LanguageSettings.shared.language == "es" ? labelES : labelEN
    }

    /// The same rows and colors `20261126000000_activity_catalog` seeds.
    static let builtIn: [Activity] = [
        Activity(slug: "basketball", labelEN: "Basketball", labelES: "Básquetbol", emoji: "🏀", sortOrder: 1, colorHex: "#F2853A", art: "basketball"),
        Activity(slug: "tennis", labelEN: "Tennis", labelES: "Tenis", emoji: "🎾", sortOrder: 2, colorHex: "#C7D93D", art: "tennis"),
        Activity(slug: "soccer", labelEN: "Soccer", labelES: "Fútbol", emoji: "⚽️", sortOrder: 3, colorHex: "#3DB26F", art: "soccer"),
        Activity(slug: "volleyball", labelEN: "Volleyball", labelES: "Voleibol", emoji: "🏐", sortOrder: 4, colorHex: "#A99CF6", art: "volleyball"),
        Activity(slug: "padel", labelEN: "Padel", labelES: "Pádel", emoji: "🏓", sortOrder: 5, colorHex: "#56BDE8", art: "padel"),
    ]

    /// The esports titles the catalog serves to 1.0 and later; the mocks serve them unless `-esports NO`.
    static let esports: [Activity] = [
        Activity(slug: "valorant", kind: esportsKind, labelEN: "Valorant", labelES: "Valorant", emoji: "🎯", sortOrder: 100, colorHex: "#F06F7E"),
        Activity(slug: "csgo", kind: esportsKind, labelEN: "CS:GO", labelES: "CS:GO", emoji: "💣", sortOrder: 101, colorHex: "#E8B33A"),
        Activity(slug: "league", kind: esportsKind, labelEN: "League of Legends", labelES: "League of Legends", emoji: "🐉", sortOrder: 102, colorHex: "#4FC7B8"),
        Activity(slug: "gta6", kind: esportsKind, labelEN: "GTA 6", labelES: "GTA 6", emoji: "🌴", sortOrder: 103, colorHex: "#F07FC0"),
        Activity(slug: "minecraft", kind: esportsKind, labelEN: "Minecraft", labelES: "Minecraft", emoji: "⛏️", sortOrder: 104, colorHex: "#7CC46A"),
        Activity(slug: "fortnite", kind: esportsKind, labelEN: "Fortnite", labelES: "Fortnite", emoji: "🪂", sortOrder: 105, colorHex: "#B39DF2"),
        Activity(slug: "deadlock", kind: esportsKind, labelEN: "Deadlock", labelES: "Deadlock", emoji: "🔮", sortOrder: 106, colorHex: "#C9A66B"),
        Activity(slug: "rocketleague", kind: esportsKind, labelEN: "Rocket League", labelES: "Rocket League", emoji: "🚗", sortOrder: 107, colorHex: "#5CB2F2"),
        Activity(slug: "tekken", kind: esportsKind, labelEN: "Tekken", labelES: "Tekken", emoji: "👊", sortOrder: 108, colorHex: "#D9A3E8"),
        Activity(slug: "streetfighter", kind: esportsKind, labelEN: "Street Fighter", labelES: "Street Fighter", emoji: "🥋", sortOrder: 109, colorHex: "#EE7A86"),
        Activity(slug: "roblox", kind: esportsKind, labelEN: "Roblox", labelES: "Roblox", emoji: "🧱", sortOrder: 110, colorHex: "#A7B6C8"),
        Activity(slug: "mariokart", kind: esportsKind, labelEN: "Mario Kart", labelES: "Mario Kart", emoji: "🏎️", sortOrder: 111, colorHex: "#F2CC4A"),
        Activity(slug: "smash", kind: esportsKind, labelEN: "Super Smash Bros.", labelES: "Super Smash Bros.", emoji: "💥", sortOrder: 112, colorHex: "#F59AC9"),
        Activity(slug: "overwatch", kind: esportsKind, labelEN: "Overwatch", labelES: "Overwatch", emoji: "🛡️", sortOrder: 113, colorHex: "#F7C08A"),
        Activity(slug: "marvelrivals", kind: esportsKind, labelEN: "Marvel Rivals", labelES: "Marvel Rivals", emoji: "🦸", sortOrder: 114, colorHex: "#E8845C"),
    ]
}
