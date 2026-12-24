import Foundation

// The boundary between the app and Supabase (SPEC §8.5, `docs/API.md`). Views and view
// models only see these protocols, and only this folder imports `supabase-swift` (B7).
// Every method throws `DomainError`. A change here is one PR reviewed by both coders.

/// A ping on a region's games channel (`region:<region>:games`), or a campus's on a server from
/// before regions (`campus:<id>:games`).
nonisolated enum GameChanges: Equatable, Sendable {
    /// These games changed, or a spot in them did.
    case games(Set<UUID>)
    /// Too many to list, such as a bulk change on the server: re-read everything on screen.
    case unlisted
    /// The channel is open, so pings arrive from here on. Not a change by itself.
    case connected
}

/// Games: `game_cards`, `game_attendees`, `game_activity` and the game RPCs.
protocol GameRepository: AnyObject {
    /// Open games for the map: not cancelled, ended or full, starting within 7 days,
    /// newest bump first.
    func fetchMapGames() async throws -> [Game]
    /// Open games on a campus as a guest sees them (`guest_games`): the map's rules, but no names,
    /// notes or meet-up spot, and `host` is `PersonSummary.hidden`. Works signed out. Empty for the
    /// demo campus or one closed to sign-ups.
    func fetchGuestGames(campus: UUID) async throws -> [Game]
    /// Every open campus's online plans, the same way: no names. Works signed out. The default
    /// below is for backends without it.
    func fetchGuestOnlineGames() async throws -> [Game]
    /// Everything you host or joined that hasn't been over for more than 14 days.
    /// `GameStore` splits it into Going, Hosting and Past.
    func fetchMyGames() async throws -> [Game]
    /// Throws `.notFound` if the game doesn't exist or is hidden by a block.
    func fetchGame(id: UUID) async throws -> Game
    /// The games behind the phone's Saved list. Missing IDs are left out, not errors.
    func fetchGames(ids: [UUID]) async throws -> [Game]
    /// Saved games from the server, including full ones the map leaves out.
    func fetchBookmarkedGames() async throws -> [Game]
    /// Who's going, host first, without anyone you blocked.
    func fetchAttendees(gameID: UUID) async throws -> [Attendee]
    /// Group chat system rows, oldest first.
    func fetchActivity(gameID: UUID) async throws -> [GameActivityEntry]

    /// A round night's rounds and, once each is revealed, its groups. Throws `.notFound` for a game
    /// that isn't one. The default below is for backends without round nights.
    func fetchRotation(gameID: UUID) async throws -> RotationPlan

    // Props (1.0, `docs/API.md` "Props"). Defaults below for backends without them.

    /// Who you can give props to after a plan (`round` nil) or a round night's round (from 0).
    func propsToGive(gameID: UUID, round: Int?) async throws -> PropsToGive
    /// Sends props: each person named gets exactly that set, replacing what you sent before.
    /// - Returns: How many props you've now sent for this plan or round.
    func giveProps(gameID: UUID, round: Int?, _ props: [UUID: Set<Prop>]) async throws -> Int
    /// For Who's going: per person, how many different people gave each prop. Only people with 3+.
    func propCounts(for people: [UUID]) async throws -> [UUID: [Prop: Int]]
    /// The props you got for one plan.
    func myProps(gameID: UUID) async throws -> PropTally
    /// Your campus's top people for a prop this month. `filter`: a kind ("esports"), a slug, or nil.
    func propsLeaderboard(prop: Prop, filter: String?) async throws -> PropsLeaderboard
    func propsLeaderboardOptIn() async throws -> Bool
    func setPropsLeaderboardOptIn(_ on: Bool) async throws -> Bool

    // Join details (1.0, `docs/API.md` "Join details"). Defaults below for backends without them.

    /// The party code, Discord or room the host gave the people going. Nil when there's none, or
    /// when you're not going.
    func joinInfo(gameID: UUID) async throws -> String?
    /// The host sets them, or clears them with nil. Changing them tells everyone going.
    /// - Returns: What was saved, trimmed, or nil once cleared.
    func setJoinInfo(gameID: UUID, _ info: String?) async throws -> String?

