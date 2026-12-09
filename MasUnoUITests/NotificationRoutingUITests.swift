import XCTest

/// Use real push routing and SwiftUI destinations, including notification cleanup callbacks.
final class NotificationRoutingUITests: XCTestCase {
    @MainActor private func openNotification(screen: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-liveAuth", "NO", "-esports", "NO", "-mockLocation", "YES", "-screen", screen,
                               "-notificationSettingsDelay", "60",
                               "-appLanguage", "system", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let cancel = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Cancel"]
        if cancel.exists { cancel.tap() }
        return app
    }

    @MainActor private func openLink(_ string: String) throws {
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: string)))
        // iOS may confirm the first custom-scheme open. Use the system opener so an already
        // running app stays alive, exercising the same route replacement as a warm push tap.
        let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if open.waitForExistence(timeout: 3) { open.tap() }
    }

    @MainActor func testChatNotificationOpensChatAndCanGoBackToTheGame() {
        let app = openNotification(screen: "push-chat")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Mute chat"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.state, .runningForeground)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["detail-open-chat"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor func testGameNotificationOpensTheGame() {
        let app = openNotification(screen: "push-game")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["detail-open-chat"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor func testWarmLinksSwitchChatModelsAndHandleUnavailableChat() throws {
        let app = openNotification(screen: "push-chat")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Mute chat"].waitForExistence(timeout: 20))
        try openLink("masuno://game/00000000-0000-0000-0000-00000000A005/chat")
        let hostedMessage = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Should we bring bibs?")).firstMatch
        XCTAssertTrue(hostedMessage.waitForExistence(timeout: 20))
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        composer.tap()
        composer.typeText("Hosted chat reply")
        app.buttons["Send"].tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "You: Hosted chat reply")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 20))
        try openLink("masuno://game/00000000-0000-0000-0000-00000000A004/chat")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Net's up on the far court")).firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(sent.exists, "A different chat must not retain the previous chat's model")
        XCUIDevice.shared.press(.home)
        try openLink("masuno://game/00000000-0000-0000-0000-00000000A001/chat")
        XCTAssertTrue(app.staticTexts["This chat isn't available."].waitForExistence(timeout: 20))
        XCTAssertEqual(app.state, .runningForeground)
    }
}
