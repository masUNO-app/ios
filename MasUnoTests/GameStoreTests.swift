import Foundation
import Testing
@testable import masUNO

@MainActor
struct GameStoreTests {
    let backend = MockBackend()
    let store: GameStore

    init() async {
        let suite = "GameStoreTests.\(UUID().uuidString)"
        store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: suite)!
        )
        await store.load()
    }

    @Test func loadFillsEveryList() {
        #expect(store.mapState == .loaded)
        #expect(store.myGamesState == .loaded)
        #expect(store.profile?.firstName == "Emilio")
        #expect(store.mapGames().contains { $0.id == MockFixtures.GameID.open })
        #expect(store.goingGames().map(\.id) == [MockFixtures.GameID.going])
        #expect(store.hostedGames().map(\.id) == [MockFixtures.GameID.hosting])
        #expect(store.pastGames().map(\.id) == [MockFixtures.GameID.ended])
    }

    // MARK: Optimistic join and leave

    @Test func joinShowsBeforeTheServerAnswers() async {
        backend.latency = .milliseconds(100)
        let id = MockFixtures.GameID.open
        let joining = Task { await store.join(id) }
        await Task.yield()
        #expect(store.game(id)?.status() == .going)
        #expect(store.game(id)?.goingCount == 3)
        await joining.value
        #expect(store.game(id)?.status() == .going)
        #expect(store.notice == nil)
    }

    @Test func losingTheLastSpotRollsBackWithTheRightMessage() async {
        let id = MockFixtures.GameID.lastSpot
        backend.fillGame(id: id)
        await store.join(id)
        #expect(store.notice == "Someone just took the last spot.")
        #expect(store.game(id)?.myRole == nil)
        // Reloaded after the failure, so the screen shows Full.
        #expect(store.game(id)?.status() == .full)
    }

    @Test func offlineJoinRollsBackAndSaysSo() async {
        let id = MockFixtures.GameID.open
        backend.nextError = .offline
        await store.join(id)
        #expect(store.game(id)?.myRole == nil)
        #expect(store.game(id)?.goingCount == 2)
        #expect(store.notice == DomainError.offline.message)
        #expect(store.isOffline)
    }

    @Test func joinWithSomeoneBlockedNeverCallsTheServer() async {
        let id = MockFixtures.GameID.open
        await store.loadAttendees(id)
        await store.block(MockFixtures.ricardo)
        await store.join(id)
        #expect(store.notice == "Someone you blocked is going.")
        #expect(store.game(id)?.myRole == nil)
    }

    @Test func failedLeaveRestoresYourSpot() async {
        let id = MockFixtures.GameID.going
        backend.nextError = .ended
        await store.leave(id)
        #expect(store.game(id)?.myRole == .player)
        #expect(store.notice == DomainError.ended.message)
    }

    @Test func leavingUpdatesAttendees() async {
        let id = MockFixtures.GameID.going
        await store.loadAttendees(id)
        #expect(store.attendees(of: id).count == 5)
        await store.leave(id)
        #expect(store.attendees(of: id).count == 4)
        #expect(store.goingGames().isEmpty)
    }

    // MARK: Blocking

    @Test func blockHidesEverythingBeforeTheServerAnswers() async {
        backend.latency = .milliseconds(100)
        let id = MockFixtures.GameID.open
        await store.loadAttendees(MockFixtures.GameID.hosting)
        let blocking = Task { await store.block(MockFixtures.alex) }
        await Task.yield()
        #expect(store.game(id) == nil)
        #expect(!store.mapGames().contains { $0.id == id })
        #expect(!store.attendees(of: MockFixtures.GameID.hosting).contains { $0.id == MockFixtures.alex.id })
        #expect(store.blockedPeople == [MockFixtures.alex])
        await blocking.value
    }

    @Test func failedBlockPutsThemBack() async {
        backend.nextError = .offline
        await store.block(MockFixtures.alex)
        #expect(store.blockedPeople.isEmpty)
        #expect(store.game(MockFixtures.GameID.open) != nil)
        #expect(store.notice == DomainError.offline.message)
    }

    @Test func unblockBringsGamesBack() async {
        await store.block(MockFixtures.alex)
        await store.unblock(MockFixtures.alex)
        #expect(store.blockedPeople.isEmpty)
        #expect(store.game(MockFixtures.GameID.open) != nil)
    }

    // MARK: Loads

    @Test func failedFirstLoadOffersRetry() async {
        let fresh = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend)
        backend.nextError = .offline
        await fresh.refreshMap()
        #expect(fresh.mapState == .failed(.offline))
        #expect(fresh.isOffline)
        await fresh.refreshMap()
        #expect(fresh.mapState == .loaded)
        #expect(!fresh.isOffline)
    }

    @Test func failedRefreshKeepsTheLastGames() async {
        backend.nextError = .offline
        await store.refreshMap()
        #expect(store.mapState == .loaded)
        #expect(store.isOffline)
        #expect(!store.mapGames().isEmpty)
    }

    @Test func missingGameIsReported() async {
        let id = UUID()
        await store.loadGame(id)
        #expect(store.isMissing(id))
        #expect(!store.isMissing(MockFixtures.GameID.open))
    }

    @Test func sessionProblemsAreReported() async {
        var reported = false
        store.onSessionProblem = { reported = true }
        backend.suspend()
        await store.join(MockFixtures.GameID.open)
        #expect(reported)
        #expect(store.game(MockFixtures.GameID.open)?.myRole == nil)
    }

    // MARK: Live refresh

    @Test func anOfflineLaunchStartsListeningOnTheNextRefresh() async throws {
        let backend = MockBackend()
        let launched = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "GameStoreTests.\(UUID().uuidString)")!
        )
        backend.nextError = .offline
        await launched.load()
        #expect(launched.profile == nil)
        #expect(backend.gameChangeListenerCount == 0)

        await launched.refresh()
        #expect(launched.profile?.firstName == "Emilio")
        try await eventually { backend.gameChangeListenerCount > 0 }
    }

    @Test func aGameFillingOnAnotherPhoneStaysOnTheMapAsFull() async throws {
        let id = MockFixtures.GameID.open
        try await eventually { backend.gameChangeListenerCount > 0 }
        backend.fillGame(id: id)
        backend.announceGameChange([id])
        // It stays, full, to bookmark or set a spot alert on.
        try await eventually { store.mapGames().first { $0.id == id }?.isFull == true }
    }

    @Test func aGameWithRoomAgainComesBackToTheMap() async throws {
        let id = MockFixtures.GameID.open
        try await eventually { backend.gameChangeListenerCount > 0 }
        backend.fillGame(id: id)
        await store.refreshMap()
        #expect(store.mapGames().first { $0.id == id }?.isFull == true)

        backend.simulateDropOut(id: id)
        backend.announceGameChange([id])
        try await eventually { store.mapGames().first { $0.id == id }?.isFull == false }
    }

    @Test func someoneLeavingUpdatesTheFacesWithTheOpenSpot() async throws {
        let id = MockFixtures.GameID.open
        try await eventually { backend.gameChangeListenerCount > 0 }
        await store.loadAttendees(id)
        let before = try #require(store.game(id))
        #expect(store.lineup(for: before).people.map(\.id) == [MockFixtures.alex.id, MockFixtures.ricardo.id])

        backend.simulateDropOut(id: id)
        backend.announceGameChange([id])
        try await eventually {
            guard let game = store.game(id) else { return false }
            let lineup = store.lineup(for: game)
            return lineup.people.map(\.id) == [MockFixtures.alex.id] && lineup.open == before.spotsLeft + 1
        }
    }

    @Test func aBookmarkedFullGameOpensWithANotice() async throws {
        let id = MockFixtures.GameID.open
        try await eventually { backend.gameChangeListenerCount > 0 }
        backend.fillGame(id: id)
        await store.loadGame(id)
        await store.refreshMap()
        #expect(store.game(id)?.isFull == true)
        #expect(store.mapGames().contains { $0.id == id })

        store.toggleSaved(id)
        store.notice = nil
        backend.simulateDropOut(id: id)
        backend.announceGameChange([id])
        try await eventually { store.notice == "A spot just opened in After-work hoops." }
        #expect(store.mapGames().contains { $0.id == id })
    }

    @Test func aHostCancellingFromTheirPhoneShowsInGoing() async throws {
        let id = MockFixtures.GameID.going
        try await eventually { backend.gameChangeListenerCount > 0 }
        backend.cancelAsHost(id: id)
        backend.announceGameChange([id])
        try await eventually { store.game(id)?.isCancelled == true }
    }

    // MARK: Join lockout

    @Test func aFourthQuickLeaveWarnsThenLocksJoining() async throws {
        let id = MockFixtures.GameID.open
        for _ in 0..<3 {
            await store.join(id)
            await store.leave(id)
        }
        #expect(store.joinStrikes == 3)
        #expect(store.joinLock() == nil)

        await store.join(id)
        let game = try #require(store.game(id))
        #expect(store.lockoutIfLeaving(game) == TimeInterval(300), "the leave dialog warns")
        await store.leave(id)
        #expect(store.joinLock() == backend.now.addingTimeInterval(5 * 60))

        store.notice = nil
        await store.join(id)
        #expect(store.game(id)?.isGoing == false)
        #expect(store.notice == DomainError.joinLocked.message)
    }

    @Test func aLeaveLongAfterJoiningDoesNotWarn() async throws {
        let id = MockFixtures.GameID.open
        for _ in 0..<3 {
            await store.join(id)
            await store.leave(id)
        }
        await store.join(id)
        var game = try #require(store.game(id))
        game.myJoinedAt = Date.now.addingTimeInterval(-JoinLockout.strikeWindow - 60)
        #expect(store.lockoutIfLeaving(game) == nil)
    }

    /// Polls briefly until `condition` holds; the store's listener and debounce run in the background.
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(condition())
    }

    // MARK: Hosting

    @Test func createdGameIsOnTheMapAndInHosting() async throws {
        let draft = GameDraft(
            activity: MockFixtures.activity("padel"), title: "New game",
            startsAt: backend.now.addingTimeInterval(7200), durationMinutes: 60, capacity: 4,
            place: MockFixtures.Places.park
        )
        try await store.createGame(draft)
        #expect(store.lastCreatedID != nil)
        #expect(store.mapGames().first?.title == "New game")
        #expect(store.hostedGames().count == 2)
    }

    @Test func formErrorsAreThrown() async {
        let draft = GameDraft(
            activity: MockFixtures.activity("padel"), title: "",
            startsAt: backend.now.addingTimeInterval(7200), durationMinutes: 60, capacity: 4,
            place: MockFixtures.Places.park
        )
        await #expect(throws: DomainError.invalidInput) { try await store.createGame(draft) }
    }

    @Test func cancelKeepsTheGameMarkedCancelled() async {
        await store.cancelGame(MockFixtures.GameID.hosting)
        #expect(store.game(MockFixtures.GameID.hosting)?.isCancelled == true)
        #expect(store.hostedGames().isEmpty)
    }

    @Test func meetPointUpdatesAndLogs() async throws {
        let id = MockFixtures.GameID.hosting
        try await store.updateMeetPoint(id, to: "South gate")
        #expect(store.game(id)?.meetPoint == "South gate")
        #expect(store.activity(of: id).last?.kind == .meetPointUpdated)
    }

    // MARK: Saved

    @Test func savedGamesSurviveARelaunch() async {
        let suite = UserDefaults(suiteName: "GameStoreTests.\(UUID().uuidString)")!
        let first = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend, defaults: suite)
        await first.load()
        first.toggleSaved(MockFixtures.GameID.lastSpot)
        #expect(first.savedGames().map(\.id) == [MockFixtures.GameID.lastSpot])

        let relaunched = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend, defaults: suite)
        await relaunched.load()
        #expect(relaunched.isSaved(MockFixtures.GameID.lastSpot))
        #expect(relaunched.savedGames().map(\.id) == [MockFixtures.GameID.lastSpot])
    }

    @Test func resetClearsTheAccount() async {
        store.reset()
        #expect(store.profile == nil)
        #expect(store.mapGames().isEmpty)
        #expect(store.mapState == .idle)
    }
}