    func createGame(_ draft: GameDraft) async throws -> Game
    func updateGame(id: UUID, _ draft: GameDraft) async throws -> Game
    func cancelGame(id: UUID) async throws -> Game
    func joinGame(id: UUID) async throws -> Game
    func leaveGame(id: UUID) async throws -> Game
    /// The Online view's countries and cities (`online_map_places`). The default below is for
    /// backends without the Online view.
    func fetchOnlineMapPlaces() async throws -> [OnlineMapPlace]
    /// Fires when a game in `campus`'s region (or on `campus`, before regions), or a spot in one,
    /// changes, and when an online plan anywhere does, for as long as the caller keeps listening. It says which games, not how, so callers
    /// re-read them. It ends if the connection can't be made or drops.
    func changes(campus: University) -> AsyncStream<GameChanges>

    /// Saves or unsaves a game. Saying the same thing twice leaves it that way.
    /// - Parameters:
    ///   - id: The game.
    ///   - on: Whether it should be saved.
    /// - Returns: The updated `game_cards` row.
    func setBookmark(id: UUID, on: Bool) async throws -> Game
    /// "Notify me if a spot opens." Saving is implied when turning it on.
    /// - Parameters:
    ///   - id: The game.
    ///   - on: Whether the alert is on.
    /// - Returns: The updated `game_cards` row.
    func setSpotAlert(id: UUID, on: Bool) async throws -> Game
    /// Copies Saved games that only lived on this phone up to the server, once.
    /// - Parameters:
    ///   - ids: Games to save.
    ///   - alertIDs: The subset that also wants a spot alert.
    func importBookmarks(ids: [UUID], alertIDs: [UUID]) async throws
}

extension GameRepository {
    // Props (1.0). Defaults for a backend without them: nothing to give, nothing to show.

    func propsToGive(gameID: UUID, round: Int?) async throws -> PropsToGive { .closed }
    func giveProps(gameID: UUID, round: Int?, _ props: [UUID: Set<Prop>]) async throws -> Int { throw DomainError.propsDisabled }
    func propCounts(for people: [UUID]) async throws -> [UUID: [Prop: Int]] { [:] }
    func myProps(gameID: UUID) async throws -> PropTally { .empty }
    func propsLeaderboard(prop: Prop, filter: String?) async throws -> PropsLeaderboard { throw DomainError.propsDisabled }
    func propsLeaderboardOptIn() async throws -> Bool { false }
    func setPropsLeaderboardOptIn(_ on: Bool) async throws -> Bool { throw DomainError.propsDisabled }

    /// A backend without join details: there are never any, and they can't be set.
    func joinInfo(gameID: UUID) async throws -> String? { nil }
    func fetchOnlineMapPlaces() async throws -> [OnlineMapPlace] { [] }
    func fetchGuestOnlineGames() async throws -> [Game] { [] }
    func setJoinInfo(gameID: UUID, _ info: String?) async throws -> String? { throw DomainError.notAllowed }

    /// A backend without round nights.
    func fetchRotation(gameID: UUID) async throws -> RotationPlan {
        throw DomainError.notFound
    }
}

