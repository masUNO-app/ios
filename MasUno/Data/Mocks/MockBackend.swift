#if DEBUG
import Foundation
import Observation

/// One in-memory backend behind every protocol, for previews and tests. It enforces the
/// same rules and raises the same codes as the RPCs in `docs/API.md`, so code written
/// against it behaves the same on `masuno-dev`. Compiled out of Release (N27).
@Observable
final class MockBackend: AuthService, GameRepository, ProfileRepository, SafetyRepository, ChatRepository, AppConfigRepository, NotificationRepository {
    private(set) var state: AuthState
    private(set) var games: [Game]
    private(set) var reports: [(target: ReportTarget, reason: ReportReason, note: String?)] = []
    private(set) var feedback: [(kind: FeedbackKind, message: String, appVersion: String?)] = []
    private(set) var profile: Profile?

    /// Thrown by the next call instead of running it: offline, a server error, a lost race.
    var nextError: DomainError?
    /// Delay on every call, to see loading states in previews.
    var latency: Duration = .zero
    /// The clock the rules use. Tests set this to step past a game's end.
    var now: Date
    /// `university_lookup`. Change this to launch somewhere else, or set `signupEnabled` to close a campus.
    var universities = [MockFixtures.tec]
    /// The account the next school sign-in comes back with, whichever school was picked.
    /// By default it's a student at the school picked.
    var schoolAccountEmail: String?
    /// The next school sign-in closes the web sheet instead of signing in.
    var cancelsNextSignIn = false
    /// `-raceJoin YES`: the next join waits a second, then loses the last spot to someone else.
    var losesNextJoinRace = false
    /// The join lockout (`JoinLockout`), as `private.join_strikes` keeps it.
    private(set) var joinStrikes = 0
    private(set) var lastStrikeAt: Date?
    var joinLockedUntil: Date?
    /// `app_config.chat_enabled`. Off, `sendMessage` answers `chat_disabled`.
    var chatEnabled = true
    /// `app_config.gifs_enabled`.
    var gifsEnabled = true
    /// Others' activity (`private.presence` and `chat_reads`), for people who share it.
    private var activityByPerson: [UUID: Date] = [:]
    private var readsByGame: [UUID: [UUID: Date]] = [:]
    /// How often this phone has said it's open.
    private(set) var presenceTouches = 0
    /// On unless `-esports NO`: esports games in `activities`, and round nights in the fixtures.
    let esportsEnabled: Bool

    let me: PersonSummary
    private var attendees: [UUID: [Attendee]]
    private var activity: [UUID: [GameActivityEntry]] = [:]
    private var people: [UUID: PersonSummary]
    private var blockedIDs: [UUID] = []
    /// Incoming blocks are intentionally absent from `fetchBlockedPeople`, as on the server.
    private var blockingMeIDs: Set<UUID> = []
    private var messages: [UUID: [ChatMessage]]
    private var lastRead: [UUID: Date] = [:]
    private var listeners: [UUID: [UUID: AsyncStream<ChatUpdate>.Continuation]] = [:]
    private var gameChangeListeners: [UUID: AsyncStream<GameChanges>.Continuation] = [:]
    private var isSuspended = false
    /// The campus the account signing in belongs to.
    private var signInCampus = MockFixtures.tec
    /// Accounts made with `signUp`: email → password.
    private var passwords: [String: String] = [:]
    /// Signed up and nobody has run `approveSignUp()` yet.
    private var isAwaitingApproval = false
    /// Signed up and the code from the email (`MockFixtures.emailCode`) isn't in yet (N39).
    private var unverifiedEmails: Set<String> = []
    /// When each address was last sent each kind of code, for the minute between sends. Supabase
    /// times sign-up and reset codes separately (`confirmation_sent_at`, `recovery_sent_at`).
    private var codeSentAt: [String: Date] = [:]
    /// Addresses that asked for a password reset code.
    private var resetRequested: Set<String> = []
    /// `app_config.signup_auto_approve`: on, entering the sign-up code is enough to get in.
    var autoApprovesSignUps = false
    /// The signed-in student's codes (`my_invites`). A waiting account redeems from the same list.
    private(set) var invites: [Invite]
    /// When each wrong code was typed, for the 5-an-hour limit on `redeem_invite`.
    private var wrongInviteTries: [Date] = []
    /// `waitlist_position()` while waiting.
    var waitlistPlace = 3

    private var bookmarked: Set<UUID> = []
    private var spotAlerts: Set<UUID> = []
    private var mutedChats: Set<UUID> = []
    private var deviceToken: String?
    private var prefs = NotificationPrefs.standard
    private var openedNotifications: Set<Int64> = []
    /// Each round night's groups so far, as person IDs: locked when a round is revealed, so people
    /// who join later never reshuffle a round that's already out.
    private var rotationGroups: [UUID: [[[UUID]]]] = [:]
    /// Join details by game, as `private.game_join_info`.
    private var joinInfo: [UUID: String] = MockFixtures.joinInfo
    /// Props you gave, by plan, round (-1 for a whole plan) and person, like `private.props`.
    private var givenProps: [PropsTarget: Set<Prop>] = [:]
    /// `props_leaderboard_opt_in`.
    private var propsOptIn = false
    /// `app_config.props_enabled`.
    var propsEnabled = true

    private struct PropsTarget: Hashable {
        var gameID: UUID
        var round: Int
        var personID: UUID
    }

    /// `state` defaults to signed in with the Monterrey fixtures. Pass `.signedOut(expired: false)`
    /// to preview onboarding: the new account then has no profile until `completeProfile`.
    init(state: AuthState? = nil, now: Date = .now, esports: Bool = MockFixtures.isEsportsWorld) {
        let world = MockFixtures.world(now: now, esports: esports)
        self.now = now
        self.esportsEnabled = esports
        self.me = world.me.summary
        self.games = world.games
        self.attendees = world.attendees
        self.activity = Dictionary(uniqueKeysWithValues: world.attendees.map { gameID, roster in
            (gameID, roster.enumerated().map { index, attendee in
                GameActivityEntry(id: UUID(), gameID: gameID, kind: index == 0 ? .created : .joined, actor: attendee.person, at: attendee.joinedAt)
            })
        })
        self.people = world.people
        self.messages = world.messages
        self.invites = world.invites
        self.state = state ?? .signedIn(userID: world.me.id)
        self.profile = state == nil ? world.me : nil
    }

    // MARK: Test and preview controls

    /// Another player takes spots, as if they'd joined from their own phone.
    func fillGame(id: UUID) {
        guard let index = games.firstIndex(where: { $0.id == id }) else { return }
        games[index].goingCount = games[index].capacity
    }

    /// The same, with everyone on Who's going, as in a real full game: the fixture people first,
    /// then a few more invented ones. `fillGame` raises only the count, which draws the missing
    /// people as blank circles (the `repost` screenshot).
    func fillGameWithPlayers(id: UUID) {
        guard let index = games.firstIndex(where: { $0.id == id }) else { return }
        for extra in [
            MockFixtures.person(21, "Jorge", "R", 2028),
            MockFixtures.person(22, "Ximena", "L", 2027),
            MockFixtures.person(23, "Pablo", "M", 2029),
        ] { people[extra.id] = extra }
        var roster = attendees[id] ?? []
        let free = people.values
            .filter { person in person.id != me.id && !roster.contains { $0.id == person.id } }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        for (offset, person) in free.prefix(max(games[index].capacity - roster.count, 0)).enumerated() {
            roster.append(Attendee(person: person, role: .player, joinedAt: now.addingTimeInterval(Double(offset) * 60)))
        }
        attendees[id] = roster
        games[index].goingCount = roster.count
    }