/// Browsing signed out (R7-15): the map without names, and nothing an account does.
@MainActor
struct GuestStoreTests {
    let backend = MockBackend(state: .signedOut(expired: false))
    let store: GameStore

    init() {
        store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "GuestStoreTests.\(UUID().uuidString)")!
        )
    }

    @Test func guestMapHasGamesWithoutNames() async {
        await store.loadGuest(campus: MockFixtures.tec)
        #expect(store.isGuest)
        #expect(store.campus == MockFixtures.tec)
        #expect(store.mapState == .loaded)
        let map = store.mapGames()
        #expect(map.contains { $0.id == MockFixtures.GameID.open })
        #expect(map.allSatisfy { $0.host.isHidden && $0.notes == nil && $0.meetPoint == nil && $0.myRole == nil })
        #expect(store.profile == nil)
        #expect(backend.gameChangeListenerCount == 0)
    }

    /// A guest's map also has every open campus's online plans, for the Online view, and its
    /// countries and cities.
    @Test func guestMapHasOnlinePlansFromEveryCampus() async {
        let backend = MockBackend(state: .signedOut(expired: false), esports: true)
        let store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "GuestStoreTests.\(UUID().uuidString)")!
        )
        await store.loadGuest(campus: MockFixtures.tec)
        let online = store.mapGames().filter(\.place.isVirtual)
        #expect(Set(online.compactMap(\.hostCity)).count > 1)
        #expect(online.allSatisfy { $0.host.isHidden })
        #expect(!store.onlinePlaces.isEmpty)
    }

    @Test func guestActionsChangeNothingAndAreNotSessionProblems() async throws {
        var reported = false
        store.onSessionProblem = { reported = true }
        await store.loadGuest(campus: MockFixtures.tec)
        let id = MockFixtures.GameID.open
        let before = try #require(store.game(id))

        await store.join(id)
        store.toggleSaved(id)
        store.toggleSpotAlert(id)
        await store.setChatMuted(id, muted: true)
        await store.refreshSaved()
        let draft = GameDraft(
            activity: MockFixtures.activity("padel"), title: "New game",
            startsAt: backend.now.addingTimeInterval(7200), durationMinutes: 60, capacity: 4,
            place: MockFixtures.Places.park
        )
        await #expect(throws: DomainError.notAuthenticated) { try await store.createGame(draft) }

        #expect(store.game(id) == before)
        #expect(backend.games.first { $0.id == id }?.goingCount == before.goingCount)
        #expect(!store.isSaved(id))
        #expect(store.notice == nil)
        #expect(!reported)
    }

    @Test func failedGuestLoadOffersRetryThenRecovers() async {
        backend.nextError = .offline
        await store.loadGuest(campus: MockFixtures.tec)
        #expect(store.mapState == .failed(.offline))
        #expect(store.isOffline)
        await store.refresh()
        #expect(store.mapState == .loaded)
        #expect(!store.isOffline)
        #expect(!store.mapGames().isEmpty)
    }

    @Test func guestDetailOfAGameThatFilledStaysAsFull() async {
        await store.loadGuest(campus: MockFixtures.tec)
        let id = MockFixtures.GameID.open
        backend.fillGame(id: id)
        await store.loadGame(id)
        #expect(!store.isMissing(id))
        #expect(store.game(id)?.isFull == true)
    }

    @Test func signingInLeavesNoNamelessGames() async throws {
        await store.loadGuest(campus: MockFixtures.tec)
        try await backend.signIn(email: MockFixtures.reviewEmail, password: MockFixtures.reviewPassword)
        await store.load()
        #expect(!store.isGuest)
        #expect(store.profile != nil)
        #expect(store.campus == MockFixtures.demoCampus)
        #expect(!store.mapGames().isEmpty)
        #expect(store.mapGames().allSatisfy { !$0.host.isHidden })
    }

    @Test func closedCampusShowsAnEmptyMap() async {
        var closedTec = MockFixtures.tec
        closedTec.signupEnabled = false
        backend.universities = [closedTec]
        await store.loadGuest(campus: closedTec)
        #expect(store.mapState == .loaded)
        #expect(store.mapGames().isEmpty)

        await store.loadGuest(campus: MockFixtures.demoCampus)
        #expect(store.mapGames().isEmpty)
    }

    @Test func guestCampusIsNotRememberedAndResetEndsGuestMode() async {
        let defaults = UserDefaults(suiteName: "GuestStoreTests.\(UUID().uuidString)")!
        let guest = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend, defaults: defaults)
        await guest.loadGuest(campus: MockFixtures.tec)
        let relaunched = GameStore(games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend, defaults: defaults)
        #expect(relaunched.campus == nil)

        guest.reset()
        #expect(!guest.isGuest)
        #expect(guest.campus == nil)
        #expect(guest.mapGames().isEmpty)
    }

    @Test func guestGameCopyAndLineupLeavePeopleOut() async throws {
        await store.loadGuest(campus: MockFixtures.tec)
        let game = try #require(store.game(MockFixtures.GameID.open))
        #expect(game.hidesPeople)
        #expect(game.hostLine == game.activity.name)
        let lineup = store.lineup(for: game)
        #expect(lineup.people.isEmpty)
        #expect(lineup.unlisted == game.goingCount)
        #expect(lineup.open == game.spotsLeft)
    }
}

