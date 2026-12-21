import CoreLocation
import Foundation
import Testing
@testable import masUNO

/// Virtual plans (esports, played online, pinned at the campus) and Make a plan's typed Activity field.
@MainActor
struct VirtualPlanTests {
    private func store() async -> (GameStore, MockBackend) {
        let backend = MockBackend(esports: true)
        let store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "VirtualPlanTests.\(UUID().uuidString)")!
        )
        await store.load()
        return (store, backend)
    }

    // MARK: Plans

    @Test func anEsportsPlanCanBeVirtual() async throws {
        let (store, _) = await store()
        let form = GameFormViewModel()
        form.sport = try #require(store.postableActivities.first { $0.slug == "valorant" })
        #expect(form.supportsVirtual)
        form.isVirtual = true
        form.name = "Ranked from home"
        form.meetUpSpot = "Lobby 3"
        form.day = form.dayOptions[1]
        form.showsErrors = true
        // No place picked: it isn't needed online.
        #expect(form.placeError == nil)
        #expect(await form.save(in: store))

        let created = try #require(store.lastCreatedID.flatMap(store.game))
        #expect(created.place.isVirtual)
        #expect(created.place.coordinate.latitude == MockFixtures.tec.center.latitude)
        #expect(created.place.coordinate.longitude == MockFixtures.tec.center.longitude)
        #expect(created.meetPoint == nil)

        // Editing starts from Virtual, with no place picked to fall back on.
        let edit = GameFormViewModel(editing: created)
        #expect(edit.isVirtual && edit.place == nil)
    }

    @Test func aSportCantBeVirtual() async throws {
        let (store, backend) = await store()
        let form = GameFormViewModel()
        form.sport = Activity.builtIn[0]
        form.isVirtual = true
        #expect(!form.supportsVirtual && !form.usesVirtual)
        form.showsErrors = true
        #expect(form.placeError != nil)

        var draft = GameDraft(
            activity: Activity.builtIn[0], title: "Online hoops", startsAt: .now.addingTimeInterval(86_400), durationMinutes: 60,
            capacity: 6, notes: nil, place: .virtual(at: MockFixtures.tec.center), meetPoint: nil
        )
        await #expect(throws: DomainError.invalidInput) { try await backend.createGame(draft) }
        draft.activity = Activity.esports[0]
        #expect(try await backend.createGame(draft).place.isVirtual)
        _ = store
    }

    /// "Virtual" at your own school, "Online · IIT" from another one in the region, whose pin it shares.
    @Test func anOnlinePlanSaysWhichSchoolItsFrom() throws {
        var game = try #require(MockFixtures.world(now: .now).games.first { $0.id == MockFixtures.GameID.open })
        let court = game.place.name
        #expect(game.placeLabel(viewerCampus: "DePaul") == court)
        game.place = .virtual(at: MockFixtures.tec.center)
        #expect(game.placeLabel(viewerCampus: "Tec") == "Virtual")
        game.hostSchool = "IIT"
        #expect(game.placeLabel(viewerCampus: "IIT") == "Virtual")
        #expect(game.placeLabel(viewerCampus: "DePaul") == "Online · IIT")
    }

    /// Online plans leave the real map for the Online view, where the activity filter applies too.
    @Test func onlinePlansAreOnTheOnlineViewNotTheMap() async throws {
        let (store, _) = await store()
        let form = GameFormViewModel()
        let valorant = try #require(store.postableActivities.first { $0.slug == "valorant" })
        form.sport = valorant
        form.isVirtual = true
        form.name = "Ranked from home"
        form.day = form.dayOptions[1]
        #expect(await form.save(in: store))
        let posted = try #require(store.lastCreatedID)

        let vm = EventMapViewModel()
        vm.setCampus(MockFixtures.tec)
        #expect(vm.mapEvents(in: store).allSatisfy { !$0.place.isVirtual })
        let online = vm.onlineGames(in: store)
        #expect(online.contains { $0.id == posted })
        #expect(online.allSatisfy { $0.place.isVirtual })

        vm.sportFilter = [valorant]
        #expect(vm.onlineGames(in: store).allSatisfy { $0.activity == valorant })
        vm.sportFilter = [try #require(store.postableActivities.first { $0.slug == "smash" })]
        #expect(!vm.onlineGames(in: store).contains { $0.id == posted })
    }

    /// Bubbles count each country's and city's open lobbies; a lobby whose host campus the server
    /// doesn't name (the demo campus) counts at home.
    @Test func lobbiesAreCountedByCountryAndCity() throws {
        var games = MockFixtures.world(now: .now, esports: true).games.filter(\.place.isVirtual)
        var hidden = try #require(games.first)
        hidden.hostCountry = nil
        hidden.hostCity = nil
        games.append(Game(
            id: UUID(), host: hidden.host, activity: hidden.activity, title: "Demo lobby", startsAt: hidden.startsAt,
            durationMinutes: 60, endsAt: hidden.endsAt, capacity: 5, goingCount: 1, place: hidden.place,
            autoRepost: true, createdAt: .now, hasBlockedAttendee: false
        ))
        let lobbies = OnlineLobbies(places: MockFixtures.onlinePlaces, games: games, homeCountry: "mx", homeCity: "monterrey")
        let us = try #require(lobbies.place("us")), chicagoland = try #require(lobbies.place("chicagoland"))
        let mx = try #require(lobbies.place("mx")), monterrey = try #require(lobbies.place("monterrey"))
        #expect(lobbies.count(in: us) == 2)
        #expect(lobbies.count(in: chicagoland) == 2)
        #expect(lobbies.count(in: mx) == 3)
        #expect(lobbies.count(in: monterrey) == 3)
        #expect(lobbies.cities(in: "us").map(\.id) == ["chicagoland"])
        #expect(lobbies.busiest(lobbies.countries) == 3)
    }

    /// A full lobby is listed in its city but not counted on the bubbles, which say how many
    /// you can still join.
    @Test func fullLobbiesAreListedButNotCounted() throws {
        var games = MockFixtures.world(now: .now, esports: true).games.filter(\.place.isVirtual)
        let index = try #require(games.firstIndex { $0.id == MockFixtures.GameID.onlineIIT })
        games[index].goingCount = games[index].capacity
        let lobbies = OnlineLobbies(places: MockFixtures.onlinePlaces, games: games, homeCountry: "mx", homeCity: "monterrey")
        let us = try #require(lobbies.place("us")), chicagoland = try #require(lobbies.place("chicagoland"))
        #expect(lobbies.games(in: chicagoland).count == 2)
        #expect(lobbies.count(in: chicagoland) == 1)
        #expect(lobbies.count(in: us) == 1)
        #expect(lobbies.openCount == games.count - 1)
    }

    /// A lobby from another country is far away; one at home, an in-person plan, or one whose
    /// country isn't known isn't.
    @Test func aLobbyInAnotherCountryIsFarAway() throws {
        let world = MockFixtures.world(now: .now, esports: true)
        let chicago = try #require(world.games.first { $0.id == MockFixtures.GameID.onlineIIT })
        let monterrey = try #require(world.games.first { $0.id == MockFixtures.GameID.onlineTec })
        #expect(chicago.isFarAway(from: "mx"))
        #expect(!chicago.isFarAway(from: "us"))
        #expect(!monterrey.isFarAway(from: "mx"))
        #expect(!chicago.isFarAway(from: nil))
        var court = try #require(world.games.first { $0.id == MockFixtures.GameID.open })
        court.hostCountry = "us"
        #expect(!court.isFarAway(from: "mx"))
        #expect(chicago.farAwayLine == "Far away · United States · may lag")
    }

    /// The camera opens on your country, and "World" never zooms in closer than half the world.
    @Test func theOnlineViewOpensOnYourCountry() throws {
        let model = OnlineMapViewModel()
        let mexico = try #require(MockFixtures.onlinePlaces.first { $0.id == "mx" })
        model.sizeChanged(CGSize(width: 402, height: 874), home: mexico)
        #expect(model.camera.center == mexico.point)
        #expect(abs(model.camera.width - 402 / 0.22) < 0.5)
        let world = model.worldCamera(MockFixtures.onlinePlaces.filter { $0.kind == .country })
        #expect(world.width <= 402 / 0.45 + 0.5 && world.width >= model.minimumWidth)
        model.showCountry(mexico, cities: [])
        #expect(model.openCountry == "mx")
        model.recenter(home: mexico)
        #expect(model.level == .countries)
    }

    /// A new plan sends `p_is_virtual` only when it's virtual; an edit always does, since leaving it
    /// out keeps the plan virtual.
    @Test func paramsSayVirtualWhenTheyHaveTo() throws {
        func keys(_ params: GameDraftParams) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(params)) as? [String: Any])
        }
        var draft = GameDraft(
            activity: Activity.esports[0], title: "Ranked", startsAt: .now, durationMinutes: 60, capacity: 5,
            notes: nil, place: MockFixtures.Places.gameRoom, meetPoint: nil
        )
        #expect(try keys(GameDraftParams(draft))["p_is_virtual"] == nil)
        #expect(try keys(GameDraftParams(id: UUID(), draft))["p_is_virtual"] as? Bool == false)
        draft.place = .virtual(at: MockFixtures.tec.center)
        #expect(try keys(GameDraftParams(draft))["p_is_virtual"] as? Bool == true)
    }

    @Test func aServerFromBeforeVirtualPlansSaysNoKindIsOne() throws {
        let row = """
        {"slug":"esports","label_en":"Esports","label_es":"Esports","item_label_en":"Game","item_label_es":"Juego",
         "title_placeholder_en":"e.g.","title_placeholder_es":"p. ej.","gear_en":null,"gear_es":null,
         "default_art":"screen","supports_rotation":true,"sort_order":2,"active":true}
        """
        let kind = try JSONDecoder().decode(ActivityKindRow.self, from: Data(row.utf8)).kind
        #expect(!kind.supportsVirtual)
        let now = try JSONDecoder().decode(ActivityKindRow.self, from: Data(row.replacingOccurrences(of: #""active":true"#, with: #""active":true,"supports_virtual":true"#).utf8)).kind
        #expect(now.supportsVirtual)
    }

    // MARK: Activity field

    private let all = Activity.builtIn + Activity.esports

    private func search(_ query: String) -> [String] {
        ActivitySearch.matches(query, in: all, name: \.labelEN).map(\.slug)
    }

    @Test func searchRanksNameStartsFirst() {
        #expect(search("").count == all.count)
        #expect(search("val").first == "valorant")
        // Punctuation and case don't matter.
        #expect(search("csgo").first == "csgo")
        // A word in the name.
        #expect(search("smash").first == "smash")
        #expect(search("fight") == ["streetfighter"])
        #expect(search("zzz").isEmpty)
        // "Mario Kart" starts with "ma"; "Marvel Rivals" and "Minecraft"… keep catalog order among equals.
        #expect(Array(search("ma").prefix(2)) == ["mariokart", "marvelrivals"])
    }

    @Test func completionFillsTheRestOfTheName() {
        #expect(ActivitySearch.completion(of: "Valo", to: "Valorant") == "rant")
        #expect(ActivitySearch.completion(of: "valo", to: "Valorant") == "rant")
        #expect(ActivitySearch.completion(of: "Valorant", to: "Valorant") == nil)
        #expect(ActivitySearch.completion(of: "rant", to: "Valorant") == nil)
        #expect(ActivitySearch.completion(of: "", to: "Valorant") == nil)
    }
}

/// Join details (party code, Discord or WhatsApp link): set with a new plan, online or in person,
/// read only by the people going, and checked like notes.
@MainActor
struct JoinInfoTests {
    private func store() async -> (GameStore, MockBackend) {
        let backend = MockBackend(esports: true)
        let store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "JoinInfoTests.\(UUID().uuidString)")!
        )
        await store.load()
        return (store, backend)
    }

    private func onlinePlan(in store: GameStore) throws -> GameFormViewModel {
        let form = GameFormViewModel()
        form.sport = try #require(store.postableActivities.first { $0.slug == "valorant" })
        form.isVirtual = true
        form.name = "Need a 5th"
        form.day = form.dayOptions[1]
        return form
    }

    @Test func aNewOnlinePlanKeepsItsJoinDetails() async throws {
        let (store, _) = await store()
        let form = try onlinePlan(in: store)
        form.joinInfo = "  Party code 7XK2  "
        #expect(await form.save(in: store))
        let id = try #require(store.lastCreatedID)
        #expect(store.joinInfoByGame[id] == "Party code 7XK2")

        // An edit starts from them and only sends a change.
        let edit = GameFormViewModel(editing: try #require(store.game(id)))
        await edit.loadJoinInfo(from: store)
        #expect(edit.joinInfo == "Party code 7XK2")
        edit.joinInfo = ""
        #expect(await edit.save(in: store))
        #expect(store.joinInfoByGame[id] == nil)
    }

    @Test func joinDetailsFollowTheTextRules() async throws {
        let (store, _) = await store()
        let form = try onlinePlan(in: store)
        form.joinInfo = "join at https://example.com"
        #expect(!(await form.save(in: store)))
        #expect(form.joinInfoError != nil)
        #expect(form.firstInvalidField == .joinInfo)
        form.joinInfo = String(repeating: "a", count: GameDraft.joinInfoLimit + 10)
        #expect(form.joinInfo.count == GameDraft.joinInfoLimit)
    }

    // MARK: Group chat links (1.1.1)

    @Test func aPastedInviteLosesItsHTTPSoItSaves() {
        #expect(JoinLink.normalized("https://discord.gg/abc123") == "discord.gg/abc123")
        #expect(JoinLink.normalized("Join: https://www.discord.com/invite/Ab-9_x tonight") == "Join: discord.com/invite/Ab-9_x tonight")
        #expect(JoinLink.normalized("http://chat.whatsapp.com/KxZ9") == "chat.whatsapp.com/KxZ9")
        // Any other link stays as typed, so it's still refused.
        #expect(JoinLink.normalized("https://example.com/discord.gg") == "https://example.com/discord.gg")
        #expect(TextFilter.hasLink(JoinLink.normalized("https://example.com")))
        #expect(!TextFilter.hasLink(JoinLink.normalized("https://discord.gg/abc123")))
    }

    @Test func discordAndWhatsAppInvitesOpen() throws {
        let discord = try #require(JoinLink.firstInvite(in: "Party code 7XK2, discord.gg/abc123"))
        #expect(discord.url == URL(string: "https://discord.gg/abc123"))
        #expect(discord.app == .discord)
        let whatsApp = try #require(JoinLink.firstInvite(in: "https://chat.whatsapp.com/KxZ9aB"))
        #expect(whatsApp.url == URL(string: "https://chat.whatsapp.com/KxZ9aB"))
        #expect(whatsApp.app == .whatsApp)
        #expect(JoinLink.firstInvite(in: "DISCORD.COM/invite/Ab9")?.url == URL(string: "https://discord.com/invite/Ab9"))
        // A handle or a look-alike host isn't an invite.
        #expect(JoinLink.firstInvite(in: "Discord hana#1") == nil)
        #expect(JoinLink.firstInvite(in: "notdiscord.gg/abc") == nil)
        #expect(JoinLink.firstInvite(in: "evil.discord.gg/abc") == nil)
    }

    @Test func anInPersonPlanKeepsItsGroupChatLink() async throws {
        let (store, _) = await store()
        let form = GameFormViewModel()
        form.sport = try #require(store.postableActivities.first { $0.kind == "sport" })
        form.name = "Pickup after class"
        form.day = form.dayOptions[1]
        form.place = MockFixtures.Places.basketballCourts
        form.joinInfo = "https://chat.whatsapp.com/KxZ9aB"
        #expect(await form.save(in: store))
        let id = try #require(store.lastCreatedID)
        #expect(store.joinInfoByGame[id] == "chat.whatsapp.com/KxZ9aB")

        // An in-person edit starts from them too.
        let edit = GameFormViewModel(editing: try #require(store.game(id)))
        await edit.loadJoinInfo(from: store)
        #expect(edit.joinInfo == "chat.whatsapp.com/KxZ9aB")
    }

    @Test func onlyThePeopleGoingReadThem() async throws {
        let (store, _) = await store()
        // You're in the round night: its Discord shows.
        await store.loadJoinInfo(MockFixtures.GameID.roundNight)
        #expect(store.joinInfoByGame[MockFixtures.GameID.roundNight] == MockFixtures.joinInfo[MockFixtures.GameID.roundNight])
        // Not going: nothing is read.
        await store.loadJoinInfo(MockFixtures.GameID.roundNightOpen)
        #expect(store.joinInfoByGame[MockFixtures.GameID.roundNightOpen] == nil)
    }

    @Test func onlyTheHostSetsThem() async throws {
        let (_, backend) = await store()
        await #expect(throws: DomainError.notAllowed) {
            try await backend.setJoinInfo(gameID: MockFixtures.GameID.roundNight, "mine now")
        }
    }

    // MARK: Campus-only plans (1.1)

    /// The Illinois Tech Smash lobby is campus-only: a Tec student sees it, can't join it, and gets
    /// "Illinois Tech students only" where "Count me in" would be.
    @Test func aCampusOnlyPlanAtAnotherSchoolIsSeenButNotJoined() async throws {
        let (store, backend) = await store()
        let smash = try #require(store.game(MockFixtures.GameID.onlineIITLater))
        #expect(smash.campusOnly && smash.hostCampusID == MockFixtures.iit.id)
        #expect(store.isClosedToMe(smash))
        #expect(smash.campusOnlyLabel == "Illinois Tech students only")
        await #expect(throws: DomainError.notAllowed) { try await backend.joinGame(id: smash.id) }

        // The other IIT lobby is open to everyone.
        let valorant = try #require(store.game(MockFixtures.GameID.onlineIIT))
        #expect(!store.isClosedToMe(valorant))

        // Chicagoland's "open" count leaves the locked one out, as it does a full one.
        let games = [smash, valorant]
        let lobbies = OnlineLobbies(
            places: MockFixtures.onlinePlaces, games: games, homeCountry: "mx", homeCity: "monterrey",
            closedIDs: store.closedToMeIDs(games)
        )
        let chicagoland = try #require(lobbies.place("chicagoland"))
        #expect(lobbies.games(in: chicagoland).count == 2)
        #expect(lobbies.count(in: chicagoland) == 1)
    }

    @Test func aHostCanKeepAPlanToTheirCampus() async throws {
        let (store, _) = await store()
        let form = GameFormViewModel()
        form.sport = try #require(store.postableActivities.first { $0.slug == "valorant" })
        form.isVirtual = true
        form.name = "Tec only ranked"
        form.day = form.dayOptions[1]
        form.campusOnly = true
        #expect(await form.save(in: store))

        let created = try #require(store.lastCreatedID.flatMap(store.game))
        #expect(created.campusOnly && created.hostCampusID == MockFixtures.tec.id)
        // Your own campus-only plan isn't closed to you.
        #expect(!store.isClosedToMe(created))

        // Editing starts from it, and can turn it off.
        let edit = GameFormViewModel(editing: created)
        #expect(edit.campusOnly)
        edit.campusOnly = false
        #expect(await edit.save(in: store))
        #expect(store.game(created.id)?.campusOnly == false)
    }

    /// Filter plans › Only my campus keeps Tec's lobbies and drops Illinois Tech's.
    @Test func onlyMyCampusFiltersToYourSchool() async throws {
        let (store, _) = await store()
        let vm = EventMapViewModel()
        vm.setCampus(store.campus)
        let all = vm.onlineGames(in: store)
        #expect(all.contains { $0.hostCampusID == MockFixtures.iit.id })

        vm.myCampusOnly = true
        let mine = vm.onlineGames(in: store)
        #expect(!mine.isEmpty && mine.count < all.count)
        #expect(mine.allSatisfy { $0.hostCampusID == nil || $0.hostCampusID == MockFixtures.tec.id })
        #expect(vm.activeFilterCount == 1)
        vm.resetFilters()
        #expect(!vm.myCampusOnly)
    }
}

/// Online weekly open plans (1.2.1): the first to join hosts, can leave, and changes only the code and notes.
@MainActor
struct OpenPlanTests {
    private let lucia = MockFixtures.person(31, "Lucía", "M", 2026)

    private func joined(others: [PersonSummary] = []) async throws -> (GameStore, MockBackend, UUID) {
        let backend = MockBackend(esports: true)
        let store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "OpenPlanTests.\(UUID().uuidString)")!
        )
        let id = backend.postOpenPlan(others: others)
        await store.load()
        await store.loadGame(id)
        await store.join(id)
        return (store, backend, id)
    }

    @Test func theFirstToJoinHostsAndTheSecondWaitsForTheCode() async throws {
        let (store, _, id) = try await joined()
        let mine = try #require(store.game(id))
        #expect(mine.isAssignedHost && mine.canLeave)
        let detail = EventDetailViewModel(eventID: id)
        #expect(detail.headline(for: mine) == "You're in, and you're hosting!")
        #expect(detail.noteLabel(for: mine) == "About this plan")
        #expect(detail.waitingForCode(mine) == nil)

        let (other, _, _) = try await joined(others: [lucia])
        let theirs = try #require(other.game(id))
        #expect(theirs.myRole == .player && !theirs.isAssignedHost)
        #expect(detail.waitingForCode(theirs) == "The party code shows up here once Lucía adds it.")
    }

    @Test func theFormSavesOnlyTheCodeAndNotes() async throws {
        let (store, _, id) = try await joined()
        let before = try #require(store.game(id))
        let form = GameFormViewModel(editing: before)
        #expect(form.isAssignedHost)
        form.joinInfo = "Party code 7XK2"
        form.notes = "NA servers"
        // Hidden fields can't sneak a change in.
        form.name = "My plan"
        #expect(await form.save(in: store))
        #expect(store.joinInfoByGame[id] == "Party code 7XK2")
        let after = try #require(store.game(id))
        #expect(after.notes == "NA servers" && after.title == before.title && after.startsAt == before.startsAt)
    }

    @Test func leavingHandsThePlanOver() async throws {
        let (store, backend, id) = try await joined()
        backend.simulateJoin(lucia, id: id)
        await store.loadGame(id)
        await store.leave(id)
        let game = try #require(store.game(id))
        #expect(game.myRole == nil && !game.isCancelled)
        #expect(game.goingCount == 1 && game.host.id == lucia.id)
    }

    @Test func aPlanYouMadeStillCantBeLeft() async throws {
        let (store, _, _) = try await joined()
        let id = MockFixtures.GameID.hosting
        await store.loadGame(id)
        #expect(try !#require(store.game(id)).canLeave)
        await store.leave(id)
        #expect(store.game(id)?.isHostedByMe == true)
    }
}