    /// masUNO posts an online weekly open plan with nobody in it. `others` join first, so the first
    /// of them hosts.
    @discardableResult
    func postOpenPlan(others: [PersonSummary] = []) -> UUID {
        let id = MockFixtures.GameID.openPlan
        let start = now.addingTimeInterval(26 * 3600)
        let house = PersonSummary(id: PersonSummary.houseID, firstName: "masUNO", lastInitial: "T", gradYear: 2026)
        games.append(Game(
            id: id, host: others.first ?? house, activity: MockFixtures.activity("valorant"), title: "Valorant 5-stack",
            startsAt: start, durationMinutes: 60, endsAt: start.addingTimeInterval(3600), capacity: 5,
            goingCount: others.count, notes: "Open to every school. Say hi in the chat to set up the lobby.",
            place: .virtual(at: signInCampus.center), autoRepost: true, createdAt: now, hasBlockedAttendee: false,
            isOpenPlan: true
        ))
        for (index, person) in others.enumerated() {
            people[person.id] = person
            attendees[id, default: []].append(Attendee(
                person: person, role: index == 0 ? .host : .player, joinedAt: now.addingTimeInterval(Double(index - 60) * 60)
            ))
        }
        announceGameChange([id])
        return id
    }

    /// Someone else joins from their own phone.
    func simulateJoin(_ person: PersonSummary, id: UUID) {
        guard let index = games.firstIndex(where: { $0.id == id }), !games[index].isFull else { return }
        people[person.id] = person
        games[index].goingCount += 1
        attendees[id, default: []].append(Attendee(person: person, role: .player, joinedAt: now))
        assignOpenHost(index)
        announceGameChange([id])
    }

    /// Like `private.assign_open_host`: an open plan with no host goes to whoever joined first, or
    /// back to masUNO, and the last host's code goes with them.
    private func assignOpenHost(_ index: Int) {
        let id = games[index].id
        guard games[index].isOpenPlan, attendees[id]?.contains(where: { $0.role == .host }) != true else { return }
        joinInfo[id] = nil
        guard let next = attendees[id]?.indices.min(by: { attendees[id]![$0].joinedAt < attendees[id]![$1].joinedAt }) else {
            games[index].host = PersonSummary(id: PersonSummary.houseID, firstName: "masUNO", lastInitial: "T", gradYear: 2026)
            return
        }
        attendees[id]![next].role = .host
        games[index].host = attendees[id]![next].person
        if games[index].host.id == me.id { games[index].myRole = .host }
    }

    /// Another player leaves, firing auto-repost if the game was full.
    /// When the roster matches the count, that player comes off Who's going too.
    func simulateDropOut(id: UUID) {
        guard let index = games.firstIndex(where: { $0.id == id }) else { return }
        let game = games[index]
        guard game.goingCount > 1 else { return }
        if attendees[id]?.count == game.goingCount,
           let leaving = attendees[id]?.last(where: { $0.role != .host }) {
            attendees[id]?.removeAll { $0.id == leaving.id }
        }
        games[index].goingCount -= 1
        if game.isFull, game.autoRepost, !game.isCancelled { games[index].repostedAt = now }
    }

    /// Another account blocks this viewer, without revealing that account through `my_blocks`.
    func simulateBlock(by userID: UUID) {
        guard userID != me.id, people[userID] != nil else { return }
        blockingMeIDs.insert(userID)
        removeBlockedMemberships(with: userID)
        announcePrivacyChange()
    }

    /// Removing a block never restores a removed RSVP.
    func simulateUnblock(by userID: UUID) {
        blockingMeIDs.remove(userID)
        announcePrivacyChange()
    }

    /// The host of a game you're in cancels it, from their own phone.
    func cancelAsHost(id: UUID) {
        guard let index = games.firstIndex(where: { $0.id == id }) else { return }
        games[index].cancelledAt = now
        log(.cancelled, id, actor: games[index].host)
    }

    /// Someone else in the game posts from their own phone, and the chat channel says so.
    @discardableResult
    func receiveMessage(from sender: PersonSummary, in gameID: UUID, body: String, mentions: [UUID] = []) -> ChatMessage {
        let message = ChatMessage(id: UUID(), gameID: gameID, sender: sender, body: body, clientID: UUID(), createdAt: now, mentions: mentions)
        messages[gameID, default: []].append(message)
        announce(.message, in: gameID)
        return message
    }

    /// Someone else reacts from their own phone, or takes it back with nil.
    func receiveReaction(_ emoji: String?, from person: PersonSummary, to messageID: UUID, in gameID: UUID) {
        setReaction(emoji, from: person, on: messageID, in: gameID)
    }

    /// Someone else opens the chat on their own phone, sharing their activity.
    func receiveRead(by person: PersonSummary, in gameID: UUID) {
        activityByPerson[person.id] = now
        readsByGame[gameID, default: [:]][person.id] = now
        announce(.read, in: gameID)
    }

    /// `-screen chat-social`: everything 1.2 adds to a chat, on the fixtures' volleyball plan.
    func showChatSocial() {
        let gameID = MockFixtures.GameID.going
        profile?.flair = MockFixtures.spanishShot("Setter", "Colocador")
        let flairs = [MockFixtures.sam.id: MockFixtures.spanishShot("Net captain 🏐", "Capi de la red 🏐"),
                      MockFixtures.maya.id: MockFixtures.spanishShot("Always early", "Siempre puntual")]
        for index in (attendees[gameID] ?? []).indices {
            attendees[gameID]![index].person.flair = flairs[attendees[gameID]![index].id]
        }
        let gif = ChatGIF(id: "mockbounce", width: 200, height: 150)
        messages[gameID]?.append(ChatMessage(
            id: UUID(), gameID: gameID, sender: MockFixtures.maya, body: "GIF · Bouncing ball", clientID: UUID(),
            createdAt: now.addingTimeInterval(-38 * 60), gif: gif
        ))
        for index in (messages[gameID] ?? []).indices {
            messages[gameID]![index].sender.flair = flairs[messages[gameID]![index].sender.id]
        }
        if let first = messages[gameID]?.first?.id {
            setReaction("👍", from: MockFixtures.maya, on: first, in: gameID)
            setReaction("🔥", from: MockFixtures.nina, on: first, in: gameID)
            setReaction("👍", from: me, on: first, in: gameID)
        }
        if let mine = messages[gameID]?.last(where: { $0.sender.id == me.id })?.id {
            setReaction("❤️", from: MockFixtures.sam, on: mine, in: gameID)
        }
        receiveRead(by: MockFixtures.maya, in: gameID)
        receiveRead(by: MockFixtures.sam, in: gameID)
        activityByPerson[MockFixtures.nina.id] = now.addingTimeInterval(-25 * 60)
    }

    /// The account hasn't agreed to "Before you chat" yet.
    func resetChatRules() {
        profile?.chatRulesAcceptedAt = nil
    }

    /// A moderator sets `banned_at`.
    func suspend() {
        isSuspended = true
        state = .suspended
    }

    /// Someone on the team runs `private.approve_signup`. The app finds out on its next `refreshStatus()`.
    func approveSignUp() {
        isAwaitingApproval = false
    }

    /// The session ended: on purpose, or `expired` if the saved session stopped working.
    func endSession(expired: Bool) {
        state = .signedOut(expired: expired)
    }

    // MARK: AuthService

    var suggestedName: SuggestedName? {
        state == .needsProfile ? SuggestedName(first: "Emilio", last: "Garza") : nil
    }

    func restoreSession() async {
        if state == .loading { state = .signedOut(expired: false) }
    }

    /// Debug has no web sheet. Like the auth hook, this checks the account, not the school picked,
    /// and only for a new account: the hook doesn't run for an existing one.
    func signIn(at school: University) async throws {
        try await begin()
        if cancelsNextSignIn {
            cancelsNextSignIn = false
            return
        }
        if profile == nil {
            let email = schoolAccountEmail ?? "a01234567@\(school.emailDomain)"
            guard let campus = campus(for: email, in: universities), campus.signupEnabled else {
                throw DomainError.emailNotAllowed
            }
            signInCampus = campus
        }
        state = profile == nil ? .needsProfile : .signedIn(userID: me.id)
    }

    /// Like the auth hook and Supabase: a school address at an open campus gets an account and a
    /// code by email, and nothing else until the code is in. Signing up again before then sends a
    /// new code, as Supabase does.
    func signUp(email: String, password: String) async throws {
        try await begin()
        let email = email.lowercased()
        guard let campus = campus(for: email, in: universities), campus.signupEnabled else {
            throw DomainError.emailNotAllowed
        }
        if passwords[email] != nil {
            guard unverifiedEmails.contains(email) else { throw DomainError.emailTaken }
            return try sendCode(.signUp, to: email)
        }
        passwords[email] = password
        unverifiedEmails.insert(email)
        try sendCode(.signUp, to: email)
    }

