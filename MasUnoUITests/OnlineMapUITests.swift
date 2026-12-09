import XCTest

/// The Online view (1.0): the map-mode button switches maps and is remembered; bubbles go from
/// countries to cities to a city's lobbies; a lobby in another country is tagged "Far away" and
/// asks before you join. The mock student is at Tec, in Mexico; Illinois Tech's lobbies are in the
/// United States.
final class OnlineMapUITests: XCTestCase {
    /// Esports on: the online lobbies are esports fixtures. Without a screen, the app opens on the
    /// last map.
    @MainActor
    private func launch(screen: String?) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-liveAuth", "NO", "-esports", "YES", "-mockLocation", "YES",
                               "-notificationSettingsDelay", "60",
                               "-appLanguage", "system", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            + (screen.map { ["-screen", $0] } ?? [])
        app.launch()
        return app
    }

    @MainActor
    func testTheModeButtonSwitchesMapsAndIsRemembered() {
        var app = launch(screen: "inperson")
        let button = app.buttons["map-mode-button"]
        // On the open iPhone Duo the bottom toolbar's accessibility frame covers the window, so
        // XCUITest calls the floating buttons (this one and recenter) not hittable, though a tap
        // at the button lands on it. Tap where it is, as a person would.
        XCTAssertTrue(button.waitForExistence(timeout: 20), "the map-mode button is on the map")
        XCTAssertEqual(button.label, "Show online lobbies")
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertHittable(app.buttons["Mexico, 2 open lobbies"], "the Online view opens on your country")
        XCTAssertEqual(button.label, "Show in-person map")
        app.terminate()

        app = launch(screen: nil)
        defer { app.terminate() }
        assertHittable(app.buttons["Mexico, 2 open lobbies"], "the Online view comes back after a relaunch")
        app.buttons["map-mode-button"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Mexico, 2 open lobbies"].waitForNonExistence(timeout: 10),
                      "and the button goes back to the in-person map")
    }

    @MainActor
    func testJoiningALobbyInAnotherCountryAsksFirst() {
        let app = launch(screen: "online")
        defer { app.terminate() }

        // Two lobbies in Chicagoland, but the Smash one is kept to Illinois Tech, so only one is open
        // to this Tec student.
        let usa = app.buttons["United States, 1 open lobby"]
        assertHittable(usa, "another country has a bubble")
        usa.tap()
        let chicagoland = app.buttons["Chicagoland, 1 open lobby"]
        assertHittable(chicagoland, "a country shows its cities")
        chicagoland.tap()

        XCTAssertTrue(app.staticTexts["Chicagoland lobbies"].waitForExistence(timeout: 10), "a city lists its lobbies")
        let locked = app.buttons["Illinois Tech students only, Smash online friendlies"]
        XCTAssertTrue(locked.waitForExistence(timeout: 5), "a campus-only lobby at another school is listed")
        XCTAssertFalse(locked.isEnabled, "but can't be joined")
        let tagged = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Far away, United States, may lag")).firstMatch
        XCTAssertTrue(tagged.waitForExistence(timeout: 5), "a lobby in another country is tagged")

        app.buttons["Count me in, Need a 5th, Valorant"].tap()
        XCTAssertTrue(app.staticTexts["Join anyway?"].waitForExistence(timeout: 5), "joining it asks first")
        app.buttons["Join anyway"].tap()
        XCTAssertTrue(app.buttons["detail-open-chat"].waitForExistence(timeout: 20), "and goes through")
    }

    @MainActor
    func testALobbyAtHomeJoinsWithoutAsking() {
        let app = launch(screen: "online")
        defer { app.terminate() }

        let mexico = app.buttons["Mexico, 2 open lobbies"]
        assertHittable(mexico, "your country has a bubble")
        mexico.tap()
        let monterrey = app.buttons["Monterrey, 2 open lobbies"]
        assertHittable(monterrey, "with its city")
        monterrey.tap()

        let join = app.buttons["Count me in, Need a 5th for ranked"]
        assertHittable(join, "a lobby at home")
        join.tap()
        XCTAssertTrue(app.buttons["detail-open-chat"].waitForExistence(timeout: 20), "joins right away")
        XCTAssertFalse(app.staticTexts["Join anyway?"].exists)
    }

    /// Signed out, the Online view has every campus's lobbies, and joining one asks for an account
    /// (not whether a far-away lobby suits you).
    @MainActor
    func testAGuestBrowsesLobbiesAndIsAskedForAnAccount() {
        let app = launch(screen: "guest")
        defer { app.terminate() }

        let button = app.buttons["map-mode-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 20), "a guest has the map-mode button")
        if button.label == "Show online lobbies" {
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let usa = app.buttons["United States, 2 open lobbies"]
        assertHittable(usa, "the Online view shows another country's lobbies")
        usa.tap()
        let chicagoland = app.buttons["Chicagoland, 2 open lobbies"]
        assertHittable(chicagoland, "and its cities")
        chicagoland.tap()

        let join = app.buttons["Count me in, Need a 5th, Valorant"]
        assertHittable(join, "a city lists its lobbies")
        join.tap()
        XCTAssertTrue(app.staticTexts["Join with a student account"].waitForExistence(timeout: 10),
                      "joining asks for an account")
        XCTAssertFalse(app.staticTexts["Join anyway?"].exists)
    }
}
