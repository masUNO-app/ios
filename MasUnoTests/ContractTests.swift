import Foundation
import Testing
@testable import masUNO

/// The E1 contract: error codes, model rules and the mock backend's RPC behavior.
/// If a test here changes, `docs/API.md` probably should too.
@MainActor
struct DomainModelTests {
    @Test(arguments: [
        ("full", DomainError.full), ("join_locked", .joinLocked), ("cancelled", .cancelled), ("ended", .ended), ("blocked", .blocked),
        ("not_found", .notFound), ("not_allowed", .notAllowed), ("limit_reached", .limitReached),
        ("capacity_below_going", .capacityBelowGoing), ("invalid_time", .invalidTime),
        ("invalid_text", .invalidText), ("invalid_input", .invalidInput),
        ("not_authenticated", .notAuthenticated), ("suspended", .suspended),
        ("email_not_allowed", .emailNotAllowed),
        ("pending_approval", .pendingApproval),
        ("rate_limited", .rateLimited), ("invalid_invite", .invalidInvite),
    ])
    func serverCodesMap(code: String, error: DomainError) {
        #expect(DomainError(serverCode: code) == error)
        #expect(!error.message.isEmpty)
    }

    @Test func unknownCodeIsKept() {
        #expect(DomainError(serverCode: "brand_new") == .unknown("brand_new"))
    }

    @Test func builtInActivitiesAreTheFiveSports() {
        #expect(Activity.builtIn.map(\.slug) == ["basketball", "tennis", "soccer", "volleyball", "padel"])
    }

    @Test func namesShowAsFirstNameLastInitial() {
        #expect(MockFixtures.alex.displayName == "Alex R.")
        #expect(MockFixtures.alex.initials == "AR")
    }

    @Test func fixturesCoverEveryDetailState() async throws {
        let backend = MockBackend()
        let expected: [(UUID, GameStatus)] = [
            (MockFixtures.GameID.open, .open), (MockFixtures.GameID.full, .full),
            (MockFixtures.GameID.going, .going), (MockFixtures.GameID.hosting, .hosting),
            (MockFixtures.GameID.ended, .ended), (MockFixtures.GameID.cancelled, .cancelled),
        ]
        for (id, status) in expected {
            let game = try await backend.fetchGame(id: id)
            #expect(game.status(now: backend.now) == status)
        }
    }

    @Test func bumpLastsTwoHours() async throws {
        let backend = MockBackend()
        let game = try await backend.fetchGame(id: MockFixtures.GameID.bumped)
        #expect(game.isBumped(now: backend.now))
        #expect(!game.isBumped(now: backend.now.addingTimeInterval(2 * 3600)))
    }
}

@MainActor
struct MockGameRulesTests {
    let backend = MockBackend()

    private func draft(
        title: String = "Evening hoops", minutes: Double = 120, capacity: Int = 6, meetPoint: String? = nil
    ) -> GameDraft {
        GameDraft(
            activity: MockFixtures.activity("basketball"), title: title,
            startsAt: backend.now.addingTimeInterval(minutes * 60), durationMinutes: 60,
            capacity: capacity, place: MockFixtures.Places.basketballCourts, meetPoint: meetPoint
        )
    }

    /// Full games stay on the map, greyed out, so a busy campus doesn't look empty.
    @Test func mapHidesCancelledAndEndedButKeepsFull() async throws {
        let ids = try await backend.fetchMapGames().map(\.id)
        #expect(ids.contains(MockFixtures.GameID.open))
        #expect(ids.contains(MockFixtures.GameID.full))
        #expect(!ids.contains(MockFixtures.GameID.ended))
        #expect(!ids.contains(MockFixtures.GameID.cancelled))
        #expect(ids.first == MockFixtures.GameID.bumped)
    }

    @Test func joinTakesASpotAndIsIdempotent() async throws {
        let joined = try await backend.joinGame(id: MockFixtures.GameID.open)
        #expect(joined.myRole == .player)
        #expect(joined.goingCount == 3)
        let again = try await backend.joinGame(id: MockFixtures.GameID.open)
        #expect(again.goingCount == 3)
    }

    @Test func losingTheLastSpotRaceIsFull() async throws {
        backend.fillGame(id: MockFixtures.GameID.lastSpot)
        await #expect(throws: DomainError.full) {
            try await backend.joinGame(id: MockFixtures.GameID.lastSpot)
        }
    }

    @Test func joinRejectsCancelledAndEnded() async throws {
        await #expect(throws: DomainError.cancelled) { try await backend.joinGame(id: MockFixtures.GameID.cancelled) }
        await #expect(throws: DomainError.notFound) { try await backend.joinGame(id: UUID()) }
        backend.now = backend.now.addingTimeInterval(24 * 3600)
        await #expect(throws: DomainError.ended) { try await backend.joinGame(id: MockFixtures.GameID.open) }
    }

    @Test func hostJoiningOwnGameIsANoOp() async throws {
        let game = try await backend.joinGame(id: MockFixtures.GameID.hosting)
        #expect(game.myRole == .host)
        #expect(game.goingCount == 3)
    }

    @Test func leavingAFullGameBumpsIt() async throws {
        let id = MockFixtures.GameID.lastSpot
        _ = try await backend.joinGame(id: id)
        let left = try await backend.leaveGame(id: id)
        #expect(left.goingCount == 3)
        #expect(left.repostedAt == backend.now)
    }

    @Test func leavingWithSpotsLeftDoesNotBump() async throws {
        let left = try await backend.leaveGame(id: MockFixtures.GameID.going)
        #expect(left.repostedAt == nil)
    }

    @Test func hostCannotLeave() async throws {
        await #expect(throws: DomainError.notAllowed) { try await backend.leaveGame(id: MockFixtures.GameID.hosting) }
    }

    @Test func createEnforcesFormRules() async throws {
        await #expect(throws: DomainError.invalidInput) { try await backend.createGame(draft(title: "  ")) }
        await #expect(throws: DomainError.invalidInput) { try await backend.createGame(draft(capacity: 23)) }
        await #expect(throws: DomainError.invalidText) { try await backend.createGame(draft(title: "pinche game")) }
        await #expect(throws: DomainError.invalidTime) { try await backend.createGame(draft(minutes: -5)) }
        await #expect(throws: DomainError.invalidTime) { try await backend.createGame(draft(minutes: 7 * 24 * 60)) }
    }

    @Test func hostingLimitIsThreeUpcoming() async throws {
        // The fixtures already host one upcoming game.
        _ = try await backend.createGame(draft())
        _ = try await backend.createGame(draft())
        await #expect(throws: DomainError.limitReached) { try await backend.createGame(draft()) }
    }

    @Test func updateIsHostOnlyAndKeepsPlayersAboveGoing() async throws {
        let theirs = try await backend.fetchGame(id: MockFixtures.GameID.open)
        await #expect(throws: DomainError.notAllowed) { try await backend.updateGame(id: theirs.id, GameDraft(theirs)) }

        var mine = GameDraft(try await backend.fetchGame(id: MockFixtures.GameID.hosting))
        mine.capacity = 2
        await #expect(throws: DomainError.capacityBelowGoing) {
            try await backend.updateGame(id: MockFixtures.GameID.hosting, mine)
        }
    }

    @Test func raisingCapacityOnAFullGameBumpsIt() async throws {
        let id = MockFixtures.GameID.hosting
        backend.fillGame(id: id)
        var edit = GameDraft(try await backend.fetchGame(id: id))
        edit.capacity = 12
        let updated = try await backend.updateGame(id: id, edit)
        #expect(updated.repostedAt == backend.now)
    }

    /// A host can fix the meet-up spot once the game has started; the time isn't re-checked.
    @Test func meetUpEditWorksDuringAGame() async throws {
        let id = MockFixtures.GameID.hosting
        var edit = GameDraft(try await backend.fetchGame(id: id))
        backend.now = edit.startsAt.addingTimeInterval(600)
        edit.meetPoint = "South gate"
        let updated = try await backend.updateGame(id: id, edit)
        #expect(updated.meetPoint == "South gate")
        #expect(updated.materialChangeAt == backend.now)
    }

    @Test func cancelIsSoftAndIdempotent() async throws {
        let id = MockFixtures.GameID.hosting
        let cancelled = try await backend.cancelGame(id: id)
        #expect(cancelled.status(now: backend.now) == .cancelled)
        _ = try await backend.cancelGame(id: id)
        #expect(try await backend.fetchGame(id: id).isCancelled)
    }

    @Test func activityLogKeepsPeopleWhoLeft() async throws {
        let id = MockFixtures.GameID.open
        _ = try await backend.joinGame(id: id)
        _ = try await backend.leaveGame(id: id)
        let kinds = try await backend.fetchActivity(gameID: id).map(\.kind)
        #expect(kinds.suffix(2) == [.joined, .left])
    }

    // MARK: Join lockout

    /// Joins and leaves `id` right away, `times` times: a strike each.
    private func cheese(_ id: UUID, times: Int) async throws {
        for _ in 0..<times {
            _ = try await backend.joinGame(id: id)
            _ = try await backend.leaveGame(id: id)
        }
    }

    @Test func quickLeavesPastThreeLockJoining() async throws {
        let id = MockFixtures.GameID.open
        try await cheese(id, times: 3)
        #expect(backend.joinStrikes == 3)
        #expect(try await backend.fetchMyProfile()?.joinLockedUntil == nil)
        #expect(try await backend.fetchMyProfile()?.joinStrikes == 3)

        try await cheese(id, times: 1)
        let profile = try await backend.fetchMyProfile()
        #expect(profile?.joinLockedUntil == backend.now.addingTimeInterval(5 * 60))
        await #expect(throws: DomainError.joinLocked) { try await backend.joinGame(id: id) }
        // Five minutes later it opens again; the next quick leave locks for 15.
        backend.now = backend.now.addingTimeInterval(5 * 60 + 1)
        try await cheese(id, times: 1)
        #expect(backend.joinLockedUntil == backend.now.addingTimeInterval(15 * 60))
    }

    @Test func slowCancelledAndChangedLeavesAreNotStrikes() async throws {
        // A plan that's still on after two hours.
        let later = try #require(try await backend.fetchMapGames().first {
            !$0.isFull && $0.myRole == nil && $0.endsAt > backend.now.addingTimeInterval(JoinLockout.strikeWindow + 3600)
        })
        _ = try await backend.joinGame(id: later.id)
        backend.now = backend.now.addingTimeInterval(JoinLockout.strikeWindow + 60)
        _ = try await backend.leaveGame(id: later.id)
        #expect(backend.joinStrikes == 0, "two hours after joining")
        let id = try #require(try await backend.fetchMapGames().first { !$0.isFull && $0.myRole == nil }?.id)

        _ = try await backend.joinGame(id: id)
        backend.cancelAsHost(id: id)
        _ = try await backend.leaveGame(id: id)
        #expect(backend.joinStrikes == 0, "a cancelled plan")
    }

    @Test func aDayWithoutAStrikeStartsOver() async throws {
        try await cheese(MockFixtures.GameID.open, times: 4)
        backend.now = backend.now.addingTimeInterval(JoinLockout.resetAfter + 60)
        #expect(try await backend.fetchMyProfile()?.joinStrikes == 0)
        #expect(try await backend.fetchMyProfile()?.joinLockedUntil == nil)
        backend.addJoinStrike()
        #expect(backend.joinStrikes == 1)
        #expect(backend.joinLockedUntil == nil || backend.joinLockedUntil! <= backend.now)
    }

    @Test func nextErrorSimulatesOffline() async throws {
        backend.nextError = .offline
        await #expect(throws: DomainError.offline) { try await backend.fetchMapGames() }
        #expect(try await backend.fetchMapGames().isEmpty == false)
    }
}