    /// Like the trigger on auth.users: the code puts the account on the waitlist, or straight in
    /// while sign-up is open.
    func verifyEmail(_ email: String, code: String) async throws {
        try await begin()
        let email = email.lowercased()
        guard unverifiedEmails.contains(email), code == MockFixtures.emailCode else { throw DomainError.invalidCode }
        unverifiedEmails.remove(email)
        enterVerified(email)
    }

    func resendVerification(to email: String) async throws {
        try await begin()
        let email = email.lowercased()
        // Supabase answers the same for an address it has nothing to send to.
        guard unverifiedEmails.contains(email) else { return }
        try sendCode(.signUp, to: email)
    }

    func requestPasswordReset(for email: String) async throws {
        try await begin()
        let email = email.lowercased()
        guard passwords[email] != nil else { return }
        try sendCode(.reset, to: email)
        resetRequested.insert(email)
    }

    /// A reset code proves the inbox, so an account that never verified is verified now too.
    func resetPassword(email: String, code: String, newPassword: String) async throws {
        try await begin()
        let email = email.lowercased()
        guard resetRequested.contains(email), code == MockFixtures.emailCode else { throw DomainError.invalidCode }
        guard newPassword.count >= 8 else { throw DomainError.weakPassword }
        resetRequested.remove(email)
        passwords[email] = newPassword
        if unverifiedEmails.remove(email) != nil { return enterVerified(email) }
        state = isAwaitingApproval ? .pendingApproval : profile == nil ? .needsProfile : .signedIn(userID: me.id)
    }

    private enum CodeKind: String { case signUp, reset }

    /// The code email, at most once a minute per address and kind.
    private func sendCode(_ kind: CodeKind, to email: String) throws {
        let key = "\(kind.rawValue):\(email)"
        if let last = codeSentAt[key], now.timeIntervalSince(last) < 60 { throw DomainError.tooManyAttempts }
        codeSentAt[key] = now
    }

    private func enterVerified(_ email: String) {
        signInCampus = campus(for: email, in: universities) ?? signInCampus
        profile = nil
        isAwaitingApproval = !autoApprovesSignUps
        state = autoApprovesSignUps ? .needsProfile : .pendingApproval
    }

    func refreshStatus() async throws {
        try await begin()
        if state == .pendingApproval, !isAwaitingApproval { state = .needsProfile }
    }

    /// Like `redeem_invite`: the limit comes first, so the sixth try in an hour waits even with a good
    /// code. The waiting account and the inviter share this mock, so there's no own-code check.
    func redeemInvite(_ code: String) async throws {
        try await begin()
        if case .signedOut = state { throw DomainError.notAuthenticated }
        guard state == .pendingApproval, isAwaitingApproval else { return }
        let hourAgo = now.addingTimeInterval(-3600)
        guard wrongInviteTries.filter({ $0 > hourAgo }).count < 5 else { throw DomainError.rateLimited }
        let typed = Invite.normalized(code)
        guard let index = invites.firstIndex(where: { $0.code == typed && !$0.isUsed }) else {
            wrongInviteTries.append(now)
            throw DomainError.invalidInvite
        }
        invites[index].redeemedAt = now
        wrongInviteTries = []
        isAwaitingApproval = false
        state = .needsProfile
    }

    func waitlistPosition() async throws -> Int? {
        try await begin()
        if case .signedOut = state { throw DomainError.notAuthenticated }
        return state == .pendingApproval && isAwaitingApproval ? waitlistPlace : nil
    }

    func signIn(email: String, password: String) async throws {
        try await begin()
        if let saved = passwords[email.lowercased()], saved == password {
            if unverifiedEmails.contains(email.lowercased()) { throw DomainError.emailNotVerified }
            if isAwaitingApproval {
                state = .pendingApproval
            } else {
                state = profile == nil ? .needsProfile : .signedIn(userID: me.id)
            }
            return
        }
        guard email.lowercased() == MockFixtures.reviewEmail, password == MockFixtures.reviewPassword else {
            throw DomainError.invalidCredentials
        }
        var review = MockFixtures.world(now: now).me
        review.university = MockFixtures.demoCampus
        profile = review
        state = .signedIn(userID: me.id)
    }

    func completeProfile(_ input: ProfileInput) async throws {
        try await begin()
        if isAwaitingApproval { throw DomainError.pendingApproval }
        profile = try validated(input)
        state = .needsGuidelines
    }

    func acceptGuidelines() async throws {
        try await begin()
        state = .signedIn(userID: me.id)
    }

    func signOut() async throws {
        try await begin()
        state = .signedOut(expired: false)
    }

    /// Like `delete-account` (B9): frees the spots in upcoming joined games, then deletes every game
    /// you host, so they're gone for everyone rather than cancelled.
    func deleteAccount() async throws {
        try await begin()
        for game in games where game.myRole == .player && !game.hasEnded(now: now) {
            _ = try await leaveGame(id: game.id)
        }
        let hosted = Set(games.filter { $0.host.id == me.id }.map(\.id))
        games.removeAll { hosted.contains($0.id) }
        for id in hosted {
            attendees[id] = nil
            activity[id] = nil
            messages[id] = nil
        }
        for id in messages.keys { messages[id]?.removeAll { $0.sender.id == me.id } }
        profile = nil
        state = .signedOut(expired: false)
    }

    // MARK: GameRepository

    func fetchMapGames() async throws -> [Game] {
        try await begin()
        return onTheMap(visibleGames)
    }

    /// Like `guest_games`: the map for someone with no blocks, stripped of names, notes and the
    /// meet-up spot. A read, so it works signed out. The mock has one campus, so any open campus in
    /// `universities` gets its games; a closed one, an unlisted one or the demo campus gets none.
    func fetchGuestGames(campus: UUID) async throws -> [Game] {
        try await begin()
        guard campus != MockFixtures.demoCampus.id,
              universities.contains(where: { $0.id == campus && $0.signupEnabled })
        else { return [] }
        // Like the server: the campus's in-person plans; online ones come from the online read.
        return onTheMap(games).filter { !$0.place.isVirtual }.map(Self.asGuest)
    }

    func fetchGuestOnlineGames() async throws -> [Game] {
        try await begin()
        return onTheMap(games).filter(\.place.isVirtual).map(Self.asGuest)
    }

    func fetchOnlineMapPlaces() async throws -> [OnlineMapPlace] {
        try await begin()
        return MockFixtures.onlinePlaces
    }

    func fetchMyGames() async throws -> [Game] {
        try await begin()
        let cutoff = now.addingTimeInterval(-14 * 24 * 3600)
        return visibleGames.filter { $0.myRole != nil && $0.endsAt > cutoff }
    }

    func fetchGame(id: UUID) async throws -> Game {
        try await begin()
        return try visibleGame(id)
    }

    func fetchGames(ids: [UUID]) async throws -> [Game] {
        try await begin()
        return visibleGames.filter { ids.contains($0.id) }
    }

    /// Lets tests hold a server snapshot while a newer local edit finishes.
    var beforeBookmarkedGamesReply: (() async -> Void)?
    var beforeBookmarkWrite: (() async -> Void)?

    func fetchBookmarkedGames() async throws -> [Game] {
        try await begin()
        let cutoff = now.addingTimeInterval(-14 * 24 * 3600)
        let result = visibleGames.filter { bookmarked.contains($0.id) && $0.endsAt > cutoff }
        await beforeBookmarkedGamesReply?()
        return result
    }

    /// Moves a game's end, so a test can age a bookmark past the 14-day window.
    func setEndsAt(_ date: Date, for id: UUID) {
        guard let index = games.firstIndex(where: { $0.id == id }) else { return }
        games[index].endsAt = date
    }

