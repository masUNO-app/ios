import XCTest

/// The practice round by tapping, as someone new would (Figma "Onboarding, reimagined", 0R): the
/// spotlit pin and buttons must take taps through the dimmed map.
final class OnboardingPracticeUITests: XCTestCase {
    @MainActor func testJoiningThenHostingAPretendPlan() {
        let app = UITestApp.launch(screen: "onboarding-welcome")
        defer { app.terminate() }

        assertHittable(app.buttons["Show me how it works"], "Welcome opens")
        app.buttons["Show me how it works"].tap()

        assertHittable(app.buttons["Basketball"], "What do you play? lists the sports")
        app.buttons["Basketball"].tap()
        app.buttons["Continue"].tap()

        assertHittable(app.buttons["Start practice round"], "How do you want to start? opens")
        app.buttons["Start practice round"].tap()

        let pin = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Basketball:")).firstMatch
        assertHittable(pin, "The spotlit pin takes a tap")
        pin.tap()

        let countMeIn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Count me in")).firstMatch
        assertHittable(countMeIn, "The plan's card opens")
        countMeIn.tap()

        assertHittable(app.buttons["Try hosting a plan too"], "You land on the court")
        app.buttons["Try hosting a plan too"].tap()

        assertHittable(app.buttons["Make a plan"], "Make a plan is spotlit")
        app.buttons["Make a plan"].tap()

        assertHittable(app.buttons["Create plan"], "The form opens, filled in")
        app.buttons["Create plan"].tap()

        assertHittable(app.buttons["Keep this plan"], "Your plan is ready")
        app.buttons["Keep this plan"].tap()

        XCTAssertTrue(app.staticTexts["Practice round done"].waitForExistence(timeout: 20), "Make it official says the practice is done")
        XCTAssertTrue(app.buttons["Create account"].exists)

        // Not ready to sign up: browse instead.
        app.buttons["Browse without an account"].tap()
        assertBrowsingAsGuest(app)
    }

    /// Welcome offers browsing without an account, beside "I already have an account".
    @MainActor func testBrowsingWithoutAnAccountFromWelcome() {
        let app = UITestApp.launch(screen: "onboarding-welcome")
        defer { app.terminate() }

        assertHittable(app.buttons["I already have an account"], "Welcome opens")
        assertHittable(app.buttons["Browse without an account"], "Browsing sits beside it")
        app.buttons["Browse without an account"].tap()
        assertBrowsingAsGuest(app)
    }

    /// Picks a campus when asked (more than one is open), then lands on the guest map.
    @MainActor private func assertBrowsingAsGuest(_ app: XCUIApplication) {
        let browse = app.buttons["Browse plans"]
        if browse.waitForExistence(timeout: 5) {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "@")).firstMatch.tap()
            browse.tap()
        }
        XCTAssertTrue(app.buttons["Account"].waitForExistence(timeout: 20), "The guest map opens")
    }
}