@MainActor
struct MockSafetyTests {
    let backend = MockBackend()

    @Test func blockHidesGamesAndNames() async throws {
        try await backend.block(userID: MockFixtures.alex.id)
        let ids = try await backend.fetchMapGames().map(\.id)
        #expect(!ids.contains(MockFixtures.GameID.open))
        await #expect(throws: DomainError.notFound) { try await backend.fetchGame(id: MockFixtures.GameID.open) }

        let who = try await backend.fetchAttendees(gameID: MockFixtures.GameID.hosting)
        #expect(!who.map(\.id).contains(MockFixtures.alex.id))
        // A host/player block removes the player's active RSVP and frees the actual spot.
        let hosted = try await backend.fetchGame(id: MockFixtures.GameID.hosting)
        #expect(hosted.goingCount == 2)
    }

    @Test func joiningAGameWithSomeoneBlockedFails() async throws {
        try await backend.block(userID: MockFixtures.ricardo.id)
        let game = try await backend.fetchGame(id: MockFixtures.GameID.open)
        #expect(game.hasBlockedAttendee)
        await #expect(throws: DomainError.blocked) { try await backend.joinGame(id: game.id) }
    }

    /// Settings › Blocked people must still show names RLS hides everywhere else.
    @Test func blockedPeopleListsNamesAndUnblockRestores() async throws {
        try await backend.block(userID: MockFixtures.alex.id)
        try await backend.block(userID: MockFixtures.priya.id)
        #expect(try await backend.fetchBlockedPeople().map(\.firstName) == ["Priya", "Alex"])

        try await backend.unblock(userID: MockFixtures.alex.id)
        #expect(try await backend.fetchMapGames().map(\.id).contains(MockFixtures.GameID.open))
    }

    /// `guest_games` has no viewer, so a block doesn't change it, and it never names anyone.
    @Test func guestGamesIgnoreBlocksAndHideNames() async throws {
        try await backend.block(userID: MockFixtures.alex.id)
        backend.endSession(expired: false)
        let guest = try await backend.fetchGuestGames(campus: MockFixtures.tec.id)
        #expect(guest.contains { $0.id == MockFixtures.GameID.open })
        #expect(guest.allSatisfy { $0.host.isHidden && $0.notes == nil && $0.meetPoint == nil })
        #expect(try await backend.fetchGuestGames(campus: MockFixtures.otherCampus.id).isEmpty)
    }

    /// Signed out, a campus's map has its in-person plans; online ones, from every campus, come from
    /// `guest_online_games`, nameless too.
    @Test func guestsBrowseOnlinePlansApart() async throws {
        let backend = MockBackend(state: .signedOut(expired: false), esports: true)
        let campus = try await backend.fetchGuestGames(campus: MockFixtures.tec.id)
        let online = try await backend.fetchGuestOnlineGames()
        #expect(!campus.contains { $0.place.isVirtual })
        #expect(!online.isEmpty)
        #expect(online.allSatisfy { $0.place.isVirtual && $0.host.isHidden && $0.notes == nil })
        #expect(Set(online.compactMap(\.hostCity)).count > 1)
    }

    @Test func cannotBlockYourself() async throws {
        await #expect(throws: DomainError.invalidInput) { try await backend.block(userID: backend.me.id) }
    }

    @Test func reportsAreRecorded() async throws {
        try await backend.report(.game(MockFixtures.GameID.open), reason: .spam, note: nil)
        #expect(backend.reports.count == 1)
    }

    @Test func feedbackIsRecordedTrimmed() async throws {
        try await backend.sendFeedback(.idea, message: "  Filter by time  ", appVersion: "1.0 (1)", device: nil)
        #expect(backend.feedback.map(\.message) == ["Filter by time"])
        await #expect(throws: DomainError.invalidInput) {
            try await backend.sendFeedback(.bug, message: "   ", appVersion: nil, device: nil)
        }
    }
}

@MainActor
struct MockAuthTests {
    private let input = ProfileInput(
        firstName: "Emilio", lastName: "Garza", gradYear: 2029, interests: [MockFixtures.activity("padel")]
    )

    @Test func newStudentWalksThroughOnboarding() async throws {
        let auth = MockBackend(state: .signedOut(expired: false))
        try await auth.signIn(at: MockFixtures.tec)
        #expect(auth.state == .needsProfile)
        try await auth.completeProfile(input)
        #expect(auth.state == .needsGuidelines)
        try await auth.acceptGuidelines()
        #expect(auth.state == .signedIn(userID: auth.me.id))
        #expect(try await auth.fetchMyProfile()?.summary.displayName == "Emilio G.")
    }

    @Test func closingTheWebSheetIsNotAFailure() async throws {
        let auth = MockBackend(state: .signedOut(expired: false))
        auth.cancelsNextSignIn = true
        try await auth.signIn(at: MockFixtures.tec)
        #expect(auth.state == .signedOut(expired: false))
    }

    /// The hook checks the account that signed in, not the school picked in the app.
    @Test func otherDomainsAreRefused() async throws {
        let auth = MockBackend(state: .signedOut(expired: false))
        auth.schoolAccountEmail = "someone@gmail.com"
        await #expect(throws: DomainError.emailNotAllowed) { try await auth.signIn(at: MockFixtures.tec) }
        #expect(auth.state == .signedOut(expired: false))
    }

    /// N36, N39: a school address signs up with a password, enters the emailed code, and waits for the team.
    @Test func passwordSignUpWaitsForApproval() async throws {
        let auth = MockBackend(state: .signedOut(expired: false))
        await #expect(throws: DomainError.emailNotAllowed) { try await auth.signUp(email: "someone@gmail.com", password: "long-enough") }
        #expect(auth.state == .signedOut(expired: false))

        try await auth.signUp(email: "A0123@tec.mx", password: "long-enough")
        #expect(auth.state == .signedOut(expired: false))
        await #expect(throws: DomainError.emailNotVerified) { try await auth.signIn(email: "a0123@tec.mx", password: "long-enough") }
        await #expect(throws: DomainError.invalidCode) { try await auth.verifyEmail("a0123@tec.mx", code: "000000") }
        try await auth.verifyEmail("a0123@tec.mx", code: MockFixtures.emailCode)
        #expect(auth.state == .pendingApproval)
        await #expect(throws: DomainError.pendingApproval) { try await auth.completeProfile(input) }
        await #expect(throws: DomainError.emailTaken) { try await auth.signUp(email: "a0123@tec.mx", password: "another-one") }

        // Still waiting after signing out and back in.
        try await auth.signOut()
        await #expect(throws: DomainError.invalidCredentials) { try await auth.signIn(email: "a0123@tec.mx", password: "wrong") }
        try await auth.signIn(email: "a0123@tec.mx", password: "long-enough")
        #expect(auth.state == .pendingApproval)
        try await auth.refreshStatus()
        #expect(auth.state == .pendingApproval)

        auth.approveSignUp()
        try await auth.refreshStatus()
        #expect(auth.state == .needsProfile)
        try await auth.completeProfile(input)
        try await auth.acceptGuidelines()
        try await auth.signOut()
        try await auth.signIn(email: "a0123@tec.mx", password: "long-enough")
        #expect(auth.state == .signedIn(userID: auth.me.id))
    }

    @Test func reviewAccountUsesAPassword() async throws {
        let auth = MockBackend(state: .signedOut(expired: false))
        await #expect(throws: DomainError.invalidCredentials) {
            try await auth.signIn(email: MockFixtures.reviewEmail, password: "nope")
        }
        await #expect(throws: DomainError.invalidCredentials) {
            try await auth.signIn(email: "a0123@tec.mx", password: MockFixtures.reviewPassword)
        }
        try await auth.signIn(email: MockFixtures.reviewEmail, password: MockFixtures.reviewPassword)
        #expect(auth.state == .signedIn(userID: auth.me.id))
    }

    @Test func profileNeedsAnInterestAndFriendlyNames() async throws {
        let auth = MockBackend(state: .needsProfile)
        var noSports = input
        noSports.interests = []
        await #expect(throws: DomainError.invalidInput) { try await auth.completeProfile(noSports) }
        var rude = input
        rude.firstName = "Pendejo"
        await #expect(throws: DomainError.invalidText) { try await auth.completeProfile(rude) }
    }

    @Test func suspendedAccountsCannotWrite() async throws {
        let auth = MockBackend()
        auth.suspend()
        #expect(auth.state == .suspended)
        await #expect(throws: DomainError.suspended) { try await auth.joinGame(id: MockFixtures.GameID.open) }
    }

    @Test func expiredSessionIsTold() async throws {
        let auth = MockBackend()
        auth.endSession(expired: true)
        #expect(auth.state == .signedOut(expired: true))
        await #expect(throws: DomainError.notAuthenticated) { try await auth.joinGame(id: MockFixtures.GameID.open) }
    }

    @Test func deleteAccountRemovesHostedAndFreesJoined() async throws {
        let auth = MockBackend()
        try await auth.deleteAccount()
        #expect(auth.state == .signedOut(expired: false))
        #expect(!auth.games.contains { $0.id == MockFixtures.GameID.hosting })
        #expect(!auth.games.contains { $0.host.id == auth.me.id })
        #expect(auth.games.first { $0.id == MockFixtures.GameID.going }?.goingCount == 4)
        #expect(auth.profile == nil)
    }
}

@MainActor
struct CampusTests {
    @Test func mapFallbackIsFifteenKilometersFromYourCampus() {
        let tec = MockFixtures.tec
        #expect(tec.isNearby(tec.center))
        #expect(tec.isNearby(.init(latitude: 25.72, longitude: -100.31))) // north Monterrey, ~8 km
        #expect(!tec.isNearby(.init(latitude: 37.33, longitude: -122.01))) // Cupertino: App Review
    }

    @Test func launchCampusIsData() async throws {
        let auth = MockBackend(state: .signedOut(expired: false))
        auth.schoolAccountEmail = "a@uanl.edu.mx"
        await #expect(throws: DomainError.emailNotAllowed) { try await auth.signIn(at: MockFixtures.otherCampus) }

        // Tec doesn't work out: the campus changes on the server, with no app change.
        var closedTec = MockFixtures.tec
        closedTec.signupEnabled = false
        auth.universities = [MockFixtures.otherCampus, closedTec]
        auth.schoolAccountEmail = "a0123@tec.mx"
        await #expect(throws: DomainError.emailNotAllowed) { try await auth.signIn(at: closedTec) }

        auth.schoolAccountEmail = "a@uanl.edu.mx"
        try await auth.signIn(at: MockFixtures.otherCampus)
        try await auth.completeProfile(ProfileInput(
            firstName: "Ana", lastName: "Solis", gradYear: 2028, interests: [MockFixtures.activity("soccer")]
        ))
        #expect(try await auth.fetchMyProfile()?.university == MockFixtures.otherCampus)
    }

    /// Closing a campus stops new sign-ups, not the people already there: the hook only runs for new users.
    @Test func existingAccountsSurviveTheirCampusClosing() async throws {
        let auth = MockBackend()
        var closedTec = MockFixtures.tec
        closedTec.signupEnabled = false
        auth.universities = [MockFixtures.otherCampus, closedTec]
        auth.endSession(expired: true)

        try await auth.signIn(at: closedTec)
        #expect(auth.state == .signedIn(userID: auth.me.id))
        #expect(try await auth.fetchMyProfile()?.university == MockFixtures.tec)
    }