@MainActor
struct AutoRepostTests {
    let backend = MockBackend()
    let store: GameStore

    init() async {
        store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "AutoRepostTests.\(UUID().uuidString)")!
        )
        await store.load()
    }

    @Test func bumpedPinDrawsLast() {
        let order = EventMapViewModel().pinOrder(in: store, now: backend.now)
        #expect(order.last?.id == MockFixtures.GameID.bumped)
    }

    @Test func pinStopsBeingBumpedAfterTwoHours() {
        let later = backend.now.addingTimeInterval(2 * 3600 + 1)
        let order = EventMapViewModel().pinOrder(in: store, now: later)
        #expect(order.last?.id != MockFixtures.GameID.bumped || order.count == 1)
        #expect(store.game(MockFixtures.GameID.bumped)?.isBumped(now: later) == false)
    }

    /// E25's "Done when": a player leaves a full game and the host's card sees the repost.
    @Test func playerLeavingAFullGameRepostsItForTheHost() async {
        let id = MockFixtures.GameID.hosting
        backend.fillGame(id: id)
        backend.simulateDropOut(id: id)
        await store.refreshMyGames()
        #expect(store.game(id)?.repostedAt == backend.now)
        #expect(store.game(id)?.isBumped(now: backend.now) == true)
    }
}

