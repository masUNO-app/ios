import XCTest

/// Who's going: the report-and-block menu beside each person.
final class WhoIsGoingUITests: XCTestCase {
    /// The whole circle opens the menu, not just the "•••" glyph in its middle.
    @MainActor
    func testReportMenuOpensFromAnywhereOnItsCircle() {
        continueAfterFailure = false
        let app = UITestApp.launch(screen: "who")
        defer { app.terminate() }

        let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Report or block")).firstMatch
        assertHittable(menu, "The first person's menu button")
        XCTAssertGreaterThanOrEqual(menu.frame.width, 30, "\(menu.frame)")

        // Everything on a row is in what VoiceOver reads for it.
        let newcomer = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Ricardo T.", "New here")).firstMatch
        XCTAssertTrue(newcomer.waitForExistence(timeout: 10), "New here is read with the person's name")

        // Near the top edge, then near the left edge: both off the glyph.
        for offset in [CGVector(dx: 0.5, dy: 0.15), CGVector(dx: 0.15, dy: 0.5)] {
            menu.coordinate(withNormalizedOffset: offset).tap()
            let report = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT label BEGINSWITH %@", "Report ", "Report or block")).firstMatch
            XCTAssertTrue(report.waitForExistence(timeout: 5), "Tapping at \(offset) opens the menu")
            // Close it by tapping the sheet's title area.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12)).tap()
            XCTAssertTrue(report.waitForNonExistence(timeout: 5))
        }
    }
}

/// Join details on Event detail: the round night you're in shows its Discord, with Copy.
final class JoinInfoUITests: XCTestCase {
    @MainActor
    func testJoinDetailsShowWithCopyForThePeopleGoing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-liveAuth", "NO", "-esports", "YES", "-mockLocation", "YES", "-screen", "detail-rounds",
                               "-notificationSettingsDelay", "60",
                               "-appLanguage", "system", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        scrollToHittable(app.buttons["copy-join-info"], in: app, "Copy beside the join details")
        let details = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "tec-esports")).firstMatch
        XCTAssertTrue(details.exists, "The round night's Discord")
    }
}

/// An online weekly open plan: join first, add the code, then leave without cancelling it.
final class OpenPlanUITests: XCTestCase {
    @MainActor
    func testFirstToJoinAddsTheCodeAndCanLeave() {
        continueAfterFailure = false
        let app = UITestApp.launch(screen: "detail-open-plan", ["-esports", "YES"])
        defer { app.terminate() }

        assertHittable(app.buttons["detail-count-me-in"], "Count me in")
        app.buttons["detail-count-me-in"].tap()
        // The notifications prompt after a first join.
        assertHittable(app.buttons["Not now"], "The notifications prompt")
        app.buttons["Not now"].tap()
        assertHittable(app.buttons["Add party code"], "The new host is asked for the code")
        keepScreenshot("open-plan-host")
        app.buttons["Add party code"].tap()

        let field = app.descendants(matching: .any)["join-info-field"].firstMatch
        assertHittable(field, "The code field")
        XCTAssertFalse(app.descendants(matching: .any)["game-name-field"].exists, "The name isn't theirs to change")
        keepScreenshot("open-plan-form")
        field.tap()
        field.typeText("Party 7XK2")
        app.buttons["Save changes"].tap()

        assertHittable(app.buttons["Edit details"], "The code is saved")
        app.buttons["Edit details"].tap()
        assertHittable(app.buttons["Leave plan"], "Leave, not Cancel")
        XCTAssertFalse(app.buttons["Cancel plan"].exists)
        app.buttons["Leave plan"].tap()
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "next person to join hosts")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10), "Leaving says what happens to the plan")
        keepScreenshot("open-plan-leave")
        // The dialog's, not the form's behind it.
        app.alerts.buttons["Leave plan"].tap()
        assertHittable(app.buttons["detail-count-me-in"], "Out, and the plan is still on")
    }

    @MainActor
    private func keepScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