    @Test func domainMatchIsExact() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        for email in ["a@mail.tec.mx", "tec.mx"] {
            auth.schoolAccountEmail = email
            await #expect(throws: DomainError.emailNotAllowed) { try await auth.signIn(at: MockFixtures.tec) }
        }
    }

    @Test func reviewAccountLandsOnTheDemoCampus() async throws {
        let auth = MockBackend(state: .signedOut(expired: false))
        try await auth.signIn(email: MockFixtures.reviewEmail, password: MockFixtures.reviewPassword)
        #expect(try await auth.fetchMyProfile()?.university == MockFixtures.demoCampus)
        #expect(try await auth.fetchUniversities() == [MockFixtures.tec])
    }

    @Test func onboardingCopyFollowsTheCampus() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        auth.schoolAccountEmail = "someone@gmail.com"
        let other = OnboardingViewModel(auth: auth, catalog: auth, campus: MockFixtures.otherCampus)
        other.selectedSchool = MockFixtures.otherCampus
        await other.continueWithSchool()
        #expect(other.signInError == "masUNO is just for UANL students right now. Use your UANL school account.")

        let generic = OnboardingViewModel(auth: auth, catalog: auth)
        generic.selectedSchool = MockFixtures.tec
        await generic.continueWithSchool()
        #expect(generic.signInError == "masUNO isn't open at your school yet.")
    }

    @Test func storeRemembersTheCampusForOfflineLaunches() async {
        let backend = MockBackend()
        let defaults = UserDefaults(suiteName: "CampusTests.\(UUID().uuidString)")!
        let first = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend, defaults: defaults)
        await first.load()
        #expect(first.campus == MockFixtures.tec)

        let offline = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend, defaults: defaults)
        #expect(offline.campus == MockFixtures.tec)

        offline.reset()
        let afterSignOut = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend, defaults: defaults)
        #expect(afterSignOut.campus == nil)
    }
}

@MainActor
struct GuestBrowsingTests {
    /// The guest choice is kept in defaults, so each test gets its own.
    private static func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "GuestBrowsingTests.app.\(UUID().uuidString)")!
    }

    private func store(_ backend: MockBackend) -> GameStore {
        GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
                  defaults: Self.freshDefaults())
    }

    @Test func aGuestWhoComesBackLandsOnTheMapAgain() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let defaults = Self.freshDefaults()
        let first = AppViewModel(auth: auth, catalog: auth, defaults: defaults)
        await first.browseAsGuest(campus: MockFixtures.tec, store: store(auth))

        let relaunched = AppViewModel(auth: auth, catalog: auth, defaults: defaults)
        let fresh = store(auth)
        await relaunched.start()
        #expect(relaunched.session == .guest)
        await relaunched.resumeGuestBrowsing(store: fresh)
        #expect(fresh.isGuest)
        #expect(!fresh.mapGames().isEmpty)
    }

    @Test func goingToSignUpOrSigningInForgetsTheGuestChoice() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let defaults = Self.freshDefaults()
        let app = AppViewModel(auth: auth, catalog: auth, defaults: defaults)
        let games = store(auth)
        await app.browseAsGuest(campus: MockFixtures.tec, store: games)
        app.endGuestBrowsing(resume: .signUp, store: games)
        #expect(AppViewModel(auth: auth, catalog: auth, defaults: defaults).session == .onboarding)

        // A guest choice left behind never outranks an account.
        await app.browseAsGuest(campus: MockFixtures.tec, store: games)
        let signedIn = MockBackend()
        let relaunched = AppViewModel(auth: signedIn, catalog: signedIn, defaults: defaults)
        await relaunched.start()
        #expect(relaunched.session == .signedIn)
        #expect(!relaunched.isBrowsingAsGuest)
    }

    @Test func aGuestWhoseCampusClosedStartsAtWelcome() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let defaults = Self.freshDefaults()
        await AppViewModel(auth: auth, catalog: auth, defaults: defaults).browseAsGuest(campus: MockFixtures.tec, store: store(auth))

        var closed = MockFixtures.tec
        closed.signupEnabled = false
        auth.universities = [closed]
        let relaunched = AppViewModel(auth: auth, catalog: auth, defaults: defaults)
        await relaunched.start()
        #expect(relaunched.session == .onboarding)
    }

    @Test func aGuestSeesBlankCirclesNotACount() {
        let world = MockFixtures.world(now: .now)
        var game = world.games[0]
        game.host = .hidden
        let lineup = Lineup(game: game, attendees: [], me: nil)
        #expect(lineup.people.isEmpty)
        #expect(lineup.unlisted == game.goingCount)
        #expect(lineup.accessibilityLabel.contains("\(game.goingCount) going"))
    }

    @Test func someoneInLineCanBrowseAndGoBackToTheLine() async {
        let auth = MockBackend(state: .pendingApproval)
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        let games = store(auth)
        #expect(app.session == .onboarding)
        await app.browseAsGuest(campus: MockFixtures.tec, store: games)
        #expect(app.session == .guest)
        #expect(app.isWaitingInLine)
        app.endGuestBrowsing(store: games)
        #expect(app.session == .onboarding)
        #expect(OnboardingViewModel(auth: auth, catalog: auth).path == [.pending])
    }

    @Test func allSetHoldsTheMapUntilGoToTheMap() {
        let auth = MockBackend()
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        #expect(app.session == .signedIn)
        app.holdOnboarding(true)
        #expect(app.session == .onboarding)
        app.holdOnboarding(false)
        #expect(app.session == .signedIn)
    }

    @Test func aKeptPracticePlanOpensOnceTheMapIsUp() {
        let auth = MockBackend()
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        let plan = PracticeRound.suggestedPlan(for: MockFixtures.activity("basketball"))
        app.holdOnboarding(true)
        app.keepPracticePlan(plan)
        app.openPracticePlanIfKept()
        #expect(app.sheet == nil, "Not while You're all set is up")
        app.holdOnboarding(false)
        app.openPracticePlanIfKept()
        #expect(app.sheet == .practicePlan(plan))
        app.sheet = nil
        app.openPracticePlanIfKept()
        #expect(app.sheet == nil, "Once")
    }

    @Test func browseAsGuestShowsTheMapSession() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        let store = GameStore(games: auth, profiles: auth, safety: auth, chat: auth, catalog: auth,
                              defaults: UserDefaults(suiteName: "GuestBrowsingTests.\(UUID().uuidString)")!)
        #expect(app.session == .onboarding)
        await app.browseAsGuest(campus: MockFixtures.tec, store: store)
        #expect(app.session == .guest)
        #expect(store.isGuest)
        let games = store.mapGames()
        #expect(!games.isEmpty)
        #expect(games.allSatisfy { $0.hidesPeople })
    }

    @Test func endingGuestBrowseOpensSignUpOrSignIn() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        let store = GameStore(games: auth, profiles: auth, safety: auth, chat: auth, catalog: auth,
                              defaults: UserDefaults(suiteName: "GuestBrowsingEnd.\(UUID().uuidString)")!)
        await app.browseAsGuest(campus: MockFixtures.tec, store: store)
        app.requireAccount(.join)
        #expect(app.accountPrompt == .join)
        app.endGuestBrowsing(resume: .signUp, store: store)
        #expect(app.session == .onboarding)
        #expect(app.onboardingResume == .signUp)
        #expect(!store.isGuest)
        #expect(app.accountPrompt == nil)

        let onboarding = OnboardingViewModel(auth: auth, catalog: auth, campus: MockFixtures.tec)
        onboarding.applyResume(.signIn)
        #expect(onboarding.path == [.signIn])
    }

    @Test func welcomeBrowseAsGuestUsesTheLaunchCampus() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        let store = GameStore(games: auth, profiles: auth, safety: auth, chat: auth, catalog: auth,
                              defaults: UserDefaults(suiteName: "GuestWelcome.\(UUID().uuidString)")!)
        let onboarding = OnboardingViewModel(auth: auth, catalog: auth, campus: MockFixtures.tec)
        await onboarding.browseAsGuest(app: app, store: store)
        #expect(app.session == .guest)
        #expect(onboarding.guestBrowseError == nil)
    }

    @Test func severalOpenCampusesAskWhichOne() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        auth.universities = [MockFixtures.tec, MockFixtures.otherCampus]
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        let games = store(auth)
        let onboarding = OnboardingViewModel(auth: auth, catalog: auth)
        await onboarding.browseAsGuest(app: app, store: games)
        #expect(onboarding.path == [.guestCampus])
        #expect(app.session == .onboarding)
        #expect(onboarding.guestBrowseError == nil)

        await onboarding.loadSchools()
        onboarding.guestCampusChoice = MockFixtures.otherCampus
        await onboarding.startGuestBrowsing(app: app, store: games)
        #expect(app.session == .guest)
        #expect(app.guestCampus?.id == MockFixtures.otherCampus.id)
        #expect(games.campus?.id == MockFixtures.otherCampus.id)
    }

    @Test func oneOpenCampusGoesStraightIn() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        let onboarding = OnboardingViewModel(auth: auth, catalog: auth)
        await onboarding.browseAsGuest(app: app, store: store(auth))
        #expect(onboarding.path.isEmpty)
        #expect(app.guestCampus?.id == MockFixtures.tec.id)
    }

    @Test func browsingAnotherCampusEndsTheGuestSessionAndAsksAgain() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        auth.universities = [MockFixtures.tec, MockFixtures.otherCampus]
        let defaults = Self.freshDefaults()
        let app = AppViewModel(auth: auth, catalog: auth, defaults: defaults)
        let games = store(auth)
        await app.start()
        #expect(app.canSwitchGuestCampus)
        await app.browseAsGuest(campus: MockFixtures.tec, store: games)

        app.endGuestBrowsing(resume: .guestCampus, store: games)
        #expect(app.session == .onboarding)
        #expect(!games.isGuest)
        #expect(app.onboardingResume == .guestCampus)

        let onboarding = OnboardingViewModel(auth: auth, catalog: auth)
        onboarding.applyResume(.guestCampus)
        #expect(onboarding.path == [.guestCampus])
    }

    @Test func oneOpenCampusOffersNoSwitch() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        let app = AppViewModel(auth: auth, catalog: auth, defaults: Self.freshDefaults())
        await app.start()
        #expect(!app.canSwitchGuestCampus)
    }

    @Test func aRelaunchRestoresTheChosenCampus() async {
        let auth = MockBackend(state: .signedOut(expired: false))
        auth.universities = [MockFixtures.tec, MockFixtures.otherCampus]
        let defaults = Self.freshDefaults()
        await AppViewModel(auth: auth, catalog: auth, defaults: defaults)
            .browseAsGuest(campus: MockFixtures.otherCampus, store: store(auth))

        let relaunched = AppViewModel(auth: auth, catalog: auth, defaults: defaults)
        await relaunched.start()
        #expect(relaunched.session == .guest)
        #expect(relaunched.guestCampus?.id == MockFixtures.otherCampus.id)
    }
}

@MainActor
struct OnboardingFlowTests {
    private func model(_ state: AuthState = .signedOut(expired: false)) -> (OnboardingViewModel, MockBackend) {
        let auth = MockBackend(state: state)
        return (OnboardingViewModel(auth: auth, catalog: auth, campus: MockFixtures.tec), auth)
    }