@MainActor
struct OfflineStateTests {
    let backend = MockBackend()

    private func makeStore() -> GameStore {
        GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "OfflineStateTests.\(UUID().uuidString)")!
        )
    }

    /// E14's "Done when": airplane mode never leaves a screen spinning.
    @Test func gameThatCantLoadOfflineIsNotStuckLoading() async {
        let store = makeStore()
        backend.nextError = .offline
        await store.loadGame(MockFixtures.GameID.open)
        #expect(store.game(MockFixtures.GameID.open) == nil)
        #expect(!store.isMissing(MockFixtures.GameID.open))
        #expect(store.isOffline)
        await store.loadGame(MockFixtures.GameID.open)
        #expect(store.game(MockFixtures.GameID.open) != nil)
        #expect(!store.isOffline)
    }

    @Test func failedMyGamesOffersRetryThenRecovers() async {
        let store = makeStore()
        backend.nextError = .offline
        await store.refreshMyGames()
        #expect(store.myGamesState == .failed(.offline))
        await store.refreshMyGames()
        #expect(store.myGamesState == .loaded)
    }
}

/// The map popup's pan into the safe area and off the fold (iPhone Duo), and the token row's cap.
@MainActor
struct PopupPlacementTests {
    let popup = CGSize(width: 370, height: 340)

