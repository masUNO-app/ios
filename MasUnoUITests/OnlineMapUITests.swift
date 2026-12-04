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

        let usa = app.buttons["United States, 2 open lobbies"]
        assertHittable(usa, "another country has a bubble")
        usa.tap()
        let chicagoland = app.buttons["Chicagoland, 2 open lobbies"]
        assertHittable(chicagoland, "a country shows its cities")
        chicagoland.tap()

        XCTAssertTrue(app.staticTexts["Chicagoland lobbies"].waitForExistence(timeout: 10), "a city lists its lobbies")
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
}