    @Test func newStudentGoesThroughFindYourSchoolToTheProfile() async {
        let (model, auth) = model()
        #expect(model.path.isEmpty)
        model.findMySchool()
        #expect(model.path == [.findSchool])

        await model.loadSchools()
        #expect(model.selectedSchool == MockFixtures.tec)
        await model.continueWithSchool()
        #expect(auth.state == .needsProfile)
        #expect(model.path == [.findSchool, .about])
        #expect(model.firstName == "Emilio")
        #expect(model.lastName == "Garza")
    }

    @Test func oneSchoolIsPickedForYouButSeveralAreNot() async {
        let (model, auth) = model()
        auth.universities = [MockFixtures.tec, MockFixtures.otherCampus]
        await model.loadSchools()
        #expect(model.selectedSchool == nil)
        await model.continueWithSchool()
        #expect(auth.state == .signedOut(expired: false))
    }

    @Test func searchMatchesNameShortNameAndDomainIgnoringAccents() async {
        let (model, auth) = model()
        auth.universities = [MockFixtures.tec, MockFixtures.otherCampus]
        await model.loadSchools()
        model.schoolSearch = "monterréy"
        #expect(model.filteredSchools == [MockFixtures.tec])
        model.schoolSearch = "uanl"
        #expect(model.filteredSchools == [MockFixtures.otherCampus])
        model.schoolSearch = "tec.mx"
        #expect(model.filteredSchools == [MockFixtures.tec])
        model.schoolSearch = "  "
        #expect(model.filteredSchools.count == 2)
    }

    @Test func closingTheWebSheetStaysOnFindYourSchool() async {
        let (model, auth) = model()
        model.path = [.findSchool]
        model.selectedSchool = MockFixtures.tec
        auth.cancelsNextSignIn = true
        await model.continueWithSchool()
        #expect(model.path == [.findSchool])
        #expect(model.signInError == nil)
    }

    @Test func schoolListFailureOffersARetry() async {
        let (model, auth) = model()
        auth.nextError = .offline
        await model.loadSchools()
        #expect(model.schoolsFailedToLoad)
        await model.loadSchools()
        #expect(!model.schoolsFailedToLoad)
        #expect(model.schools == [MockFixtures.tec])
    }

    @Test func comingBackPicksUpWhereTheSessionIs() {
        #expect(model(.signedOut(expired: false)).0.path.isEmpty)
        #expect(model(.signedOut(expired: true)).0.path == [.signIn])
        #expect(model(.needsEmailVerification(email: "a0123@tec.mx")).0.path == [.verifyEmail])
        #expect(model(.needsEmailVerification(email: "a0123@tec.mx")).0.codeEmail == "a0123@tec.mx")
        #expect(model(.pendingApproval).0.path == [.pending])
        #expect(model(.needsProfile).0.path == [.about])
        #expect(model(.needsProfile).0.firstName == "Emilio")
        #expect(model(.needsGuidelines).0.path == [.guidelines])
    }

    @Test func reviewAccountSignsInWithAPassword() async {
        let (model, auth) = model()
        model.email = " \(MockFixtures.reviewEmail.uppercased()) "
        model.password = MockFixtures.reviewPassword
        await model.submitSignIn()
        #expect(auth.state == .signedIn(userID: auth.me.id))

        let (wrong, _) = self.model()
        wrong.email = MockFixtures.reviewEmail
        wrong.password = "nope"
        await wrong.submitSignIn()
        #expect(wrong.signInError == "That email and password don't match.")
    }

    /// N36: Skip the tour → Make it official → in line → (approved) → Make it yours.
    @Test func newStudentSignsUpWaitsAndGetsIn() async {
        let (model, auth) = model()
        model.skipTour()
        #expect(model.path == [.signUp])

        model.email = " A0123@Tec.mx "
        model.password = "short"
        await model.signUpWithCode()
        #expect(model.passwordError == "Pick a stronger password: at least 8 characters.")
        #expect(auth.state == .signedOut(expired: false))

        model.password = "long-enough"
        await model.signUpWithCode()
        #expect(model.passwordError == nil)
        #expect(auth.state == .pendingApproval)
        #expect(model.path == [.pending])
        #expect(model.password.isEmpty)

        await model.checkApproval()
        #expect(model.isStillPending)
        #expect(model.path == [.pending])

        auth.approveSignUp()
        await model.checkApproval()
        #expect(auth.state == .needsProfile)
        #expect(model.path == [.about])
    }

    /// 0R: Welcome → What do you play? → How do you want to start? → the pretend plan → Make it official.
    @Test func practiceRoundJoinsAPretendPlanThenMakesItOfficial() {
        let (model, _) = model()
        let basketball = MockFixtures.activity("basketball"), soccer = MockFixtures.activity("soccer")
        model.showHowItWorks()
        #expect(model.path == [.sports])

        model.continueFromSports()
        #expect(model.path == [.sports], "Nothing picked yet")
        model.togglePick(soccer)
        model.togglePick(basketball)
        #expect(model.practiceSport == soccer)
        #expect(model.interests == [soccer, basketball])
        model.togglePick(soccer)
        #expect(model.practiceSport == basketball, "The first pick still on is the practice's")
        model.continueFromSports()
        #expect(model.path == [.sports, .start])

        model.startPractice()
        #expect(model.path == [.sports, .start, .practice(.join)])
        #expect(model.practiceDoneLine == nil)
        model.takePracticeSpot()
        #expect(model.path.last == .practiceJoined)
        #expect(model.practiceDoneLine != nil)
        model.makeItOfficial()
        #expect(model.path.last == .signUp)
        #expect(model.planToPost == nil, "Only Keep this plan keeps a plan")
    }

    @Test func keepThisPlanSavesThePracticePlanForMakeAPlan() {
        let (model, _) = model()
        model.togglePick(MockFixtures.activity("tennis"))
        model.practiceMode = .host
        model.startPractice()
        #expect(model.path == [.practice(.host)])

        var plan = model.currentPracticePlan
        #expect(plan.activity.slug == "tennis")
        #expect(plan.capacity == 4)
        plan.title = "Night doubles"
        plan.capacity = 6
        model.makePracticePlan(plan)
        #expect(model.planToPost == nil)
        model.keepPracticePlan()
        #expect(model.path.last == .signUp)
        #expect(model.planToPost == plan)
    }

    @Test func endingThePracticeGoesBackToHowToStart() {
        let (model, _) = model()
        model.path = [.sports, .start, .practice(.join), .practiceJoined, .practice(.host)]
        model.endPractice()
        #expect(model.path == [.sports, .start])
    }

    @Test func agreeingToTheRulesHoldsOnboardingForAllSet() async {
        let (model, auth) = model(.needsGuidelines)
        var holds: [Bool] = []
        model.holdsOnboarding = { holds.append($0) }
        model.path = [.guidelines]
        await model.agreeToGuidelines()
        #expect(auth.state == .signedIn(userID: auth.me.id))
        #expect(model.path == [.guidelines, .allSet])
        #expect(holds == [true])
        model.finishOnboarding()
        #expect(holds == [true, false])
    }

    @Test func aFailedAgreeLetsGoOfTheHold() async {
        let (model, auth) = model(.needsGuidelines)
        var holds: [Bool] = []
        model.holdsOnboarding = { holds.append($0) }
        auth.nextError = .offline
        await model.agreeToGuidelines()
        #expect(model.guidelinesError != nil)
        #expect(holds == [true, false])
        #expect(!model.path.contains(.allSet))
    }

    @Test func theLineSaysHowManyAreAhead() async {
        let (model, auth) = model()
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        await model.signUpWithCode()
        #expect(auth.state == .pendingApproval)
        await model.loadWaitlistPosition()
        let position = try! #require(model.waitlistPosition)
        let ahead = position - 1
        #expect(model.waitlistAheadLine == (ahead == 0 ? "You're next" : ahead == 1 ? "1 person ahead of you" : "\(ahead) people ahead of you"))
    }

    /// 1.0: Welcome's carousel is the server's catalog, so esports join it once the catalog serves them.
    @Test func welcomeCarouselFollowsTheCatalog() {
        #expect(PracticeRound.welcomeSports(from: []) == PracticeRound.welcomeSports)
        let carousel = PracticeRound.welcomeSports(from: Activity.esports + Activity.builtIn)
        #expect(carousel.map(\.slug) == ["basketball", "tennis", "soccer", "volleyball", "padel", "valorant", "csgo", "league", "gta6",
            "minecraft", "fortnite", "deadlock", "rocketleague", "tekken", "streetfighter", "roblox", "mariokart", "smash", "overwatch", "marvelrivals"])

        var retired = MockFixtures.activity("padel")
        retired.active = false
        #expect(!PracticeRound.welcomeSports(from: Activity.builtIn.filter { $0.slug != "padel" } + [retired]).contains(retired))

        let valorant = MockFixtures.activity("valorant")
        let court = PracticeRound.welcomeCourt(for: valorant)
        #expect(court.capacity == 5)
        #expect(court.people.count == 4)
        #expect(PracticeRound.welcomeCall(for: valorant) == "Need a fifth for Valorant")
        #expect(PracticeRound.suggestedPlan(for: valorant).title == "Valorant night")
    }

    @Test func practicePlansAreOnlyPretend() {
        let soccer = MockFixtures.activity("soccer")
        let now = Date.now
        let join = PracticeRound.joinPlan(for: soccer, campus: MockFixtures.tec, now: now)
        #expect(join.spotsLeft == 8)
        #expect(join.isSoon(now: now))
        #expect(join.place.name == "Tec soccer field")
        let others = PracticeRound.otherPins(besides: soccer, now: now)
        #expect(others.count == 4)
        #expect(!others.contains { $0.plan.activity == soccer })
        let mine = PracticeRound.hostedPlan(PracticeRound.suggestedPlan(for: soccer), campus: nil, now: now)
        #expect(mine.isHostedByMe)
        #expect(mine.startsAt.timeIntervalSince(now) >= 3600)
    }

    @Test func signUpNamesTheCampusWhenTheAddressIsNotAllowed() async {
        let (model, auth) = model()
        model.email = "someone@gmail.com"
        model.password = "long-enough"
        await model.signUpWithCode()
        #expect(model.signUpError == "masUNO is just for Tec students right now. Use your Tec school account.")
        #expect(auth.state == .signedOut(expired: false))
    }

    @Test func waitingStudentCanSignOutAndComeBack() async {
        let (model, auth) = model()
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        await model.signUpWithCode()
        await model.signOutWhilePending()
        #expect(auth.state == .signedOut(expired: false))
        #expect(model.path.isEmpty)

        model.haveAnAccount()
        model.password = "long-enough"
        await model.submitSignIn()
        #expect(model.path == [.pending])
    }

    @Test func nameFromSignInNeverReplacesWhatYouTyped() async {
        let (model, _) = model()
        model.firstName = "Mili"
        model.selectedSchool = MockFixtures.tec
        await model.continueWithSchool()
        #expect(model.firstName == "Mili")
        #expect(model.lastName == "")
    }
}

/// The wire formats in `docs/API.md`, with no server involved.
/// N39: the emailed code at sign-up and for a forgotten password, against the mock (code 123456).
@MainActor
struct EmailCodeTests {
    private func model(_ state: AuthState = .signedOut(expired: false)) -> (OnboardingViewModel, MockBackend) {
        let auth = MockBackend(state: state)
        return (OnboardingViewModel(auth: auth, catalog: auth, campus: MockFixtures.tec), auth)
    }

    private func signedUp() async -> (OnboardingViewModel, MockBackend) {
        let (model, auth) = model()
        model.path = [.signUp]
        model.email = " A0123@Tec.mx "
        model.password = "long-enough"
        await model.submitSignUp()
        return (model, auth)
    }