    func fetchAttendees(gameID: UUID) async throws -> [Attendee] {
        try await begin()
        _ = try visibleGame(gameID)
        return (attendees[gameID] ?? [])
            .filter { !hasBlock(with: $0.id) }
            .sorted { ($0.role == .host ? 0 : 1, $0.joinedAt) < ($1.role == .host ? 0 : 1, $1.joinedAt) }
    }

    func fetchActivity(gameID: UUID) async throws -> [GameActivityEntry] {
        try await begin()
        _ = try visibleGame(gameID)
        return (activity[gameID] ?? []).filter { entry in
            !(entry.actor.map { hasBlock(with: $0.id) } ?? false)
        }
    }

    /// Like `join_info`: only for the host and people going.
    func joinInfo(gameID: UUID) async throws -> String? {
        try await begin()
        let game = try visibleGame(gameID)
        return game.myRole == nil ? nil : joinInfo[gameID]
    }

    /// Like `set_join_info`: the host's, with the notes' text rules. A change, not the first one, is
    /// a meet-up change in the group chat.
    func setJoinInfo(gameID: UUID, _ info: String?) async throws -> String? {
        try await begin()
        let game = try visibleGame(gameID)
        guard game.myRole == .host else { throw DomainError.notAllowed }
        if game.isCancelled { throw DomainError.cancelled }
        if game.hasEnded(now: now) { throw DomainError.ended }
        let trimmed = info?.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = trimmed?.isEmpty == false ? trimmed : nil
        if let new, new.count > GameDraft.joinInfoLimit || !TextFilter.isFriendly(new) || TextFilter.hasLink(new) { throw DomainError.invalidText }
        let old = joinInfo[gameID]
        guard new != old else { return new }
        joinInfo[gameID] = new
        if old != nil { log(.meetPointUpdated, gameID, actor: me) }
        return new
    }

    /// Like a future `game_rotation`: rounds from the game's start, and the groups of every round
    /// whose reveal time has come, picked from who's going at that moment and then kept.
    func fetchRotation(gameID: UUID) async throws -> RotationPlan {
        try await begin()
        let game = try visibleGame(gameID)
        guard let rotation = game.rotation else { throw DomainError.notFound }
        let roster = attendees[gameID] ?? []
        var locked = rotationGroups[gameID] ?? []
        while locked.count < rotation.rounds, rotation.reveal(of: locked.count, from: game.startsAt) <= now {
            locked.append(RotationPlanner.groups(
                of: roster.map(\.id), size: rotation.groupSize, earlier: locked,
                seed: RotationPlanner.seed(game: gameID, round: locked.count)
            ))
        }
        rotationGroups[gameID] = locked

        // Someone who left drops out of their group; anyone you blocked is never shown.
        let people = Dictionary(roster.map { ($0.id, $0.person) }, uniquingKeysWith: { first, _ in first })
        return RotationPlan(rounds: (0..<rotation.rounds).map { round in
            RotationRound(
                index: round,
                startsAt: rotation.start(of: round, from: game.startsAt),
                endsAt: rotation.end(of: round, from: game.startsAt),
                revealsAt: rotation.reveal(of: round, from: game.startsAt),
                groups: round < locked.count
                    ? locked[round].map { group in group.compactMap { hasBlock(with: $0) ? nil : people[$0] } }
                    : nil
            )
        })
    }

    // MARK: Props

    /// When props for a plan (round nil) or a round open, like `private.props_window_opens`.
    private func propsOpen(_ game: Game, round: Int?) -> Date? {
        guard !game.isCancelled else { return nil }
        guard let rotation = game.rotation else { return round == nil ? game.endsAt : nil }
        guard let round, (0..<rotation.rounds).contains(round) else { return nil }
        return rotation.end(of: round, from: game.startsAt)
    }

    /// Who you played with: everyone going, or on a round night your group that round, without
    /// anyone blocked either way.
    private func propsPeers(_ game: Game, round: Int?) async throws -> [Attendee] {
        let roster = attendees[game.id] ?? []
        guard roster.contains(where: { $0.id == me.id }) else { return [] }
        var ids = Set(roster.map(\.id))
        if game.rotation != nil, let round {
            _ = try await fetchRotation(gameID: game.id)
            let groups = rotationGroups[game.id] ?? []
            guard round < groups.count, let mine = groups[round].first(where: { $0.contains(me.id) }) else { return [] }
            ids = Set(mine)
        }
        return roster.filter { $0.id != me.id && ids.contains($0.id) && !hasBlock(with: $0.id) }
    }

    func propsToGive(gameID: UUID, round: Int?) async throws -> PropsToGive {
        try await begin()
        let game = try visibleGame(gameID)
        guard propsEnabled, let opens = propsOpen(game, round: round),
              now >= opens, now < opens.addingTimeInterval(24 * 3600)
        else { return PropsToGive(isOpen: false, opensAt: propsOpen(game, round: round), closesAt: nil, people: []) }
        let peers = try await propsPeers(game, round: round)
        let earlier = games.filter { $0.id != gameID && !$0.isCancelled && $0.hasEnded(now: now) }
        return PropsToGive(
            isOpen: true, opensAt: opens, closesAt: opens.addingTimeInterval(24 * 3600),
            people: peers
                .sorted { ($0.role == .host ? 0 : 1, $0.person.firstName) < ($1.role == .host ? 0 : 1, $1.person.firstName) }
                .map { attendee in
                    PropsPeer(
                        person: attendee.person, isHost: attendee.role == .host,
                        playedBefore: earlier.filter { other in
                            let ids = (attendees[other.id] ?? []).map(\.id)
                            return ids.contains(me.id) && ids.contains(attendee.id)
                        }.count,
                        sent: givenProps[PropsTarget(gameID: gameID, round: round ?? -1, personID: attendee.id)] ?? []
                    )
                }
        )
    }

    func giveProps(gameID: UUID, round: Int?, _ props: [UUID: Set<Prop>]) async throws -> Int {
        try await beginWrite()
        let game = try visibleGame(gameID)
        guard propsEnabled else { throw DomainError.propsDisabled }
        guard let opens = propsOpen(game, round: round), now >= opens, now < opens.addingTimeInterval(24 * 3600) else {
            throw DomainError.propsClosed
        }
        let peers = Set(try await propsPeers(game, round: round).map(\.id))
        guard props.keys.allSatisfy(peers.contains) else { throw DomainError.invalidInput }
        for (person, sent) in props {
            givenProps[PropsTarget(gameID: gameID, round: round ?? -1, personID: person)] = sent.isEmpty ? nil : sent
        }
        return givenProps.filter { $0.key.gameID == gameID && $0.key.round == (round ?? -1) }.values.map(\.count).reduce(0, +)
    }

    /// Invented totals for some fixture people, so Who's going has props to show. Anyone else has
    /// fewer than 3 givers, which `prop_counts` leaves out.
    private static let seededPropCounts: [UUID: [Prop: Int]] = [
        MockFixtures.alex.id: [.onTime: 15, .goodSport: 6],
        MockFixtures.diego.id: [.teamPlayer: 8, .goodSport: 3],
        MockFixtures.maya.id: [.madeItFun: 5, .goodSport: 4],
        MockFixtures.nina.id: [.goodSport: 4],
        MockFixtures.esportsPlayers[2].id: [.goodSport: 9, .teamPlayer: 7, .onTime: 6, .madeItFun: 3],
    ]

    func propCounts(for people: [UUID]) async throws -> [UUID: [Prop: Int]] {
        try await begin()
        guard propsEnabled else { return [:] }
        return Self.seededPropCounts.filter { people.contains($0.key) && !hasBlock(with: $0.key) }
    }

    func myProps(gameID: UUID) async throws -> PropTally {
        try await begin()
        _ = try visibleGame(gameID)
        // What the others gave you: invented for the plans you were in that ended.
        guard propsEnabled, (attendees[gameID] ?? []).contains(where: { $0.id == me.id }),
              let game = games.first(where: { $0.id == gameID }), game.hasEnded(now: now)
        else { return .empty }
        return PropTally(people: 5, counts: [.goodSport: 4, .teamPlayer: 3, .onTime: 2, .madeItFun: 1])
    }

