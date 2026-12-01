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