    @Test func aPhoneNeedsNoExtraPan() {
        let shift = EventMapViewModel.popupShift(
            pin: CGPoint(x: 201, y: 874 * 0.63), popup: popup,
            within: CGRect(x: 0, y: 62, width: 402, height: 746)
        )
        #expect(shift == .zero)
    }

    @Test func foldedKeepsClearOfTheSideBar() {
        let shift = EventMapViewModel.popupShift(
            pin: CGPoint(x: 233, y: 678 * 0.63), popup: CGSize(width: 350, height: 340),
            within: CGRect(x: 0, y: 0, width: 382, height: 600)
        )
        #expect(shift.dx == -42)
        #expect(shift.dy == 0)
    }

    @Test func partiallyOpenLandsOnOneSideOfTheFold() {
        let safe = CGRect(x: 0, y: 0, width: 867, height: 600)
        let area = safe.pane(avoiding: CGRect(x: 470, y: 0, width: 11, height: 669))
        let shift = EventMapViewModel.popupShift(pin: CGPoint(x: 475.5, y: 669 * 0.63), popup: popup, within: area)
        #expect(475.5 + shift.dx + popup.width / 2 <= 470 - 16)
        #expect(shift.dx == -206.5)
    }

    @Test func aPopupAboveTheSafeAreaMovesDown() {
        let shift = EventMapViewModel.popupShift(
            pin: CGPoint(x: 200, y: 300), popup: CGSize(width: 300, height: 340),
            within: CGRect(x: 0, y: 20, width: 400, height: 600)
        )
        let top = 300 + shift.dy - (EventPin.selectedHeight + 6) - 340
        #expect(abs(top - 28) < 0.001)
    }

