import CoreLocation
import Foundation
import MapKit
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

    @Test func theOnlineFilterKeepsOnlyOnlinePlans() async throws {
        let (store, _) = await store()
        let form = GameFormViewModel()
        form.sport = try #require(store.postableActivities.first { $0.slug == "valorant" })
        form.isVirtual = true
        form.name = "Ranked from home"
        form.day = form.dayOptions[1]
        #expect(await form.save(in: store))

        let vm = EventMapViewModel()
        vm.setCampus(MockFixtures.tec)
        let all = vm.mapEvents(in: store)
        vm.onlineOnly = true
        #expect(vm.activeFilterCount == 1)
        let online = vm.mapEvents(in: store)
        #expect(!online.isEmpty && online.count < all.count)
        #expect(online.allSatisfy { $0.place.isVirtual })
        vm.resetFilters()
        #expect(!vm.onlineOnly && vm.mapEvents(in: store).count == all.count)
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

/// Join details (party code, Discord): set with a new online plan, read only by the people going,
/// and checked like notes.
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
}

/// Map layers (1.0 stretch): region bubbles when zoomed out, heat at city zoom, nothing when off.
@MainActor
struct MapLayerTests {
    private func store(layersOn: Bool = true) async -> (GameStore, MockBackend) {
        let backend = MockBackend(esports: true)
        backend.mapLayersEnabled = layersOn
        let store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "MapLayerTests.\(UUID().uuidString)")!
        )
        await store.load()
        return (store, backend)
    }

    private func settle(_ vm: EventMapViewModel, span: CLLocationDegrees) {
        vm.cameraSettled(on: MKCoordinateRegion(
            center: MockFixtures.tec.center, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
        ))
    }

    @Test func theZoomPicksTheLayer() {
        let vm = EventMapViewModel()
        #expect(vm.mapLayer == .pins)
        settle(vm, span: University.mapSpan.latitudeDelta)
        #expect(vm.mapLayer == .pins)
        settle(vm, span: 0.2)
        #expect(vm.mapLayer == .heat)
        settle(vm, span: 8)
        #expect(vm.mapLayer == .regions)
    }

    @Test func layersCountPlansAndNeverPeople() async throws {
        let (store, _) = await store()
        await store.loadMapLayers()
        let chicago = try #require(store.regionCounts.first { $0.region == "chicagoland" })
        #expect(chicago.name == "Chicagoland" && chicago.label == "Chicagoland · 14 open")
        let home = try #require(store.regionCounts.first { $0.region == "monterrey" })
        #expect(home.openCount > 0)
        #expect(!store.heatCells.isEmpty && store.heatCells.allSatisfy { $0.weight > 0 })
        // Cells sit at cell centers, never on a plan's exact spot.
        for game in store.mapGames() where !game.place.isVirtual {
            #expect(!store.heatCells.contains { $0.latitude == game.place.latitude && $0.longitude == game.place.longitude })
        }
    }

    @Test func switchedOffThereIsNothingToDraw() async {
        let (store, _) = await store(layersOn: false)
        await store.loadMapLayers()
        #expect(store.regionCounts.isEmpty && store.heatCells.isEmpty)
    }

    @Test func aRegionsNameReadsWell() {
        let region = RegionCount(region: "rio-grande", latitude: 0, longitude: 0, openCount: 1)
        #expect(region.name == "Rio Grande" && region.label == "Rio Grande · 1 open")
    }
}