    @Test func createAccountAsksForTheCodeBeforeAnythingElse() async {
        let (model, auth) = await signedUp()
        #expect(model.path == [.signUp, .verifyEmail])
        #expect(model.codeEmail == "a0123@tec.mx")
        #expect(model.codeSentAt != nil)
        #expect(model.password.isEmpty)
        #expect(auth.state == .signedOut(expired: false))
    }

    @Test func aWrongOrShortCodeSaysSoAndPointsAtTheField() async {
        let (model, auth) = await signedUp()
        model.code = "123"
        await model.submitCode()
        #expect(model.codeError == DomainError.invalidCode.message)
        #expect(auth.state == .signedOut(expired: false))

        model.code = "000000"
        await model.submitCode()
        #expect(model.codeError == DomainError.invalidCode.message)
        #expect(model.firstInvalidField(on: .verifyEmail) == .code)
        #expect(model.errorSummary(on: .verifyEmail) == DomainError.invalidCode.message)
        #expect(model.path == [.signUp, .verifyEmail])
    }

    @Test func theRightCodeJoinsTheWaitlist() async {
        let (model, auth) = await signedUp()
        model.code = MockFixtures.emailCode
        await model.submitCode()
        #expect(model.codeError == nil)
        #expect(model.code.isEmpty)
        #expect(auth.state == .pendingApproval)
        #expect(model.path == [.pending])
    }

    @Test func anInviteCodeFromCreateAccountIsUsedOnceTheEmailIsVerified() async {
        let (model, auth) = model()
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        model.inviteCode = "play-4nwe"
        await model.submitSignUp()
        #expect(model.inviteCode == "play-4nwe")
        model.code = MockFixtures.emailCode
        await model.submitCode()
        #expect(auth.state == .needsProfile)
        #expect(model.path == [.about])
        #expect(model.inviteCode.isEmpty)
    }

    @Test func withSignUpOpenTheCodeIsEnoughToGetIn() async {
        let (model, auth) = model()
        auth.autoApprovesSignUps = true
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        await model.signUpWithCode()
        #expect(auth.state == .needsProfile)
        #expect(model.path == [.about])
        #expect(model.firstName == "Emilio")
    }

    @Test func aNewCodeWaitsAMinute() async {
        let (model, _) = await signedUp()
        await model.resendCode()
        #expect(model.codeError == DomainError.tooManyAttempts.message)
        let sent = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(model.secondsUntilResend(at: sent.addingTimeInterval(0.5), sentAt: sent) == 60)
        #expect(model.secondsUntilResend(at: sent.addingTimeInterval(30), sentAt: sent) == 30)
        #expect(model.secondsUntilResend(at: sent.addingTimeInterval(60), sentAt: sent) == 0)
        #expect(model.secondsUntilResend(at: sent, sentAt: nil) == 0)
    }

    @Test func aNewCodeAfterTheMinuteSaysWhereItWent() async {
        let (model, auth) = await signedUp()
        auth.now = auth.now.addingTimeInterval(61)
        await model.resendCode()
        #expect(model.codeError == nil)
        #expect(model.codeNotice == "We sent a new code to a0123@tec.mx.")
    }

    @Test func signingInBeforeTheCodeOpensTheCodeStep() async {
        let (first, auth) = await signedUp()
        _ = first
        let model = OnboardingViewModel(auth: auth, catalog: auth, campus: MockFixtures.tec)
        model.path = [.signIn]
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        await model.submitSignIn()
        #expect(model.signInError == nil)
        #expect(model.path == [.signIn, .verifyEmail])
        #expect(model.codeEmail == "a0123@tec.mx")
        model.code = MockFixtures.emailCode
        await model.submitCode()
        #expect(auth.state == .pendingApproval)
        #expect(model.path == [.pending])
    }

    @Test func aDifferentEmailGoesBackToCreateAccountWithTheAddressToFix() async {
        let (model, _) = await signedUp()
        await model.useDifferentEmail()
        #expect(model.path == [.signUp])
        #expect(model.email == "a0123@tec.mx")
        #expect(model.codeEmail == "a0123@tec.mx")
        #expect(model.codeSentAt == nil)
    }

    @Test func aSavedSessionWithoutItsCodeSignsOutToUseAnotherEmail() async {
        let (model, auth) = model(.needsEmailVerification(email: "a0123@tec.mx"))
        await model.sendFirstCodeIfNeeded()
        await model.useDifferentEmail()
        #expect(auth.state == .signedOut(expired: false))
        #expect(model.path == [.signUp])
    }

    @Test func codesAreSixDigitsWhateverTheSpacing() {
        #expect(OnboardingViewModel.completeCode("123456") == "123456")
        #expect(OnboardingViewModel.completeCode(" 123 456 ") == "123456")
        #expect(OnboardingViewModel.completeCode("123-456") == "123456")
        #expect(OnboardingViewModel.completeCode("12345") == nil)
        #expect(OnboardingViewModel.completeCode("1234567") == nil)
        #expect(OnboardingViewModel.completeCode("12345a") == nil)
        #expect(OnboardingViewModel.completeCode("١٢٣٤٥٦") == nil)
    }

    // MARK: Forgot your password

    @Test func forgotPasswordNeedsAnEmailFirst() async {
        let (model, _) = model()
        model.path = [.signIn]
        await model.forgotPassword()
        #expect(model.signInEmailError == "Type your email first, and we'll send it a code.")
        #expect(model.firstInvalidField(on: .signIn) == .email)
        #expect(model.path == [.signIn])
    }

    @Test func aResetCodeSetsANewPasswordAndSignsIn() async {
        let (model, auth) = await signedUp()
        model.code = MockFixtures.emailCode
        await model.submitCode()
        await model.signOutWhilePending()
        auth.now = auth.now.addingTimeInterval(61)

        model.path = [.signIn]
        model.email = "a0123@tec.mx"
        await model.forgotPassword()
        #expect(model.path == [.signIn, .resetPassword])
        #expect(model.resetEmail == "a0123@tec.mx")

        model.resetCode = "000000"
        model.newPassword = "brand-new-one"
        await model.submitReset()
        #expect(model.resetError == DomainError.invalidCode.message)
        #expect(model.firstInvalidField(on: .resetPassword) == .code)

        model.resetCode = MockFixtures.emailCode
        model.newPassword = "short"
        await model.submitReset()
        #expect(model.newPasswordError == DomainError.weakPassword.message)
        #expect(model.firstInvalidField(on: .resetPassword) == .newPassword)

        model.newPassword = "brand-new-one"
        await model.submitReset()
        #expect(model.resetError == nil)
        #expect(auth.state == .pendingApproval)
        #expect(model.path == [.pending])
        #expect(model.newPassword.isEmpty)

        try? await auth.signOut()
        await #expect(throws: DomainError.invalidCredentials) { try await auth.signIn(email: "a0123@tec.mx", password: "long-enough") }
        try? await auth.signIn(email: "a0123@tec.mx", password: "brand-new-one")
        #expect(auth.state == .pendingApproval)
    }

    @Test func aResetAlsoVerifiesAnAccountThatNeverEnteredItsCode() async {
        let (model, auth) = await signedUp()
        auth.now = auth.now.addingTimeInterval(61)
        model.path = [.signIn]
        await model.forgotPassword()
        model.resetCode = MockFixtures.emailCode
        model.newPassword = "brand-new-one"
        await model.submitReset()
        #expect(auth.state == .pendingApproval)
        #expect(model.path == [.pending])
    }

    @Test func anUnknownAddressGetsTheSameAnswer() async {
        let (model, auth) = model()
        model.path = [.signIn]
        model.email = "nobody@tec.mx"
        await model.forgotPassword()
        #expect(model.signInError == nil)
        #expect(model.path == [.signIn, .resetPassword])
        model.resetCode = MockFixtures.emailCode
        model.newPassword = "brand-new-one"
        await model.submitReset()
        #expect(model.resetError == DomainError.invalidCode.message)
        #expect(auth.state == .signedOut(expired: false))
    }
}

@MainActor
struct LiveContractTests {
    private func decode<Row: Decodable>(_ json: String) throws -> Row {
        try JSONDecoder().decode(Row.self, from: Data(json.utf8))
    }

    private let lookup = """
    {"id":"00000000-0000-0000-0000-00000000B001","name":"Tec de Monterrey","short_name":"Tec",
     "email_domain":"tec.mx","sso_provider":"azure","tenant_id":"abc","signup_enabled":true,
     "center_lat":25.6514,"center_lng":-100.2895}
    """

    @Test func universityLookupRowBecomesACampus() throws {
        let row: UniversityRow = try decode(lookup)
        let school = try #require(row.university)
        #expect(school.id == MockFixtures.tec.id)
        #expect(school.shortName == "Tec")
        #expect(school.emailDomain == "tec.mx")
        #expect(school.ssoProvider == .azure)
        #expect(school.signupEnabled)
        #expect(school.centerLongitude == -100.2895)
    }

    /// Illinois Tech: no SSO, students sign in with email codes, and its region says who shares its map.
    @Test func anEmailCodeCampusIsListedWithItsRegion() throws {
        let json = lookup.replacingOccurrences(of: "\"azure\"", with: "null")
            .replacingOccurrences(of: "\"center_lng\":-100.2895", with: "\"center_lng\":-100.2895,\"region\":\"chicagoland\"")
        let school = try #require((try decode(json) as UniversityRow).university)
        #expect(school.ssoProvider == nil)
        #expect(school.regionName == "chicagoland")
        // A server from before regions: no region, so the app listens on the campus channel.
        #expect(try #require((try decode(lookup) as UniversityRow).university).regionName == nil)
    }

    @Test func gamesChannelsMatchTheServer() {
        #expect(gamesChannelName(region: "chicagoland") == "region:chicagoland:games")
        #expect(gamesChannelName(campus: MockFixtures.tec.id) == "campus:00000000-0000-0000-0000-00000000b001:games")
    }

    /// A provider added after this build shipped: nobody could sign in there, so it isn't listed.
    @Test func unknownProviderIsLeftOut() throws {
        let row: UniversityRow = try decode(lookup.replacingOccurrences(of: "\"azure\"", with: "\"okta\""))
        #expect(row.university == nil)
    }

    @Test func eachProviderHasItsOwnHint() {
        #expect(SSOProvider.azure.hintParameter == "domain_hint")
        #expect(SSOProvider.google.hintParameter == "hd")
    }

    @Test func appConfigRowsOverTheFallback() throws {
        let rows: [AppConfigRow] = try decode("""
        [{"key":"min_supported_version","value":"0.6"},{"key":"support_email","value":"help@masuno.app"},
         {"key":"privacy_url","value":"https://example.com/privacy"},{"key":"chat_enabled","value":true}]
        """)
        let config = AppConfig(rows: rows)
        #expect(config.minSupportedVersion == "0.6")
        #expect(config.supportEmail == "help@masuno.app")
        #expect(config.privacyURL.absoluteString == "https://example.com/privacy")
        #expect(AppConfig(rows: []) == .fallback)
    }

    @Test func activityRowDecodes() throws {
        let row: ActivityRow = try decode("""
        {"slug":"padel","kind":"sport","label_en":"Padel","label_es":"Pádel","emoji":"🏓","sort_order":5,
         "postable":true,"interest_selectable":false,"active":true}
        """)
        #expect(row.activity.slug == "padel")
        #expect(row.activity.labelES == "Pádel")
        #expect(!row.activity.interestSelectable)
    }

