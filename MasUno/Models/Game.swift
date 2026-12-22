import CoreLocation
import Foundation

nonisolated enum GameRole: String, Hashable, Sendable {
    case host, player
}

/// The six Event detail states (SPEC §7.6.4).
nonisolated enum GameStatus: Hashable, Sendable {
    case open, going, full, hosting, ended, cancelled
}

/// A row in `game_cards`, seen by the signed-in user. Every game write returns one.
nonisolated struct Game: Identifiable, Hashable, Sendable {
    /// How long a repost keeps the pin on top with "Spot open" (SPEC §7.6.11).
    static let bumpWindow: TimeInterval = 2 * 3600
    /// Pins say "Soon" this close to the start (SPEC §7.6.1).
    static let soonWindow: TimeInterval = 3600

    let id: UUID
    var host: PersonSummary
    var activity: Activity
    var title: String
    var startsAt: Date
    var durationMinutes: Int
    var endsAt: Date
    /// Total players, including the host.
    var capacity: Int
    /// Includes the host and anyone you blocked, so it can exceed Who's going.
    var goingCount: Int
    var notes: String?
    var place: Place
    var meetPoint: String?
    var materialChangeAt: Date?
    var cancelledAt: Date?
    var autoRepost: Bool
    var repostedAt: Date?
    var createdAt: Date
    /// Nil when you're not in this game.
    var myRole: GameRole?
    var myJoinedAt: Date?
    /// Someone you blocked is going, so `join_game` will answer `blocked`.
    var hasBlockedAttendee: Bool
    /// Saved on the server. The phone also keeps a local cache for offline use.
    var isBookmarked: Bool = false
    /// "Notify me if a spot opens" for this saved game.
    var spotAlert: Bool = false
    /// Chat alerts for this game are off.
    var chatMuted: Bool = false
    /// A round night: rounds with breaks and new groups each round. The duration spans them all.
    var rotation: Rotation?
    /// The host's campus ("IIT"), for a region with more than one. Nil from a server before regions.
    var hostSchool: String?
    /// The host campus's country and city on the Online view ("us", "chicagoland"). Nil from a server
    /// before the Online view.
    var hostCountry: String?
    var hostCity: String?
    /// The host's campus (`games.university_id`). Nil from a server before campus-only plans, and for guests.
    var hostCampusID: UUID?
    /// Only students at the host's campus can join (1.1). Everyone still sees it.
    var campusOnly = false
    /// An online weekly open plan: masUNO posts it, and the first person to join hosts it (1.2.1).
    var isOpenPlan = false

    var spotsLeft: Int { max(capacity - goingCount, 0) }
    var isFull: Bool { spotsLeft == 0 }
    var isCancelled: Bool { cancelledAt != nil }
    var isHostedByMe: Bool { myRole == .host }
    var isGoing: Bool { myRole != nil }
    /// You host an open plan because you joined first, or the last host left. You can leave it, and
    /// only its notes and join details are yours to change.
    var isAssignedHost: Bool { isOpenPlan && isHostedByMe }
    /// You can leave: any plan you joined, but not one you made.
    var canLeave: Bool { myRole == .player || isAssignedHost }
    var coordinate: CLLocationCoordinate2D { place.coordinate }
    /// A guest's preview of a game (`guest_games`): no host, attendees, note or meet-up spot.
    var hidesPeople: Bool { host.isHidden }

    func hasEnded(now: Date = .now) -> Bool { endsAt <= now }

    func status(now: Date = .now) -> GameStatus {
        if isCancelled { return .cancelled }
        if hasEnded(now: now) { return .ended }
        if myRole == .host { return .hosting }
        if myRole == .player { return .going }
        return isFull ? .full : .open
    }

    func isSoon(now: Date = .now) -> Bool {
        let wait = startsAt.timeIntervalSince(now)
        return wait >= 0 && wait <= Self.soonWindow
    }

    /// Reposted in the last two hours: draws on top with "Spot open", listed first in search.
    func isBumped(now: Date = .now) -> Bool {
        guard let repostedAt else { return false }
        return now.timeIntervalSince(repostedAt) < Self.bumpWindow
    }
}

/// What `create_game` and `update_game` take. Send nil, not "", for an empty note or meet-up spot.
nonisolated struct GameDraft: Hashable, Sendable {
    static let titleLimit = 40
    static let notesLimit = 280
    static let meetPointLimit = 80
    static let joinInfoLimit = 200
    static let durations = [30, 60, 90, 120, 180]
    static let capacityRange = 2...22
    static let maxUpcomingHosted = 3
    static let postingWindow: TimeInterval = 7 * 24 * 3600

    var activity: Activity
    var title: String
    var startsAt: Date
    var durationMinutes: Int
    var capacity: Int
    var notes: String?
    var place: Place
    var meetPoint: String?
    var autoRepost = true
    /// Makes it a round night; `durationMinutes` is then its `totalMinutes`.
    var rotation: Rotation?
    /// Only students at the host's campus can join.
    var campusOnly = false
    /// A new plan's join details (party code, Discord), set right after it's made. Not part of
    /// `create_game` or `update_game`: an edit sets them on their own (`GameStore.setJoinInfo`).
    var joinInfo: String?
}

extension GameDraft {
    /// Starts an edit from the current game.
    nonisolated init(_ game: Game) {
        self.init(
            activity: game.activity, title: game.title, startsAt: game.startsAt,
            durationMinutes: game.durationMinutes, capacity: game.capacity, notes: game.notes,
            place: game.place, meetPoint: game.meetPoint, autoRepost: game.autoRepost,
            rotation: game.rotation, campusOnly: game.campusOnly
        )
    }
}

/// A system row in the group chat (`game_activity`, SPEC §7.6.9).
nonisolated struct GameActivityEntry: Identifiable, Hashable, Sendable {
    nonisolated enum Kind: String, Hashable, Sendable {
        case created, joined, left
        case meetPointUpdated = "meet_point_updated"
        case timeOrPlaceChanged = "time_or_place_changed"
        case cancelled
    }

    let id: UUID
    var gameID: UUID
    var kind: Kind
    /// Nil once that person's account is deleted, or if you blocked them.
    var actor: PersonSummary?
    var at: Date
}