/// Device token, notification preferences and opened receipts (`docs/API.md`).
protocol NotificationRepository: AnyObject {
    /// Saves this phone's APNs token. Allowed while an account is still waiting for approval.
    /// - Parameters:
    ///   - token: Hex device token.
    ///   - environment: `sandbox` or `production`.
    ///   - locale: The phone's preferred language, so the alert can be Spanish.
    ///   - appVersion: The marketing version.
    func registerDevice(token: String, environment: String, locale: String, appVersion: String) async throws
    /// Drops this phone's token. Other phones keep theirs.
    /// - Parameter token: The hex token this phone registered.
    func unregisterDevice(token: String) async throws
    /// The signed-in person's preferences, or the defaults when they haven't chosen.
    /// - Returns: The preference row.
    func fetchPrefs() async throws -> NotificationPrefs
    /// Replaces the preference row.
    /// - Parameter prefs: Every flag, including win-back.
    func setPrefs(_ prefs: NotificationPrefs) async throws
    /// Turns tips on or off without changing the other flags.
    /// - Parameter on: Whether win-back alerts are on.
    func setWinback(_ on: Bool) async throws
    /// Stops or resumes chat alerts for one game the person is in.
    /// - Parameters:
    ///   - gameID: The game.
    ///   - muted: True to stop chat alerts.
    func setChatMuted(gameID: UUID, muted: Bool) async throws
    /// Records that a notification was opened. Missing rows are ignored.
    /// - Parameter outboxID: `notification_outbox.id` from the payload.
    func markOpened(_ outboxID: Int64) async throws
}

/// Your own profile (`my_profile`, `complete_profile`), your invite codes and the beta badge (N37).
protocol ProfileRepository: AnyObject {
    /// Nil until onboarding has saved a profile.
    func fetchMyProfile() async throws -> Profile?
    /// Edit profile & interests.
    func updateProfile(_ input: ProfileInput) async throws -> Profile
    /// Your invite codes, oldest first (`my_invites`). The server creates any you're still owed, so a
    /// member always has their allowance, used or not.
    func fetchInvites() async throws -> [Invite]
    /// Stamps the beta tester badge (`mark_beta_tester`); calling it again keeps the first time.
    func markBetaTester() async throws -> Profile

    // 1.2. Defaults below for backends without them.

    /// Sets the tag beside your name, or removes it with nil. Returns what was saved.
    func setFlair(_ flair: String?) async throws -> String?
    /// "Read receipts and last active". Off hides yours from others and theirs from you.
    func setActivitySharing(_ on: Bool) async throws -> Bool
    /// You have the app open now. Does nothing while sharing is off.
    func touchPresence() async throws
}

extension ProfileRepository {
    func setFlair(_ flair: String?) async throws -> String? { throw DomainError.notAllowed }
    func setActivitySharing(_ on: Bool) async throws -> Bool { throw DomainError.notAllowed }
    func touchPresence() async throws {}
}

/// Reports (people, games and chat messages) and blocks. Instant local hiding after a block is `GameStore`'s job (B6).
protocol SafetyRepository: AnyObject {
    func report(_ target: ReportTarget, reason: ReportReason, note: String?) async throws
    func block(userID: UUID) async throws
    func unblock(userID: UUID) async throws
    /// Settings › Blocked people, newest first.
    func fetchBlockedPeople() async throws -> [PersonSummary]
    /// Settings › Send feedback (`send_feedback`): for the masUNO team only, with the build and device.
    func sendFeedback(_ kind: FeedbackKind, message: String, appVersion: String?, device: String?) async throws
}

/// Read-only reference data. Both work signed out: the version gate runs before sign-in.
protocol AppConfigRepository: AnyObject {
    func fetchAppConfig() async throws -> AppConfig
    /// Kinds of plans and their activities this build can show (`activity_catalog`).
    func fetchCatalog() async throws -> Catalog
    /// Find your school (`university_lookup`): every campus, open or closed, so existing accounts
    /// can sign back in at a closed one. Hidden demo campuses aren't listed.
    func fetchUniversities() async throws -> [University]
    /// What's known before any fetch: the cached catalog, or the built-in one.
    var startingCatalog: Catalog { get }
}

extension AppConfigRepository {
    var startingCatalog: Catalog { .builtIn }

    func fetchActivities() async throws -> [Activity] {
        try await fetchCatalog().activities
    }
}

/// Strict history boundary. The original server timestamp preserves PostgreSQL microsecond precision.
nonisolated struct ChatMessageCursor: Hashable, Sendable {
    let createdAt: Date
    let id: UUID
    var serverCreatedAt: String? = nil

    init(_ message: ChatMessage) {
        createdAt = message.createdAt
        id = message.id
        serverCreatedAt = message.serverCreatedAt
    }
}