    @Test func tokenRowKeepsTwelveOnAPhoneAndDropsOneFolded() {
        // Me cards: a 402 pt iPhone leaves a 322 pt row; folded, 302 pt.
        #expect(TokenRowLayout.capacity(width: 322, tokenWidth: 32) >= 12)
        #expect(TokenRowLayout.capacity(width: 302, tokenWidth: 32) == 11)
        #expect(TokenRowLayout.capacity(width: 20, tokenWidth: 32) == 1)
    }
}

/// Invite codes and the beta tester badge in the store (N37).
@MainActor
struct InviteAndBadgeStoreTests {
    let backend = MockBackend()
    let store: GameStore

    init() async {
        store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "InviteAndBadgeStoreTests.\(UUID().uuidString)")!
        )
        await store.load()
        await store.loadInvites()
    }

    @Test func loadFillsThreeCodesAndMarksTheUsedOne() {
        #expect(store.invites.count == 3)
        let used = store.invites.filter(\.isUsed)
        #expect(used.map(\.code) == [MockFixtures.usedInviteCode])
        #expect(used.first?.redeemedBy == "Priya S.")
        #expect(store.invites.contains { $0.code == MockFixtures.inviteCode && !$0.isUsed })
    }

    @Test func aFailedInviteLoadKeepsTheLastCodesAndSignOutClearsThem() async {
        backend.nextError = .offline
        await store.loadInvites()
        #expect(store.invites.count == 3)
        #expect(store.notice == nil)
        store.reset()
        #expect(store.invites.isEmpty)
    }

    @Test func aTestFlightBuildFlagsTheProfile() async {
        #expect(store.profile?.isBetaTester == false)
        await store.markBetaTesterIfNeeded(isTestFlight: true)
        #expect(store.profile?.isBetaTester == true)
        #expect(backend.profile?.isBetaTester == true)
        #expect(store.profile?.summary.isBetaTester == true)
    }

    @Test func otherBuildsNeverFlagIt() async {
        await store.markBetaTesterIfNeeded(isTestFlight: false)
        #expect(store.profile?.isBetaTester == false)
        #expect(backend.profile?.isBetaTester == false)
    }

    /// One try per session: a failure isn't retried in a loop, and it stays quiet.
    @Test func itAsksOnceEvenWhenTheServerFails() async {
        var reported = false
        store.onSessionProblem = { reported = true }
        backend.nextError = .notAuthenticated
        await store.markBetaTesterIfNeeded(isTestFlight: true)
        await store.markBetaTesterIfNeeded(isTestFlight: true)
        #expect(backend.profile?.isBetaTester == false)
        #expect(store.profile?.isBetaTester == false)
        #expect(store.notice == nil)
        #expect(!reported)
    }

    @Test func guestsGetNoCodesAndNoBadge() async {
        await store.loadGuest(campus: MockFixtures.tec)
        #expect(store.invites.isEmpty)
        await store.loadInvites()
        await store.markBetaTesterIfNeeded(isTestFlight: true)
        #expect(store.invites.isEmpty)
        #expect(backend.profile?.isBetaTester == false)
    }
}