    @Test func myProfileDecidesTheNextStep() throws {
        let id = UUID()
        #expect(AuthState(profile: nil, userID: id) == .needsProfile)
        #expect(AuthState(profile: nil, isPending: true, userID: id) == .pendingApproval)
        let new: ProfileStatusRow = try decode(#"{"guidelines_accepted_at":null,"banned_at":null}"#)
        #expect(AuthState(profile: new, userID: id) == .needsGuidelines)
        let done: ProfileStatusRow = try decode(#"{"guidelines_accepted_at":"2026-11-07T00:00:00Z","banned_at":null}"#)
        #expect(AuthState(profile: done, userID: id) == .signedIn(userID: id))
        let banned: ProfileStatusRow = try decode(#"{"guidelines_accepted_at":null,"banned_at":"2026-11-07T00:00:00Z"}"#)
        #expect(AuthState(profile: banned, userID: id) == .suspended)
    }

    @Test func completeProfileSendsTheContractsParameters() throws {
        let input = ProfileInput(firstName: "Ana", lastName: "Solis", gradYear: 2028, interests: [MockFixtures.activity("soccer")])
        let data = try JSONEncoder().encode(CompleteProfileParams(input))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["p_first_name", "p_last_name", "p_grad_year", "p_interests", "p_locale"])
        #expect(json["p_interests"] as? [String] == ["soccer"])
    }

    @Test func signInFailuresMapToTheContractsErrors() {
        #expect(SignInFailure(error: "server_error", code: "unexpected_failure", message: "email_not_allowed").domainError == .emailNotAllowed)
        #expect(SignInFailure(error: "access_denied", message: "the user canceled").domainError == .schoolApprovalNeeded)
        #expect(SignInFailure(error: "server_error", message: "AADSTS90094: Admin consent is required").domainError == .schoolApprovalNeeded)
        #expect(SignInFailure(error: "consent_required").domainError == .schoolApprovalNeeded)
        #expect(SignInFailure(error: "server_error", message: "Something else").domainError == .signInFailed)
        #expect(SignInFailure().domainError == .signInFailed)
    }

    @Test func suggestedNamePrefersSeparateNames() {
        #expect(SuggestedName(metadata: ["given_name": "Ana", "family_name": "Solis", "name": "X Y"]) == SuggestedName(first: "Ana", last: "Solis"))
        #expect(SuggestedName(metadata: ["full_name": "Ana María Solis"]) == SuggestedName(first: "Ana", last: "María Solis"))
        #expect(SuggestedName(metadata: ["name": "Ana"]) == SuggestedName(first: "Ana", last: ""))
        #expect(SuggestedName(metadata: [:]) == nil)
    }

    @Test func placeholderKeysNeverReachTheNetwork() {
        #expect(SupabaseConfig(url: "https://YOUR-DEV-PROJECT-REF.supabase.co", anonKey: "YOUR-DEV-ANON-KEY") == nil)
        #expect(SupabaseConfig(url: "$(SUPABASE_URL)", anonKey: "key") == nil)
        #expect(SupabaseConfig(url: nil, anonKey: nil) == nil)
        #expect(SupabaseConfig(url: "http://abc.supabase.co", anonKey: "key") == nil)
        #expect(SupabaseConfig(url: "https://abc.supabase.co", anonKey: "")  == nil)
        #expect(SupabaseConfig(url: "https://abc.supabase.co", anonKey: "key")?.url.host() == "abc.supabase.co")
    }
}

/// The B7 rows and parameters: games, profiles and safety, as PostgREST sends and takes them.
@MainActor
struct LiveGameContractTests {
    private func decode<Row: Decodable>(_ json: String) throws -> Row {
        try JSONDecoder().decode(Row.self, from: Data(json.utf8))
    }

    private func encoded(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? [String: Any])
    }

    private let catalog = ActivityCatalog { Catalog.builtIn }

    /// A `game_cards` row the way Postgres formats it: microseconds and `+00:00`.
    private let card = """
    {"id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f60","host_id":"0b7e4b8c-1111-4c3d-9a2b-123456789abc",
     "host_first_name":"Sofía","host_last_initial":"M","host_grad_year":2027,"activity_slug":"padel",
     "title":"Padel doubles","starts_at":"2026-11-10T23:30:00.123456+00:00","duration_minutes":90,
     "ends_at":"2026-11-11T01:00:00.123456+00:00","capacity":4,"going_count":4,"spots_left":0,"notes":null,
     "place_name":"Canchas de pádel","place_address":"Av. Eugenio Garza Sada 2501","lat":25.6505,"lng":-100.2899,
     "meet_point":"North gate","material_change_at":null,"cancelled_at":null,"auto_repost":true,
     "reposted_at":"2026-11-10T20:00:00+00:00","created_at":"2026-11-09T06:15:00.5+00:00",
     "sort_at":"2026-11-10T20:00:00+00:00","my_role":"player","my_joined_at":"2026-11-09T07:00:00+00:00",
     "has_blocked_attendee":false}
    """

    @Test func aCardNamesTheHostsSchool() throws {
        let row: GameCardRow = try decode(card.replacingOccurrences(of: "\"has_blocked_attendee\":false", with: "\"has_blocked_attendee\":false,\"host_school\":\"IIT\""))
        let game = row.game(activity: catalog.activity(slug:))
        #expect(game.hostSchool == "IIT")
        #expect(game.hostLine(viewerCampus: "DePaul") == "IIT · Padel · Hosted by Sofía M.")
        #expect(game.hostLine(viewerCampus: "IIT") == game.hostLine)
        // A server from before regions sends no school.
        #expect((try decode(card) as GameCardRow).hostSchool == nil)
    }

    @Test func aCardSaysWhereItsHostIsOnTheOnlineView() throws {
        let row: GameCardRow = try decode(card.replacingOccurrences(
            of: "\"has_blocked_attendee\":false",
            with: "\"has_blocked_attendee\":false,\"host_country\":\"us\",\"host_city\":\"chicagoland\""
        ))
        let game = row.game(activity: catalog.activity(slug:))
        #expect(game.hostCountry == "us" && game.hostCity == "chicagoland")
        // A server from before the Online view sends neither.
        let old = (try decode(card) as GameCardRow).game(activity: catalog.activity(slug:))
        #expect(old.hostCountry == nil && old.hostCity == nil)
    }

    @Test func aCardSaysWhetherOnlyItsCampusCanJoin() throws {
        let campus = UUID()
        let row: GameCardRow = try decode(card.replacingOccurrences(
            of: "\"has_blocked_attendee\":false",
            with: "\"has_blocked_attendee\":false,\"host_school\":\"IIT\",\"host_campus_id\":\"\(campus.uuidString)\",\"campus_only\":true"
        ))
        let game = row.game(activity: catalog.activity(slug:))
        #expect(game.hostCampusID == campus && game.campusOnly)
        // Said at the host's own school too, so the host sees it's on.
        #expect(game.hostLine(viewerCampus: "IIT") == "IIT only · Padel · Hosted by Sofía M.")
        #expect(game.campusOnlyLabel == "IIT students only")
        // A server from before campus-only plans sends neither: an ordinary plan.
        let old = (try decode(card) as GameCardRow).game(activity: catalog.activity(slug:))
        #expect(old.hostCampusID == nil && !old.campusOnly)
    }

    @Test func onlineMapPlacesDecode() throws {
        let rows: [OnlineMapPlaceRow] = try decode("""
        [{"id":"us","kind":"country","parent_id":null,"name":"United States","x":0.2264,"y":0.2893,"span":0.18},
         {"id":"chicagoland","kind":"city","parent_id":"us","name":"Chicagoland","x":0.2566,"y":0.2723,"span":null},
         {"id":"mars","kind":"planet","parent_id":null,"name":"Mars","x":0.5,"y":0.5,"span":0.1}]
        """)
        let places = rows.compactMap(\.place)
        // A kind this build doesn't know is left out.
        #expect(places.map(\.id) == ["us", "chicagoland"])
        #expect(places[0].kind == .country && places[0].span == 0.18 && places[0].flag == "🇺🇸")
        #expect(places[1].parentID == "us" && places[1].flag.isEmpty)
    }

    @Test func clearingJoinDetailsSendsNull() throws {
        let id = UUID()
        let blank = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SetJoinInfoParams(gameID: id, info: "  "))) as? [String: Any]
        #expect(blank?["p_info"] is NSNull)
        let set = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SetJoinInfoParams(gameID: id, info: " Code 7XK2 "))) as? [String: Any]
        #expect(set?["p_info"] as? String == "Code 7XK2")
    }

    @Test func postgresTimestampsParse() throws {
        let date = try #require(ServerTime.date(from: "2026-11-10T23:30:00.123456+00:00"))
        #expect(ServerTime.string(from: date) == "2026-11-10T23:30:00.123Z")
        #expect(ServerTime.date(from: "2026-11-10T17:30:00-06:00") == ServerTime.date(from: "2026-11-10T23:30:00Z"))
        #expect(ServerTime.date(from: "yesterday") == nil)
    }

    /// Every form PostgREST sends, with and without a fraction. Each one also parses the same as the
    /// old two-step parse (fractional style, then whole seconds), so nothing changes for odd input.
    @Test(arguments: [
        ("2026-11-10T23:30:00+00:00", 1_794_353_400.0),
        ("2026-11-10T23:30:00.123456+00:00", 1_794_353_400.123),
        ("2026-11-10T23:30:00Z", 1_794_353_400.0),
        ("2026-11-10T23:30:00.123Z", 1_794_353_400.123),
        ("2026-11-10T17:30:00-06:00", 1_794_353_400.0),
        ("2026-11-09T06:15:00.5+00:00", 1_794_204_900.5),
        ("2026-11-09T06:15:00.5Z", 1_794_204_900.5),
    ])
    func serverTimestampForms(text: String, seconds: TimeInterval) throws {
        let date = try #require(ServerTime.date(from: text))
        #expect(abs(date.timeIntervalSince1970 - seconds) < 0.001)
        let before = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
        #expect(date == before)
    }

    /// A time read from the server goes back unchanged, or editing a plan moves its start by a
    /// millisecond and tells everyone going it changed. These all came back 1 ms early before.
    @Test(arguments: ["02:32:14.652", "02:36:34.196", "02:36:34.800", "02:36:35.657", "02:36:36.114",
                      "02:36:36.571", "02:29:52.891", "23:59:59.999", "00:00:00.000", "12:00:00.001"])
    func serverTimeRoundTrips(time: String) throws {
        let sent = "2026-12-02T\(time)Z"
        let date = try #require(ServerTime.date(from: "2026-12-02T\(time)+00:00"))
        #expect(ServerTime.string(from: date) == sent)
        #expect(ServerTime.string(from: try #require(ServerTime.date(from: sent))) == sent)
    }

    /// Every millisecond of a second survives the trip, and sub-millisecond times still truncate,
    /// so a filter's lower bound never moves past the row it came from.
    @Test func everyMillisecondRoundTrips() throws {
        for ms in 0..<1000 {
            let sent = String(format: "2026-12-02T02:36:34.%03dZ", ms)
            #expect(ServerTime.string(from: try #require(ServerTime.date(from: sent))) == sent)
        }
        let micro = try #require(ServerTime.date(from: "2026-11-10T23:30:00.123999+00:00"))
        #expect(ServerTime.string(from: micro) == "2026-11-10T23:30:00.123Z")
    }

    @Test(arguments: ["yesterday", "", "2026-11-10", "2026-11-10T23:30:00.+00:00"])
    func oddInputParsesAsBefore(text: String) {
        let before = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
        #expect(ServerTime.date(from: text) == before)
    }

    @Test func gameCardRowBecomesAGame() throws {
        let row: GameCardRow = try decode(card)
        let game = row.game(activity: catalog.activity(slug:))
        #expect(game.host.displayName == "Sofía M.")
        #expect(game.activity.slug == "padel")
        #expect(game.activity.emoji == "🏓")
        #expect(game.durationMinutes == 90)
        #expect(game.endsAt.timeIntervalSince(game.startsAt) == 90 * 60)
        #expect(game.isFull)
        #expect(game.myRole == .player)
        #expect(game.status(now: game.startsAt.addingTimeInterval(-60)) == .going)
        #expect(game.place.latitude == 25.6505)
        #expect(game.meetPoint == "North gate")
        #expect(game.notes == nil)
        #expect(game.repostedAt == ServerTime.date(from: "2026-11-10T20:00:00Z"))
    }

    @Test func gameYouAreNotInHasNoRole() throws {
        let row: GameCardRow = try decode(card.replacingOccurrences(of: #""my_role":"player""#, with: #""my_role":null"#))
        #expect(row.game(activity: catalog.activity(slug:)).myRole == nil)
    }

    /// A `guest_games` row: no names, notes, meet-up spot or per-viewer columns to read.
    @Test func guestGameRowBecomesANamelessGame() throws {
        let row: GuestGameRow = try decode("""
        {"id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f60","activity_slug":"padel","title":"Padel doubles",
         "starts_at":"2026-11-10T23:30:00.123456+00:00","duration_minutes":90,"ends_at":"2026-11-11T01:00:00.123456+00:00",
         "capacity":4,"going_count":3,"spots_left":1,"place_name":"Canchas de pádel",
         "place_address":"Av. Eugenio Garza Sada 2501","lat":25.6505,"lng":-100.2899,"reposted_at":null,
         "created_at":"2026-11-09T06:15:00.5+00:00","sort_at":"2026-11-09T06:15:00.5+00:00"}
        """)
        let game = row.game(activity: catalog.activity(slug:))
        #expect(game.hidesPeople)
        #expect(game.host == .hidden)
        #expect(game.activity.slug == "padel")
        #expect(game.endsAt.timeIntervalSince(game.startsAt) == 90 * 60)
        #expect(game.spotsLeft == 1)
        #expect(game.place.longitude == -100.2899)
        #expect(game.notes == nil && game.meetPoint == nil && game.myRole == nil)
        #expect(game.repostedAt == nil)
        #expect(game.createdAt == ServerTime.date(from: "2026-11-09T06:15:00.5Z"))
        #expect(game.status(now: game.startsAt.addingTimeInterval(-60)) == .open)
    }

    /// A `guest_online_games` row also says it's online and where its host's campus is.
    @Test func guestOnlineRowIsOnlineWithItsHostsPlace() throws {
        let row: GuestGameRow = try decode("""
        {"id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f61","activity_slug":"valorant","title":"Need a 5th",
         "starts_at":"2026-11-10T23:30:00+00:00","duration_minutes":60,"ends_at":"2026-11-11T00:30:00+00:00",
         "capacity":5,"going_count":4,"spots_left":1,"place_name":"Virtual","place_address":"Online",
         "lat":41.83,"lng":-87.62,"reposted_at":null,"created_at":"2026-11-09T06:15:00+00:00",
         "sort_at":"2026-11-09T06:15:00+00:00","is_virtual":true,"host_school":"IIT",
         "host_country":"us","host_city":"chicagoland"}
        """)
        let game = row.game(activity: catalog.activity(slug:))
        #expect(game.place.isVirtual)
        #expect(game.hidesPeople)
        #expect(game.hostSchool == "IIT")
        #expect(game.hostCountry == "us" && game.hostCity == "chicagoland")
    }

    @Test func universityRowReadsItsPlaceOnTheDrawing() throws {
        let row: UniversityRow = try decode("""
        {"id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f62","name":"Illinois Tech","short_name":"IIT",
         "email_domain":"hawk.illinoistech.edu","sso_provider":null,"signup_enabled":true,
         "center_lat":41.83,"center_lng":-87.62,"region":"chicagoland","country":"us","city":"chicagoland"}
        """)
        #expect(row.university?.country == "us")
        #expect(row.university?.city == "chicagoland")
    }

    @Test func guestGamesParamsNameTheCampus() throws {
        let params = try encoded(GuestGamesParams(campus: MockFixtures.tec.id))
        #expect(Set(params.keys) == ["p_university"])
        #expect(params["p_university"] as? String == MockFixtures.tec.id.uuidString)
    }

    @Test func badTimestampFailsToDecode() {
        #expect(throws: DecodingError.self) {
            let _: GameCardRow = try decode(card.replacingOccurrences(of: "2026-11-10T23:30:00.123456+00:00", with: "soon"))
        }
    }

    /// A sport added on the server after this build still shows, but can't be posted or picked.
    @Test func unknownSportStillShows() throws {
        let row: GameCardRow = try decode(card.replacingOccurrences(of: #""padel""#, with: #""ultimate_frisbee""#))
        let activity = row.game(activity: catalog.activity(slug:)).activity
        #expect(activity.labelEN == "Ultimate Frisbee")
        #expect(!activity.postable)
        #expect(!activity.interestSelectable)
    }

    @Test func catalogKeepsTheBuiltInListWhenTheServerFails() async {
        let failing = ActivityCatalog { throw DomainError.offline }
        await failing.loadIfNeeded()
        #expect(failing.activities == Activity.builtIn)

        var served = Activity.builtIn
        served[0].labelEN = "Hoops"
        let live = ActivityCatalog { Catalog(kinds: ActivityKind.builtIn, activities: served) }
        await live.loadIfNeeded()
        #expect(live.activity(slug: "basketball").labelEN == "Hoops")
    }

    @Test func attendeeAndActivityRowsDecode() throws {
        let attendee: AttendeeRow = try decode("""
        {"event_id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f60","user_id":"0b7e4b8c-1111-4c3d-9a2b-123456789abc",
         "first_name":"Sofía","last_initial":"M","grad_year":2027,"role":"host","joined_at":"2026-11-09T06:15:00.5+00:00"}
        """)
        #expect(attendee.attendee.role == .host)
        #expect(attendee.attendee.person.displayName == "Sofía M.")

        let hidden: GameActivityRow = try decode("""
        {"id":"7a1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f61","event_id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f60",
         "kind":"meet_point_updated","actor_id":null,"actor_first_name":null,"actor_last_initial":null,
         "actor_grad_year":null,"at":"2026-11-10T21:00:00.000001+00:00"}
        """)
        let entry = try #require(hidden.entry)
        #expect(entry.kind == .meetPointUpdated)
        #expect(entry.actor == nil)

        let future: GameActivityRow = try decode("""
        {"id":"7a1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f62","event_id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f60",
         "kind":"message","at":"2026-11-10T21:00:00+00:00"}
        """)
        #expect(future.entry == nil)
    }

    @Test func myProfileRowBecomesAProfileOnItsCampus() throws {
        let row: MyProfileRow = try decode("""
        {"id":"0b7e4b8c-1111-4c3d-9a2b-123456789abc","first_name":"Ana","last_name":"Solis","grad_year":2028,
         "university_id":"00000000-0000-0000-0000-00000000B003","university_name":"masUNO Demo",
         "university_short_name":"Demo","university_email_domain":"demo.masuno.invalid","center_lat":25.66,
         "center_lng":-100.3,"interests":["soccer","padel"],"guidelines_accepted_at":null,"banned_at":null}
        """)
        let profile = row.profile(activity: catalog.activity(slug:))
        #expect(profile.university.id == MockFixtures.demoCampus.id)
        #expect(profile.university.shortName == "Demo")
        #expect(profile.interests.map(\.slug) == ["soccer", "padel"])
        #expect(profile.summary.displayName == "Ana S.")
    }

    @Test func blockedPersonRowDecodes() throws {
        let rows: [BlockedPersonRow] = try decode("""
        [{"user_id":"0b7e4b8c-1111-4c3d-9a2b-123456789abc","first_name":"Alex","last_initial":"R","grad_year":2026}]
        """)
        #expect(rows.map(\.person.displayName) == ["Alex R."])
    }

    /// PostgREST matches a function by its argument names, so empty values go as null, never left out.
    @Test func gameParamsSendEveryArgument() throws {
        var draft = GameDraft(
            activity: MockFixtures.activity("soccer"), title: "  Pickup soccer ", startsAt: Date(timeIntervalSince1970: 1_794_355_200),
            durationMinutes: 60, capacity: 10, notes: "   ", place: MockFixtures.Places.basketballCourts, meetPoint: nil
        )
        let create = try encoded(GameDraftParams(draft))
        #expect(Set(create.keys) == [
            "p_activity_slug", "p_title", "p_starts_at", "p_duration_minutes", "p_capacity", "p_notes",
            "p_place_name", "p_place_address", "p_lat", "p_lng", "p_meet_point", "p_auto_repost",
        ])
        #expect(create["p_title"] as? String == "Pickup soccer")
        #expect(create["p_notes"] is NSNull)
        #expect(create["p_meet_point"] is NSNull)
        #expect(create["p_starts_at"] as? String == "2026-11-11T00:00:00.000Z")

        draft.meetPoint = " South gate "
        let id = UUID()
        let update = try encoded(GameDraftParams(id: id, draft))
        #expect(update["p_id"] as? String == id.uuidString)
        #expect(update["p_meet_point"] as? String == "South gate")
        // An edit always says whether it's campus-only, so turning it off sends false.
        #expect(update["p_campus_only"] as? Bool == false)

        // A new plan sends it only when it's on, so an open one still matches a 1.0 server.
        draft.campusOnly = true
        #expect(try encoded(GameDraftParams(draft))["p_campus_only"] as? Bool == true)
    }

    @Test func reportParamsSendExactlyOneTarget() throws {
        let id = UUID()
        let person = try encoded(ReportParams(target: .person(id), reason: .harassment, note: ""))
        #expect(person["p_user_id"] as? String == id.uuidString)
        #expect(person["p_game_id"] is NSNull)
        #expect(person["p_reason"] as? String == "harassment")
        #expect(person["p_note"] is NSNull)

        let game = try encoded(ReportParams(target: .game(id), reason: .spam, note: "Fake game"))
        #expect(game["p_user_id"] is NSNull)
        #expect(game["p_game_id"] as? String == id.uuidString)
        #expect(game["p_note"] as? String == "Fake game")
    }
}