    func propsLeaderboard(prop: Prop, filter: String?) async throws -> PropsLeaderboard {
        try await begin()
        guard propsEnabled else { throw DomainError.propsDisabled }
        let people = [MockFixtures.alex, MockFixtures.esportsPlayers[1], MockFixtures.esportsPlayers[2], MockFixtures.esportsPlayers[4],
                      MockFixtures.esportsPlayers[5], MockFixtures.maya, MockFixtures.esportsPlayers[9], MockFixtures.diego,
                      MockFixtures.nina, MockFixtures.sam, MockFixtures.priya]
        let mostly = ["basketball", "soccer", "valorant", "volleyball", "soccer", "padel", "valorant", "soccer", "tennis", "basketball", "padel"]
        // Each prop has its own order and counts, as on the server: the same people, shifted along.
        let index = Prop.allCases.firstIndex(of: prop) ?? 0
        let shift = index * 3
        let ranked = Array(zip(people, mostly).dropFirst(shift)) + Array(zip(people, mostly).prefix(shift))
        let counts = [[21, 17, 14, 12, 11, 10, 9, 9, 8, 8, 7], [16, 15, 12, 10, 10, 8, 7, 6, 6, 5, 4],
                      [19, 13, 12, 12, 9, 8, 8, 7, 5, 5, 4], [24, 18, 15, 11, 9, 9, 8, 6, 6, 5, 3]][index % 4]
        let shown = zip(ranked.map(\.0), zip(ranked.map(\.1), counts)).filter { entry in
            guard let filter else { return true }
            let slug = entry.1.0
            return slug == filter || Catalog(kinds: ActivityKind.builtIn, activities: Activity.builtIn + Activity.esports)
                .activity(slug: slug)?.kind == filter
        }
        var top: [PropsLeaderboard.Entry] = []
        for (index, entry) in shown.enumerated() where !hasBlock(with: entry.0.id) {
            let rank = top.last.map { $0.people == entry.1.1 ? $0.rank : index + 1 } ?? 1
            top.append(PropsLeaderboard.Entry(rank: rank, person: entry.0, people: entry.1.1, mostly: entry.1.0))
        }
        let month = Calendar.current.dateInterval(of: .month, for: now)
        return PropsLeaderboard(
            month: month?.start ?? now, resetsAt: month?.end ?? now, top: top,
            isOptedIn: propsOptIn, myRank: [14, 13, 15, 17][index % 4], myPeople: [6, 3, 3, 2][index % 4]
        )
    }

    func propsLeaderboardOptIn() async throws -> Bool {
        try await begin()
        return propsOptIn
    }

    func setPropsLeaderboardOptIn(_ on: Bool) async throws -> Bool {
        try await beginWrite()
        propsOptIn = on
        return on
    }

    /// Like the server: a virtual plan is "Virtual" at the campus center, with no meet-up spot.
    private func stored(_ draft: GameDraft) -> GameDraft {
        guard draft.place.isVirtual else { return draft }
        var draft = draft
        draft.place = .virtual(at: signInCampus.center)
        draft.meetPoint = nil
        return draft
    }

    func createGame(_ draft: GameDraft) async throws -> Game {
        try await beginWrite()
        try validate(draft, checksTime: true)
        let draft = stored(draft)
        let hosted = games.filter { $0.myRole == .host && !$0.isCancelled && !$0.hasEnded(now: now) }
        guard hosted.filter({ !$0.isOpenPlan }).count < GameDraft.maxUpcomingHosted else { throw DomainError.limitReached }

        var game = Game(
            id: UUID(), host: me, activity: draft.activity, title: draft.title,
            startsAt: draft.startsAt, durationMinutes: draft.durationMinutes,
            endsAt: draft.startsAt.addingTimeInterval(Double(draft.durationMinutes) * 60),
            capacity: draft.capacity, goingCount: 1, notes: draft.notes, place: draft.place,
            meetPoint: draft.meetPoint, autoRepost: draft.autoRepost, createdAt: now,
            myRole: .host, myJoinedAt: now, hasBlockedAttendee: false
        )
        game.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        game.rotation = draft.rotation
        game.hostSchool = signInCampus.shortName
        game.hostCountry = signInCampus.country
        game.hostCity = signInCampus.city
        game.hostCampusID = signInCampus.id
        game.campusOnly = draft.campusOnly
        games.append(game)
        attendees[game.id] = [Attendee(person: me, role: .host, joinedAt: now)]
        log(.created, game.id, actor: me)
        announceGameChange([game.id])
        return game
    }

    func updateGame(id: UUID, _ draft: GameDraft) async throws -> Game {
        try await beginWrite()
        let index = try writableIndex(id)
        let old = games[index]
        guard old.myRole == .host else { throw DomainError.notAllowed }
        if old.isCancelled { throw DomainError.cancelled }
        if old.hasEnded(now: now) { throw DomainError.ended }
        guard draft.capacity >= old.goingCount else { throw DomainError.capacityBelowGoing }
        if old.isOpenPlan {
            var allowed = GameDraft(old)
            allowed.notes = draft.notes
            guard draft == allowed else { throw DomainError.notAllowed }
        }
        // Only a new start time is checked: a game in progress can still fix its meet-up spot.
        try validate(draft, checksTime: draft.startsAt != old.startsAt)
        let draft = stored(draft)

        var new = old
        new.activity = draft.activity
        new.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        new.startsAt = draft.startsAt
        new.durationMinutes = draft.durationMinutes
        new.endsAt = draft.startsAt.addingTimeInterval(Double(draft.durationMinutes) * 60)
        new.capacity = draft.capacity
        new.notes = draft.notes
        new.place = draft.place
        new.meetPoint = draft.meetPoint
        new.autoRepost = draft.autoRepost
        new.rotation = draft.rotation
        new.campusOnly = draft.campusOnly
        // New rounds or a new start: groups are picked again as each round comes out.
        if new.rotation != old.rotation || new.startsAt != old.startsAt { rotationGroups[id] = nil }

        let timeOrPlaceChanged = new.startsAt != old.startsAt || new.endsAt != old.endsAt || new.place != old.place
        let meetPointChanged = new.meetPoint != old.meetPoint
        if timeOrPlaceChanged || meetPointChanged { new.materialChangeAt = now }
        if old.isFull, !new.isFull, new.autoRepost { new.repostedAt = now }

        games[index] = new
        announceGameChange([new.id])
        if timeOrPlaceChanged { log(.timeOrPlaceChanged, id, actor: me) }
        if meetPointChanged { log(.meetPointUpdated, id, actor: me) }
        return new
    }

    func cancelGame(id: UUID) async throws -> Game {
        try await beginWrite()
        let index = try writableIndex(id)
        guard games[index].myRole == .host else { throw DomainError.notAllowed }
        if games[index].isCancelled { return games[index] }
        if games[index].hasEnded(now: now) { throw DomainError.ended }
        if games[index].isOpenPlan { return try await leaveGame(id: id) }
        games[index].cancelledAt = now
        log(.cancelled, id, actor: me)
        announceGameChange([id])
        return games[index]
    }

    func joinGame(id: UUID) async throws -> Game {
        try await beginWrite()
        let index = try writableIndex(id)
        if losesNextJoinRace {
            losesNextJoinRace = false
            try? await Task.sleep(for: .seconds(1))
            fillGame(id: id)
        }
        let game = decorated(games[index])
        if game.myRole != nil { return game }
        // Like the server: a campus-only plan at another campus. Nil is your own campus.
        if game.campusOnly, let campus = game.hostCampusID, campus != signInCampus.id { throw DomainError.notAllowed }
        if let joinLockedUntil, joinLockedUntil > now { throw DomainError.joinLocked }
        if game.isCancelled { throw DomainError.cancelled }
        if game.hasEnded(now: now) { throw DomainError.ended }
        if game.hasBlockedAttendee { throw DomainError.blocked }
        if game.isFull { throw DomainError.full }

        games[index].goingCount += 1
        games[index].myRole = .player
        games[index].myJoinedAt = now
        attendees[id, default: []].append(Attendee(person: me, role: .player, joinedAt: now))
        assignOpenHost(index)
        log(.joined, id, actor: me)
        announceGameChange([id])
        return decorated(games[index])
    }

