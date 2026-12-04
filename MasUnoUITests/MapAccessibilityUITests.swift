import XCTest

/// What VoiceOver gets on the map (A11Y-02): pins that say more than their title, group pins that
/// name their sports and open their list, and the List games sheet. Custom actions and focus aren't
/// visible to XCUITest, so `-screen all-games` opens the sheet that "List plans" opens.
final class MapAccessibilityUITests: XCTestCase {
    @MainActor
    private func launch(screen: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-liveAuth", "NO", "-esports", "NO", "-mockLocation", "YES", "-screen", screen,
            "-notificationSettingsDelay", "60",
            "-appLanguage", "system", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        return app
    }

    @MainActor
    func testPinsReadTheirTagRoomAndTime() {
        let app = launch(screen: "map")
        defer { app.terminate() }

        let pin = app.buttons["Basketball: After-work hoops"]
        XCTAssertTrue(pin.waitForExistence(timeout: 20))
        let value = pin.value as? String ?? ""
        // The fixture starts in about 35 minutes, so late in the evening it's tomorrow's game.
        XCTAssertTrue(value.hasPrefix("Soon, Room for 4 more, Today, ")
                      || value.hasPrefix("Soon, Room for 4 more, Tomorrow, "), value)
        XCTAssertTrue(value.contains(", starts in "), value)
        XCTAssertFalse(value.contains("·"), value)
        XCTAssertFalse(pin.isSelected)
    }

    @MainActor
    func testOpenPopupMarksItsPinSelected() {
        let app = launch(screen: "popup")
        defer { app.terminate() }

        let summary = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH %@", "After-work hoops, Basketball")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Basketball: After-work hoops"].isSelected)
    }

    /// Tapping a second pin while a popup is open moves the popup to it, without closing the first.
    @MainActor
    func testTappingAnotherPinMovesThePopup() {
        let app = launch(screen: "popup")
        defer { app.terminate() }

        let first = app.buttons["Basketball: After-work hoops"]
        XCTAssertTrue(app.otherElements.matching(NSPredicate(format: "label BEGINSWITH %@", "After-work hoops, Basketball"))
            .firstMatch.waitForExistence(timeout: 20))
        let pins = app.buttons.matching(NSPredicate(format: "value CONTAINS %@ AND label != %@", "Room for", first.label))
        let second = pins.allElementsBoundByIndex.first { $0.isHittable }
        guard let second else { return XCTFail("No second pin on screen") }
        let title = String(second.label.split(separator: ":", maxSplits: 1).last ?? "").trimmingCharacters(in: .whitespaces)
        second.tap()

        XCTAssertTrue(app.otherElements.matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
            .firstMatch.waitForExistence(timeout: 10), "The popup moved to \(title)")
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testGroupPinNamesItsSportsAndListsThem() {
        let app = launch(screen: "groups")
        defer { app.terminate() }

        // `-screen groups` zooms out until games share pins. How many pins depends on the screen and
        // the OS's map (iOS 18 can leave a soccer-only group beside the mixed one), so take the
        // biggest group. The map is still clustering at first, so wait for the pins to settle rather
        // than reading them once.
        let groups = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "plans here"))
        XCTAssertTrue(groups.firstMatch.waitForExistence(timeout: 20))
        let mixed = groups.matching(NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Basketball", " and "))
        let settled = mixed.firstMatch.waitForExistence(timeout: 10)
        let all = groups.allElementsBoundByIndex.map { "\($0.label): \($0.value as? String ?? "")" }.joined(separator: " | ")
        XCTAssertTrue(settled, all)
        let group = mixed.allElementsBoundByIndex.max {
            (Int($0.label.split(separator: " ").first ?? "") ?? 0) < (Int($1.label.split(separator: " ").first ?? "") ?? 0)
        } ?? groups.firstMatch

        group.tap()
        XCTAssertTrue(app.staticTexts["Close enough to share a pin. Zoom in to see each one."].waitForExistence(timeout: 5))
    }

    @MainActor
    func testListGamesSheetListsEveryGameOnTheMap() {
        let app = launch(screen: "all-games")
        defer { app.terminate() }

        let chip = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "plans nearby")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 20))
        // Titled like the chip, without the group pin's line.
        XCTAssertTrue(app.staticTexts[chip.label].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Close enough to share a pin. Zoom in to see each one."].exists)
        let count = Int(chip.label.split(separator: " ").first ?? "") ?? 0
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "room for"))
        XCTAssertEqual(rows.count, count)

        // Opens the game: the sheet closes and the back button names the map.
        rows.firstMatch.tap()
        XCTAssertTrue(app.navigationBars.buttons["Map"].waitForExistence(timeout: 10))
    }
}

/// Map layers (1.0 stretch): zoomed out to whole regions, a bubble per region replaces the pins,
/// and tapping one zooms into it. `-mapSpan` opens the map zoomed out, since a simulated pinch pans.
/// `SHOT_DIR` (TEST_RUNNER_SHOT_DIR) saves screenshots for review.
final class MapLayersUITests: XCTestCase {
    @MainActor
    private func shoot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    @MainActor
    func testRegionBubblesWhenZoomedOut() {
        continueAfterFailure = false
        let app = UITestApp.launch(screen: "map", ["-mapSpan", "40"])
        defer { app.terminate() }

        let home = app.buttons["region-bubble-monterrey"]
        assertHittable(home, "The campus's region once the map shows whole regions")
        XCTAssertTrue(home.label.hasPrefix("Monterrey · "), home.label)
        // Chicagoland's bubble is drawn too, but half off this screen, where XCUITest can't see it;
        // MapLayerTests checks its count.
        XCTAssertFalse(app.buttons["Basketball: After-work hoops"].exists, "No pins under the bubbles")
        shoot("map-regions")

        home.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: home)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "Tapping one zooms in")
        // Zoomed to the city, the heat layer is under the pins again.
        sleep(3)
        shoot("map-heat")
    }
}
