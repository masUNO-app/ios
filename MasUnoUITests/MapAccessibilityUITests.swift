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
        // Full plans are listed too, as "full".
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR label ENDSWITH %@", "room for", "full"))
        XCTAssertEqual(rows.count, count)

        // Opens the game's detail. Not by its back button: on the open iPhone Duo the detail's back
        // button sits in the side column, not a navigation bar.
        rows.firstMatch.tap()
        XCTAssertTrue(app.buttons["Who's going"].waitForExistence(timeout: 10))
    }

    /// A full plan stays on the map, grey and tagged "Full". Its popup offers a spot alert and
    /// the bookmark, never "Count me in".
    @MainActor
    func testAFullPlanCanBeWatchedButNotJoined() {
        let app = launch(screen: "popup-full")
        defer { app.terminate() }

        let pin = app.buttons["Padel: Padel at Distrito Tec"]
        XCTAssertTrue(pin.waitForExistence(timeout: 20))
        XCTAssertTrue((pin.value as? String ?? "").hasPrefix("Full, "), pin.value as? String ?? "")
        let alert = app.buttons["Alert me if a spot opens, Padel at Distrito Tec"]
        assertHittable(alert, "a full plan's popup offers a spot alert")
        XCTAssertFalse(app.buttons["Count me in, Padel at Distrito Tec"].exists, "and no way to join")
        XCTAssertTrue(app.buttons["Bookmark"].exists, "and the bookmark")

        alert.tap()
        XCTAssertTrue(app.buttons["Spot alert is on, Padel at Distrito Tec"].waitForExistence(timeout: 5))
    }

    /// Saving from the popup keeps it open. On iOS 18 a tap in the popup used to read as a tap on
    /// the empty map and close it.
    @MainActor
    func testBookmarkingFromThePopupKeepsItOpen() {
        let app = launch(screen: "popup")
        defer { app.terminate() }

        let join = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Count me in")).firstMatch
        assertHittable(join, "the popup opens")
        app.buttons["Bookmark"].tap()
        XCTAssertTrue(app.buttons["Remove bookmark"].waitForExistence(timeout: 5), "the plan is saved")
        XCTAssertTrue(join.exists, "and the popup stays open")
    }

    /// "Only open plans" takes full plans off the map.
    @MainActor
    func testOnlyOpenPlansHidesFullPins() {
        let app = launch(screen: "filter")
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["Padel: Padel at Distrito Tec"].waitForExistence(timeout: 20), "full plans are on the map")
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Only open plans")).firstMatch
        scrollToHittable(toggle, in: app, "the filter has Only open plans")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Show ")).firstMatch
        scrollToHittable(show, in: app, "and a Show button")
        show.tap()
        XCTAssertTrue(app.buttons["Padel: Padel at Distrito Tec"].waitForNonExistence(timeout: 10), "the full pin goes")
        XCTAssertTrue(app.buttons["Basketball: After-work hoops"].exists, "open ones stay")
    }

    /// After too many quick leaves, "Count me in" is "Join in 4:59", greyed out, counting down.
    @MainActor
    func testALockedJoinCountsDown() {
        let app = launch(screen: "join-locked")
        defer { app.terminate() }

        let locked = app.buttons["Joining is paused, After-work hoops"]
        XCTAssertTrue(locked.waitForExistence(timeout: 20), "the popup's join is paused")
        XCTAssertFalse(locked.isEnabled)
        XCTAssertTrue((locked.value as? String ?? "").hasPrefix("Opens in 4:"), locked.value as? String ?? "")
        XCTAssertFalse(app.buttons["Count me in, After-work hoops"].exists)
    }
}