    func setBookmark(id: UUID, on: Bool) async throws -> Game {
        await beforeBookmarkWrite?()
        try await beginWrite()
        _ = try writableIndex(id)
        if on {
            bookmarked.insert(id)
        } else {
            bookmarked.remove(id)
            spotAlerts.remove(id)
        }
        return try visibleGame(id)
    }

    func setSpotAlert(id: UUID, on: Bool) async throws -> Game {
        await beforeBookmarkWrite?()
        try await beginWrite()
        _ = try writableIndex(id)
        if on {
            bookmarked.insert(id)
            spotAlerts.insert(id)
        } else {
            spotAlerts.remove(id)
        }
        return try visibleGame(id)
    }

    func importBookmarks(ids: [UUID], alertIDs: [UUID]) async throws {
        try await beginWrite()
        let alertSet = Set(alertIDs)
        for id in Set(ids).union(alertSet) {
            guard games.contains(where: { $0.id == id }) else { continue }
            bookmarked.insert(id)
            if alertSet.contains(id) { spotAlerts.insert(id) }
        }
    }

    func registerDevice(token: String, environment: String, locale: String, appVersion: String) async throws {
        try await begin()
        if case .signedOut = state { throw DomainError.notAuthenticated }
        guard environment == "sandbox" || environment == "production",
              (16...400).contains(token.count), !locale.isEmpty, !appVersion.isEmpty
        else { throw DomainError.invalidInput }
        deviceToken = token
    }

    func unregisterDevice(token: String) async throws {
        try await begin()
        if case .signedOut = state { throw DomainError.notAuthenticated }
        if deviceToken == token { deviceToken = nil }
    }

    func fetchPrefs() async throws -> NotificationPrefs {
        try await begin()
        if case .signedOut = state { throw DomainError.notAuthenticated }
        return prefs
    }

    func setPrefs(_ prefs: NotificationPrefs) async throws {
        try await beginWrite()
        self.prefs = prefs
    }

    func setWinback(_ on: Bool) async throws {
        try await beginWrite()
        prefs.winback = on
    }

    func setChatMuted(gameID: UUID, muted: Bool) async throws {
        try await beginWrite()
        guard isMember(of: gameID) else { throw DomainError.notAllowed }
        if muted { mutedChats.insert(gameID) } else { mutedChats.remove(gameID) }
    }

    func markOpened(_ outboxID: Int64) async throws {
        try await begin()
        if case .signedOut = state { throw DomainError.notAuthenticated }
        openedNotifications.insert(outboxID)
    }

    func leaveGame(id: UUID) async throws -> Game {
        try await beginWrite()
        let index = try writableIndex(id)
        let game = games[index]
        if game.myRole == .host, !game.isOpenPlan { throw DomainError.notAllowed }
        if game.hasEnded(now: now) { throw DomainError.ended }
        if game.myRole == nil { return decorated(game) }

        games[index].goingCount -= 1
        games[index].myRole = nil
        games[index].myJoinedAt = nil
        attendees[id]?.removeAll { $0.id == me.id }
        assignOpenHost(index)
        if game.isFull, game.autoRepost, !game.isCancelled { games[index].repostedAt = now }
        log(.left, id, actor: me)
        if let joined = game.myJoinedAt, now.timeIntervalSince(joined) < JoinLockout.strikeWindow, !game.isCancelled,
           !(activity[id] ?? []).contains(where: { $0.kind == .timeOrPlaceChanged && $0.at > joined }) {
            addJoinStrike()
        }
        announceGameChange([id])
        return decorated(games[index])
    }

    /// As `private.add_join_strike`: the count starts over after a day without one, and a lock
    /// never gets shorter.
    func addJoinStrike() {
        joinStrikes = lastStrikeAt.map { now.timeIntervalSince($0) < JoinLockout.resetAfter } == true ? joinStrikes + 1 : 1
        lastStrikeAt = now
        let lock = JoinLockout.duration(forStrike: joinStrikes)
        guard lock > 0 else { return }
        joinLockedUntil = max(joinLockedUntil ?? now, now.addingTimeInterval(lock))
    }

    /// `my_profile`'s lockout columns.
    private func withJoinLock(_ profile: Profile?) -> Profile? {
        guard var profile else { return nil }
        profile.joinLockedUntil = joinLockedUntil.flatMap { $0 > now ? $0 : nil }
        profile.joinStrikes = lastStrikeAt.map { now.timeIntervalSince($0) < JoinLockout.resetAfter } == true ? joinStrikes : 0
        return profile
    }

    // MARK: ProfileRepository

    func fetchMyProfile() async throws -> Profile? {
        try await begin()
        return withJoinLock(profile)
    }

    func updateProfile(_ input: ProfileInput) async throws -> Profile {
        try await beginWrite()
        let updated = try validated(input)
        profile = updated
        return updated
    }

    /// The same checks as `set_flair`, with a shorter list of reserved words.
    func setFlair(_ flair: String?) async throws -> String? {
        try await beginWrite()
        let flair = flair.flatMap(Flair.tidy)
        if let flair {
            guard flair.unicodeScalars.count <= Flair.limit, !TextFilter.hasLink(flair), TextFilter.isFriendly(flair) else {
                throw DomainError.invalidText
            }
            let folded = flair.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            let words = folded.split { !$0.isLetter }.map(String.init)
            guard !folded.contains("masuno"), !words.contains(where: ["admin", "mod", "staff", "host", "anfitrion"].contains) else {
                throw DomainError.flairReserved
            }
        }
        profile?.flair = flair
        for gameID in attendees.keys {
            for index in attendees[gameID]!.indices where attendees[gameID]![index].id == me.id {
                attendees[gameID]![index].person.flair = flair
            }
        }
        return flair
    }

    func setActivitySharing(_ on: Bool) async throws -> Bool {
        try await beginWrite()
        profile?.sharesActivity = on
        return on
    }

    func touchPresence() async throws {
        try await beginWrite()
        presenceTouches += 1
    }

    /// Codes belong to members, so there are none until the profile is saved.
    func fetchInvites() async throws -> [Invite] {
        try await beginWrite()
        return profile == nil ? [] : invites
    }

    func markBetaTester() async throws -> Profile {
        try await beginWrite()
        guard var updated = profile else { throw DomainError.notAuthenticated }
        updated.isBetaTester = true
        profile = updated
        return updated
    }

    // MARK: SafetyRepository

    func report(_ target: ReportTarget, reason: ReportReason, note: String?) async throws {
        try await beginWrite()
        if case .message(let id) = target {
            // `report_message`: a message you can see, and not your own.
            let message = messages.values.joined().first { $0.id == id }
            guard let message, message.sender.id != me.id, isMember(of: message.gameID) else { throw DomainError.invalidInput }
        }
        reports.append((target, reason, note))
    }