/// Group chat messaging (`game_messages`, `chat_unread` and the chat RPCs; SPEC Appendix A). System
/// rows stay in `GameRepository.fetchActivity`.
protocol ChatRepository: AnyObject {
    /// The newest `limit` messages, oldest first. Pass the oldest one you have as `before` for the
    /// page before it; that page can repeat it. Messages from people you blocked are left out.
    func fetchMessages(gameID: UUID, before: Date?, limit: Int) async throws -> [ChatMessage]
    /// A strict `(created_at, id)` boundary, so equal-time messages cannot trap older-page loading.
    func fetchMessages(gameID: UUID, before cursor: ChatMessageCursor, limit: Int) async throws -> [ChatMessage]
    /// Everything sent at or after `since`, oldest first.
    func fetchMessages(gameID: UUID, since: Date) async throws -> [ChatMessage]
    /// `clientID` identifies this send: sending it again returns the first message instead of
    /// posting twice. `mentions` are the people named with "@"; the server keeps only current
    /// members outside a block with you whose name is in the text. Throws `.chatRulesRequired`
    /// until `acceptChatRules` has run.
    func sendMessage(gameID: UUID, body: String, clientID: UUID, mentions: [UUID]) async throws -> ChatMessage
    /// "Before you chat", once per account.
    func acceptChatRules() async throws
    func markRead(gameID: UUID) async throws
    /// Messages you haven't seen, by game. Games with none are left out.
    func fetchUnreadCounts() async throws -> [UUID: Int]
    /// Fires when a game's chat has something new, for as long as the caller keeps listening. It
    /// ends if the connection can't be made, so callers also check on a timer.
    func updates(gameID: UUID) -> AsyncStream<ChatUpdate>

    // 1.2. Defaults below for backends without them.

    /// These messages again, for their reactions. Ones you can't see anymore are left out.
    func fetchMessages(gameID: UUID, ids: [UUID]) async throws -> [ChatMessage]
    /// Reacts with one of `ChatReaction.choices`, replacing your last one; nil takes it back.
    func react(to messageID: UUID, with emoji: String?) async throws -> ChatMessage
    /// Like `sendMessage`, with a GIF instead of text.
    func sendGIF(gameID: UUID, gif: ChatGIF, clientID: UUID) async throws -> ChatMessage
    /// The others in this chat who share when they read it and were last active. Empty while your
    /// own sharing is off.
    func fetchMembers(gameID: UUID) async throws -> [ChatMember]
}

extension ChatRepository {
    func fetchMessages(gameID: UUID, ids: [UUID]) async throws -> [ChatMessage] { [] }
    func react(to messageID: UUID, with emoji: String?) async throws -> ChatMessage { throw DomainError.chatDisabled }
    func sendGIF(gameID: UUID, gif: ChatGIF, clientID: UUID) async throws -> ChatMessage { throw DomainError.gifsDisabled }
    func fetchMembers(gameID: UUID) async throws -> [ChatMember] { [] }
}

extension ChatRepository {
    /// A message that mentions nobody, like a notification's Reply.
    func sendMessage(gameID: UUID, body: String, clientID: UUID) async throws -> ChatMessage {
        try await sendMessage(gameID: gameID, body: body, clientID: clientID, mentions: [])
    }
}

// Compatibility for adapters that only implement the original Date-based contract. Live and mock
// adapters override this with a strict composite query. A short page ends history conservatively.
extension ChatRepository {
    func fetchMessages(gameID: UUID, before cursor: ChatMessageCursor, limit: Int) async throws -> [ChatMessage] {
        try await fetchMessages(gameID: gameID, before: cursor.createdAt, limit: limit)
            .filter { ($0.createdAt, $0.id.uuidString) < (cursor.createdAt, cursor.id.uuidString) }
    }
}