/// Invite codes and the waitlist (N37): the helpers, the mock's `redeem_invite` rules and onboarding.
@MainActor
struct InviteTests {
    private func model() -> (OnboardingViewModel, MockBackend) {
        let auth = MockBackend(state: .signedOut(expired: false))
        return (OnboardingViewModel(auth: auth, catalog: auth, campus: MockFixtures.tec), auth)
    }

    private func waiting() async throws -> MockBackend {
        let auth = MockBackend(state: .signedOut(expired: false))
        try await auth.signUp(email: "a0123@tec.mx", password: "long-enough")
        try await auth.verifyEmail("a0123@tec.mx", code: MockFixtures.emailCode)
        return auth
    }

    @Test func codesShowInTwoHalves() {
        #expect(Invite.display("PLAY4NWE") == "PLAY-4NWE")
        #expect(Invite.display("SHORT") == "SHORT")
        #expect(Invite(code: "PLAY4NWE", createdAt: .now).displayCode == "PLAY-4NWE")
    }

    @Test func typedCodesAreNormalized() {
        #expect(Invite.normalized(" play-4nwe ") == "PLAY4NWE")
        #expect(Invite.normalized("PLAY 4NWE") == "PLAY4NWE")
        #expect(Invite.normalized("play\u{2014}4nwe\n") == "PLAY4NWE")
        #expect(Invite.normalized("  - ").isEmpty)
    }