    func sendFeedback(_ kind: FeedbackKind, message: String, appVersion: String?, device: String?) async throws {
        try await beginWrite()
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...1000).contains(message.count) else { throw DomainError.invalidInput }
        feedback.append((kind, message, appVersion))
    }

    func block(userID: UUID) async throws {
        try await beginWrite()
        guard userID != me.id, people[userID] != nil else { throw DomainError.invalidInput }
        guard !blockedIDs.contains(userID) else { return }
        blockedIDs.insert(userID, at: 0)
        removeBlockedMemberships(with: userID)
        announcePrivacyChange()
    }

    func unblock(userID: UUID) async throws {
        try await beginWrite()
        blockedIDs.removeAll { $0 == userID }
        announcePrivacyChange()
    }

    func fetchBlockedPeople() async throws -> [PersonSummary] {
        try await begin()
        return blockedIDs.compactMap { people[$0] }
    }

    // MARK: ChatRepository

    func fetchMessages(gameID: UUID, before: Date?, limit: Int) async throws -> [ChatMessage] {
        try await begin()
        let visible = readableMessages(gameID).filter { before == nil || $0.createdAt <= before! }
        return Array(visible.suffix(limit))
    }

    func fetchMessages(gameID: UUID, before cursor: ChatMessageCursor, limit: Int) async throws -> [ChatMessage] {
        try await begin()
        let visible = readableMessages(gameID).filter {
            ($0.createdAt, $0.id.uuidString) < (cursor.createdAt, cursor.id.uuidString)
        }
        return Array(visible.suffix(limit))
    }

    func fetchMessages(gameID: UUID, since: Date) async throws -> [ChatMessage] {
        try await begin()
        return readableMessages(gameID).filter { $0.createdAt >= since }
    }

    /// The same checks, in the same order, as `send_message`.
    func sendMessage(gameID: UUID, body: String, clientID: UUID, mentions: [UUID]) async throws -> ChatMessage {
        try await beginWrite()
        let game = try visibleGame(gameID)
        guard game.myRole != nil else { throw DomainError.notAllowed }
        if let sent = messages[gameID]?.first(where: { $0.sender.id == me.id && $0.clientID == clientID }) { return sent }
        try checkChatIsOpen(game)
        let text = body.trimmingCharacters(in: .whitespaces)
        guard (1...ChatMessage.bodyLimit).contains(text.count), !TextFilter.hasLink(text), TextFilter.isFriendly(text) else {
            throw DomainError.invalidText
        }
        try checkRate()
        return post(ChatMessage(
            id: UUID(), gameID: gameID, sender: me, body: text, clientID: clientID, createdAt: now,
            mentions: keptMentions(mentions, in: gameID, body: text)
        ))
    }

    func sendGIF(gameID: UUID, gif: ChatGIF, clientID: UUID) async throws -> ChatMessage {
        try await beginWrite()
        let game = try visibleGame(gameID)
        guard game.myRole != nil else { throw DomainError.notAllowed }
        if let sent = messages[gameID]?.first(where: { $0.sender.id == me.id && $0.clientID == clientID }) { return sent }
        try checkChatIsOpen(game)
        guard gifsEnabled else { throw DomainError.gifsDisabled }
        guard ChatGIF.isValid(id: gif.id), (1...9999).contains(gif.width), (1...9999).contains(gif.height) else {
            throw DomainError.invalidInput
        }
        try checkRate()
        return post(ChatMessage(
            id: UUID(), gameID: gameID, sender: me, body: TextFilter.isFriendly(gif.caption) ? gif.caption : "GIF",
            clientID: clientID, createdAt: now, gif: ChatGIF(id: gif.id, width: gif.width, height: gif.height)
        ))
    }

    /// As `send_message` and `react` check, in the same order.
    private func checkChatIsOpen(_ game: Game) throws {
        guard chatEnabled else { throw DomainError.chatDisabled }
        if game.isCancelled { throw DomainError.cancelled }
        guard now < game.endsAt.addingTimeInterval(ChatMessage.closesAfterEnd) else { throw DomainError.ended }
        guard profile?.chatRulesAcceptedAt != nil else { throw DomainError.chatRulesRequired }
    }

    private func checkRate() throws {
        let lastMinute = messages.values.joined().filter { $0.sender.id == me.id && $0.createdAt > now.addingTimeInterval(-60) }
        guard lastMinute.count < 20 else { throw DomainError.rateLimited }
    }

    private func post(_ message: ChatMessage) -> ChatMessage {
        messages[message.gameID, default: []].append(message)
        announce(.message, in: message.gameID)
        return withFlair(message)
    }

    func fetchMessages(gameID: UUID, ids: [UUID]) async throws -> [ChatMessage] {
        try await begin()
        return readableMessages(gameID).filter { ids.contains($0.id) }
    }

    func react(to messageID: UUID, with emoji: String?) async throws -> ChatMessage {
        try await beginWrite()
        guard let gameID = messages.first(where: { $0.value.contains { $0.id == messageID } })?.key,
              readableMessages(gameID).contains(where: { $0.id == messageID }) else { throw DomainError.notFound }
        if let emoji {
            guard ChatReaction.choices.contains(emoji) else { throw DomainError.invalidInput }
            try checkChatIsOpen(visibleGame(gameID))
        }
        setReaction(emoji, from: me, on: messageID, in: gameID)
        guard let message = readableMessages(gameID).first(where: { $0.id == messageID }) else { throw DomainError.notFound }
        return message
    }

    private func setReaction(_ emoji: String?, from person: PersonSummary, on messageID: UUID, in gameID: UUID) {
        guard let index = messages[gameID]?.firstIndex(where: { $0.id == messageID }) else { return }
        var reactions = messages[gameID]![index].reactions
        let old = reactions.first { $0.id == person.id }?.emoji
        guard old != emoji else { return }
        reactions.removeAll { $0.id == person.id }
        if let emoji { reactions.append(ChatReaction(person: person, emoji: emoji)) }
        messages[gameID]![index].reactions = reactions
        announce(.reaction(messageID), in: gameID)
    }

    func fetchMembers(gameID: UUID) async throws -> [ChatMember] {
        try await begin()
        guard profile?.sharesActivity == true, isMember(of: gameID) else { return [] }
        return (attendees[gameID] ?? []).filter { $0.id != me.id && !hasBlock(with: $0.id) }.compactMap { attendee in
            activityByPerson[attendee.id].map {
                ChatMember(id: attendee.id, readAt: readsByGame[gameID]?[attendee.id], lastActiveAt: $0)
            }
        }
    }

    /// As `send_message` keeps them: members other than you, outside a block, named in the text,
    /// once each, at most ten.
    private func keptMentions(_ ids: [UUID], in gameID: UUID, body: String) -> [UUID] {
        let members = Dictionary((attendees[gameID] ?? []).map { ($0.id, $0.person) }, uniquingKeysWith: { first, _ in first })
        var kept: [UUID] = []
        for id in ids.prefix(50) where !kept.contains(id) && id != me.id && !hasBlock(with: id) {
            guard let person = members[id], body.contains(Mention.token(for: person)) else { continue }
            kept.append(id)
        }
        return Array(kept.prefix(Mention.limit))
    }

    func acceptChatRules() async throws {
        try await beginWrite()
        if profile?.chatRulesAcceptedAt == nil { profile?.chatRulesAcceptedAt = now }
    }

    func markRead(gameID: UUID) async throws {
        try await beginWrite()
        if isMember(of: gameID) { lastRead[gameID] = now }
    }

    func fetchUnreadCounts() async throws -> [UUID: Int] {
        try await begin()
        var counts: [UUID: Int] = [:]
        for gameID in messages.keys {
            let unread = readableMessages(gameID).filter { message in
                message.sender.id != me.id && lastRead[gameID].map { message.createdAt > $0 } ?? true
            }
            if !unread.isEmpty { counts[gameID] = unread.count }
        }
        return counts
    }

    func updates(gameID: UUID) -> AsyncStream<ChatUpdate> {
        AsyncStream { continuation in
            let listener = UUID()
            listeners[gameID, default: [:]][listener] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.listeners[gameID]?[listener] = nil }
            }
        }
    }

    /// One region in the mock, so `campus` isn't checked.
    func changes(campus: University) -> AsyncStream<GameChanges> {
        AsyncStream { continuation in
            let listener = UUID()
            gameChangeListeners[listener] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.gameChangeListeners[listener] = nil }
            }
        }
    }

    var gameChangeListenerCount: Int { gameChangeListeners.count }

    /// Pings like the server does. Tests call it to act as another phone changing a game.
    func announceGameChange(_ ids: Set<UUID>) {
        announce(.games(ids))
    }

    func announce(_ changes: GameChanges) {
        for listener in gameChangeListeners.values { listener.yield(changes) }
    }

    // MARK: AppConfigRepository

    func fetchAppConfig() async throws -> AppConfig {
        try await begin()
        var config = AppConfig.fallback
        config.chatEnabled = chatEnabled
        config.gifsEnabled = gifsEnabled
        return config
    }

    func fetchCatalog() async throws -> Catalog {
        try await begin()
        return Catalog(
            kinds: esportsEnabled ? ActivityKind.builtIn : [.sport],
            activities: Activity.builtIn + (esportsEnabled ? Activity.esports : []),
            fetchedAt: now
        )
    }

    func fetchUniversities() async throws -> [University] {
        try await begin()
        return universities
    }

    // MARK: Rules

    /// Exact domain match, like the auth hook: `@tec.mx`, not `@mail.tec.mx`.
    private func campus(for email: String, in campuses: [University]) -> University? {
        let domain = email.lowercased().split(separator: "@", maxSplits: 1).last.map(String.init)
        return email.contains("@") ? campuses.first { $0.emailDomain == domain } : nil
    }

    private func hasBlock(with personID: UUID) -> Bool {
        blockedIDs.contains(personID) || blockingMeIDs.contains(personID)
    }

    /// Host/player blocks remove the player's active RSVP in either direction. A peer block
    /// in somebody else's game only hides identities; it must not reveal who blocked whom.
    private func removeBlockedMemberships(with personID: UUID) {
        for index in games.indices {
            let game = games[index]
            guard !game.isCancelled, !game.hasEnded(now: now) else { continue }
            let departingID: UUID
            if game.host.id == me.id { departingID = personID }
            else if game.host.id == personID { departingID = me.id }
            else { continue }
            let removed = (attendees[game.id] ?? []).filter { $0.id == departingID && $0.role == .player }
            guard !removed.isEmpty else { continue }
            attendees[game.id]?.removeAll { $0.id == departingID && $0.role == .player }
            games[index].goingCount = max(1, game.goingCount - removed.count)
            if departingID == me.id {
                games[index].myRole = nil
                games[index].myJoinedAt = nil
            }
            if game.isFull, game.autoRepost { games[index].repostedAt = now }
        }
    }

    /// The real campus invalidation carries no game or actor identifier, including for blocks
    /// of peers whose membership remains in a shared game.
    private func announcePrivacyChange() {
        announce(.unlisted)
        for gameID in listeners.keys { announce(.activity, in: gameID) }
    }

    /// What RLS lets you read: nothing hosted by either side of a block.
    private var visibleGames: [Game] {
        games.filter { !hasBlock(with: $0.host.id) }.map(decorated)
    }

    private func visibleGame(_ id: UUID) throws -> Game {
        guard let game = visibleGames.first(where: { $0.id == id }) else { throw DomainError.notFound }
        return game
    }

    /// The map's rules: not cancelled or ended, starting within 7 days, newest bump first. Full
    /// games stay on the map.
    /// - Parameter candidates: The games this reader may see.
    /// - Returns: The ones that belong on the map, in map order.
    private func onTheMap(_ candidates: [Game]) -> [Game] {
        candidates
            .filter { !$0.isCancelled && !$0.hasEnded(now: now) }
            .filter { $0.startsAt.timeIntervalSince(now) < GameDraft.postingWindow }
            .sorted { ($0.repostedAt ?? $0.createdAt) > ($1.repostedAt ?? $1.createdAt) }
    }

    /// What a `guest_games` row carries: nothing that names anyone or depends on who's asking.
    /// - Parameter game: The game as the mock stores it.
    /// - Returns: The same game with the host hidden and the per-viewer fields cleared.
    private static func asGuest(_ game: Game) -> Game {
        var game = game
        game.host = .hidden
        game.notes = nil
        game.meetPoint = nil
        game.materialChangeAt = nil
        game.autoRepost = false
        game.myRole = nil
        game.myJoinedAt = nil
        game.hasBlockedAttendee = false
        return game
    }

    /// `game_cards.has_blocked_attendee` is computed per reader.
    private func decorated(_ game: Game) -> Game {
        var game = game
        game.hasBlockedAttendee = (attendees[game.id] ?? []).contains { blockedIDs.contains($0.id) }
        game.isBookmarked = bookmarked.contains(game.id)
        game.spotAlert = spotAlerts.contains(game.id)
        game.chatMuted = mutedChats.contains(game.id)
        return game
    }

    private func isMember(of gameID: UUID) -> Bool {
        games.contains { $0.id == gameID && $0.myRole != nil }
    }

    /// What RLS lets you read: chats of games you're in, hiding both directions of a block.
    private func readableMessages(_ gameID: UUID) -> [ChatMessage] {
        guard isMember(of: gameID), games.contains(where: { $0.id == gameID && !hasBlock(with: $0.host.id) }) else { return [] }
        return (messages[gameID] ?? []).filter { !hasBlock(with: $0.sender.id) }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .map { message in
                var message = message
                message.reactions.removeAll { hasBlock(with: $0.id) }
                return withFlair(message)
            }
    }

    /// `game_messages` joins the sender's profile, so your new flair shows on your old messages too.
    private func withFlair(_ message: ChatMessage) -> ChatMessage {
        guard message.sender.id == me.id else { return message }
        var message = message
        message.sender.flair = profile?.flair
        return message
    }

    private func announce(_ update: ChatUpdate, in gameID: UUID) {
        for listener in (listeners[gameID] ?? [:]).values { listener.yield(update) }
    }

    private func writableIndex(_ id: UUID) throws -> Int {
        guard let index = games.firstIndex(where: { $0.id == id && !hasBlock(with: $0.host.id) })
        else { throw DomainError.notFound }
        return index
    }

    private func validate(_ draft: GameDraft, checksTime: Bool) throws {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rotation = draft.rotation {
            // A round night: an esports game, its duration exactly its rounds and breaks, and
            // room for at least two groups.
            guard draft.activity.isEsport, rotation.isValid,
                  draft.durationMinutes == rotation.totalMinutes,
                  draft.capacity >= rotation.minimumPlayers
            else { throw DomainError.invalidInput }
        } else if !GameDraft.durations.contains(draft.durationMinutes) {
            throw DomainError.invalidInput
        }
        guard (1...GameDraft.titleLimit).contains(title.count),
              GameDraft.capacityRange.contains(draft.capacity),
              (draft.notes?.count ?? 0) <= GameDraft.notesLimit,
              (draft.meetPoint?.count ?? 0) <= GameDraft.meetPointLimit,
              draft.activity.postable
        else { throw DomainError.invalidInput }
        // Online only in a kind that can be (esports).
        if draft.place.isVirtual, !ActivityKind.builtIn.contains(where: { $0.slug == draft.activity.kind && $0.supportsVirtual }) {
            throw DomainError.invalidInput
        }
        guard [title, draft.notes ?? "", draft.meetPoint ?? ""].allSatisfy(TextFilter.isFriendly) else {
            throw DomainError.invalidText
        }
        if checksTime, draft.startsAt <= now || draft.startsAt.timeIntervalSince(now) >= GameDraft.postingWindow {
            throw DomainError.invalidTime
        }
    }

    private func validated(_ input: ProfileInput) throws -> Profile {
        let first = input.firstName.trimmingCharacters(in: .whitespaces)
        let last = input.lastName.trimmingCharacters(in: .whitespaces)
        guard (1...ProfileInput.nameLimit).contains(first.count),
              (1...ProfileInput.nameLimit).contains(last.count),
              !input.interests.isEmpty
        else { throw DomainError.invalidInput }
        guard TextFilter.isFriendly(first), TextFilter.isFriendly(last) else { throw DomainError.invalidText }
        return Profile(
            id: me.id, firstName: first, lastName: last, gradYear: input.gradYear,
            university: profile?.university ?? signInCampus, interests: input.interests,
            chatRulesAcceptedAt: profile?.chatRulesAcceptedAt, isBetaTester: profile?.isBetaTester ?? false,
            flair: profile?.flair, sharesActivity: profile?.sharesActivity ?? true
        )
    }

    private func log(_ kind: GameActivityEntry.Kind, _ gameID: UUID, actor: PersonSummary) {
        let entry = GameActivityEntry(id: UUID(), gameID: gameID, kind: kind, actor: actor, at: now)
        activity[gameID, default: []].append(entry)
        announce(.activity, in: gameID)
    }

    private func begin() async throws {
        if latency > .zero { try? await Task.sleep(for: latency) }
        if let error = nextError {
            nextError = nil
            throw error
        }
    }

    /// Every write RPC checks `auth.uid()` and `is_active()` first.
    private func beginWrite() async throws {
        try await begin()
        if isSuspended { throw DomainError.suspended }
        if isAwaitingApproval { throw DomainError.pendingApproval }
        if case .signedOut = state { throw DomainError.notAuthenticated }
    }
}
#endif