    @Test func aGoodCodeLetsAWaitingAccountInOnce() async throws {
        let auth = try await waiting()
        #expect(try await auth.waitlistPosition() == auth.waitlistPlace)
        try await auth.redeemInvite("play-4nwe")
        #expect(auth.state == .needsProfile)
        #expect(try await auth.waitlistPosition() == nil)
        #expect(auth.invites.first { $0.code == MockFixtures.inviteCode }?.isUsed == true)

        let other = try await waiting()
        await #expect(throws: DomainError.invalidInvite) { try await other.redeemInvite(MockFixtures.usedInviteCode) }
        #expect(other.state == .pendingApproval)
    }

    @Test func sixthTryInAnHourWaitsEvenWithAGoodCode() async throws {
        let auth = try await waiting()
        for _ in 1...5 {
            await #expect(throws: DomainError.invalidInvite) { try await auth.redeemInvite("WRONGONE") }
        }
        await #expect(throws: DomainError.rateLimited) { try await auth.redeemInvite(MockFixtures.inviteCode) }
        #expect(auth.state == .pendingApproval)
        auth.now = auth.now.addingTimeInterval(3601)
        try await auth.redeemInvite(MockFixtures.inviteCode)
        #expect(auth.state == .needsProfile)
    }

    @Test func anAccountThatIsNotWaitingHasNothingToRedeem() async throws {
        let auth = MockBackend()
        try await auth.redeemInvite("WRONGONE")
        #expect(auth.state == .signedIn(userID: auth.me.id))
        #expect(try await auth.waitlistPosition() == nil)
    }

    @Test func signingUpWithACodeGoesStraightPastTheWaitlist() async {
        let (model, auth) = model()
        model.path = [.signUp]
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        model.inviteCode = " play-4nwe "
        await model.signUpWithCode()
        #expect(auth.state == .needsProfile)
        #expect(model.path == [.about])
        #expect(model.inviteError == nil)
        #expect(model.inviteCode.isEmpty)
    }

    @Test func aWrongCodeAtSignUpKeepsTheAccountOnTheWaitlist() async {
        let (model, auth) = model()
        model.path = [.signUp]
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        model.inviteCode = "NOPE-NOPE"
        await model.signUpWithCode()
        #expect(auth.state == .pendingApproval)
        #expect(model.path == [.pending])
        #expect(model.signUpError == nil)
        #expect(model.inviteError == "That invite code doesn't work. Check it and try again.")
        #expect(model.inviteCode == "NOPE-NOPE")
    }

    @Test func signingUpWithoutACodeIsTheWaitlistAsBefore() async {
        let (model, auth) = model()
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        await model.signUpWithCode()
        #expect(auth.state == .pendingApproval)
        #expect(model.path == [.pending])
        #expect(model.inviteError == nil)
        await model.loadWaitlistPosition()
        #expect(model.waitlistPosition == auth.waitlistPlace)
    }

    @Test func aCodeFromTheWaitlistLetsYouIn() async {
        let (model, auth) = model()
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        await model.signUpWithCode()
        await model.loadWaitlistPosition()

        model.inviteCode = MockFixtures.usedInviteCode
        await model.redeemInviteWhileWaiting()
        #expect(model.inviteError == DomainError.invalidInvite.message)
        #expect(model.path == [.pending])

        model.inviteCode = MockFixtures.inviteCode
        await model.redeemInviteWhileWaiting()
        #expect(auth.state == .needsProfile)
        #expect(model.inviteError == nil)
        #expect(model.path == [.about])
        #expect(model.waitlistPosition == nil)
        #expect(model.firstName == "Emilio")
    }

    @Test func tooManyWrongCodesSaySo() async {
        let (model, _) = model()
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        await model.signUpWithCode()
        for _ in 1...5 {
            model.inviteCode = "WRONGONE"
            await model.redeemInviteWhileWaiting()
        }
        model.inviteCode = MockFixtures.inviteCode
        await model.redeemInviteWhileWaiting()
        #expect(model.inviteError == "Too many tries. Wait an hour and try again.")
        #expect(model.path == [.pending])
    }

    @Test func gameInviteMessageCarriesAnUnusedCode() {
        let game = MockFixtures.world(now: .now).games[0]
        let plain = EventDetailViewModel.inviteMessage(for: game)
        #expect(!plain.contains("invite code"))

        let used = Invite(code: "AAAABBBB", createdAt: .now, redeemedAt: .now)
        let free = Invite(code: "PLAY4NWE", createdAt: .now)
        #expect(EventDetailViewModel.inviteMessage(for: game, invites: [used]) == plain)
        #expect(EventDetailViewModel.inviteMessage(for: game, invites: [used, free]) == plain + " Use my invite code PLAY-4NWE to skip the waitlist.")
    }

    @Test func meOfferTitleCountsUnusedCodes() {
        let model = MeViewModel()
        let used = Invite(code: "AAAABBBB", createdAt: .now, redeemedAt: .now)
        let free = Invite(code: "PLAY4NWE", createdAt: .now)
        #expect(model.inviteTitle(for: []) == "Invite friends")
        #expect(model.inviteTitle(for: [used]) == "Invite friends")
        #expect(model.inviteTitle(for: [used, free, free]) == "Invite friends · 2 left")
    }

    @Test func anEmptyCodeDoesNothing() async {
        let (model, auth) = model()
        model.email = "a0123@tec.mx"
        model.password = "long-enough"
        model.inviteCode = " - "
        await model.signUpWithCode()
        await model.redeemInviteWhileWaiting()
        #expect(model.inviteError == nil)
        #expect(auth.state == .pendingApproval)
    }
}

/// The N37 rows and parameters: `my_invites`, `redeem_invite` and the badge columns.
@MainActor
struct LiveInviteContractTests {
    private func decode<Row: Decodable>(_ json: String) throws -> Row {
        try JSONDecoder().decode(Row.self, from: Data(json.utf8))
    }

    private let catalog = ActivityCatalog { Catalog.builtIn }

    @Test func inviteRowsBecomeInvites() throws {
        let rows: [InviteRow] = try decode("""
        [{"code":"KXPQ7M4D","created_at":"2026-11-14T06:15:00.123456+00:00","redeemed_at":"2026-11-14T08:00:00+00:00",
          "redeemer_first_name":"Ana","redeemer_last_initial":"G"},
         {"code":"PLAY4NWE","created_at":"2026-11-14T06:15:00.123456+00:00","redeemed_at":"2026-11-14T09:00:00+00:00",
          "redeemer_first_name":null,"redeemer_last_initial":null},
         {"code":"JUMP3ZRS","created_at":"2026-11-14T06:15:00.123456+00:00","redeemed_at":null,
          "redeemer_first_name":null,"redeemer_last_initial":null}]
        """)
        let invites = rows.map(\.invite)
        #expect(invites.map(\.id) == ["KXPQ7M4D", "PLAY4NWE", "JUMP3ZRS"])
        #expect(invites[0].redeemedBy == "Ana G.")
        #expect(invites[0].redeemedAt == ServerTime.date(from: "2026-11-14T08:00:00Z"))
        #expect(invites[1].isUsed && invites[1].redeemedBy == nil)
        #expect(!invites[2].isUsed)
        #expect(invites[2].createdAt == ServerTime.date(from: "2026-11-14T06:15:00.123456+00:00"))
    }

    @Test func redeemSendsTheNormalizedCode() throws {
        let data = try JSONEncoder().encode(RedeemInviteParams(code: " play-4nwe "))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["p_code"])
        #expect(json["p_code"] as? String == "PLAY4NWE")
    }

    @Test func redeemResultsMapLikeErrorCodes() {
        #expect(throws: Never.self) { try RedeemInviteResult.check("approved") }
        #expect(throws: DomainError.invalidInvite) { try RedeemInviteResult.check("invalid_invite") }
        #expect(throws: DomainError.rateLimited) { try RedeemInviteResult.check("rate_limited") }
        #expect(throws: DomainError.unknown("brand_new")) { try RedeemInviteResult.check("brand_new") }
    }

    private let profile = """
    {"id":"0b7e4b8c-1111-4c3d-9a2b-123456789abc","first_name":"Ana","last_name":"Solis","grad_year":2028,
     "university_id":"00000000-0000-0000-0000-00000000B001","university_name":"Tec de Monterrey",
     "university_short_name":"Tec","university_email_domain":"tec.mx","center_lat":25.65,
     "center_lng":-100.29,"interests":["soccer"],"guidelines_accepted_at":null,"banned_at":null,
     "chat_rules_accepted_at":null
    """

    @Test func myProfileReadsTheJoinLockAndAnOlderServerWithoutIt() throws {
        let locked: MyProfileRow = try decode(profile + #","join_locked_until":"2026-12-06T18:05:00+00:00","join_strikes":4}"#)
        let lock = locked.profile(activity: catalog.activity(slug:))
        #expect(lock.joinLockedUntil == ISO8601DateFormatter().date(from: "2026-12-06T18:05:00Z"))
        #expect(lock.joinStrikes == 4)
        let older: MyProfileRow = try decode(profile + "}")
        #expect(older.profile(activity: catalog.activity(slug:)).joinLockedUntil == nil)
        #expect(older.profile(activity: catalog.activity(slug:)).joinStrikes == 0)
    }

    @Test func myProfileReadsTheBadgeAndAnOlderServerWithoutIt() throws {
        let flagged: MyProfileRow = try decode(profile + #","is_beta_tester":true}"#)
        #expect(flagged.profile(activity: catalog.activity(slug:)).isBetaTester)
        #expect(flagged.profile(activity: catalog.activity(slug:)).summary.isBetaTester)
        let older: MyProfileRow = try decode(profile + "}")
        #expect(!older.profile(activity: catalog.activity(slug:)).isBetaTester)
    }

    private let attendee = """
    {"event_id":"6f1c2a9e-2f7b-4a59-9d3e-1d2c3b4a5f60","user_id":"0b7e4b8c-1111-4c3d-9a2b-123456789abc",
     "first_name":"Sofía","last_initial":"M","grad_year":2027,"role":"player","joined_at":"2026-11-09T06:15:00.5+00:00"
    """

    @Test func whosGoingReadsTheBadgeAndAnOlderServerWithoutIt() throws {
        let flagged: AttendeeRow = try decode(attendee + #","is_beta_tester":true}"#)
        #expect(flagged.attendee.person.isBetaTester)
        let older: AttendeeRow = try decode(attendee + "}")
        #expect(!older.attendee.person.isBetaTester)
        #expect(older.attendee.person.displayName == "Sofía M.")
    }

    @Test func fixturesShowSomeBetaTestersInWhosGoing() async throws {
        let backend = MockBackend()
        let going = try await backend.fetchAttendees(gameID: MockFixtures.GameID.going)
        #expect(Set(going.filter(\.person.isBetaTester).map(\.id)) == MockFixtures.betaTesterIDs)
    }
}

extension OnboardingViewModel {
    /// Create account, then the code from the email, as a student does (N39). Stops after Create
    /// account if that didn't reach Check your email.
    func signUpWithCode() async {
        await submitSignUp()
        guard path.last == .verifyEmail else { return }
        code = MockFixtures.emailCode
        await submitCode()
    }
}
