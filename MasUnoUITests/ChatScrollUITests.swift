import XCTest

/// Keep the latest conversation visible through keyboard and composer layout changes.
final class ChatScrollUITests: XCTestCase {
    @MainActor private func launchChat() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-liveAuth", "NO", "-esports", "NO", "-mockLocation", "YES", "-screen", "chat-long",
                               "-chatScrollUITest", "YES",
                               "-appLanguage", "system", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let cancel = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Cancel"]
        if cancel.exists { cancel.tap() }
        return app
    }

    @MainActor func testTypingInLongChatKeepsLatestMessagesVisible() {
        let app = launchChat()
        defer { app.terminate() }

        let latest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Message 60")).firstMatch
        assertVisible(latest)
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        assertVisible(latest)
        composer.typeText("Checking the chat while I type a longer message that wraps onto multiple lines in the composer.")
        assertVisible(latest)
        XCTAssertLessThanOrEqual(latest.frame.maxY, composer.frame.minY)
        XCTAssertTrue(app.keyboards.firstMatch.exists)

        app.buttons["chat-test-receive"].tap()
        let incoming = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "New live message")).firstMatch
        assertVisible(incoming)
        XCTAssertTrue((composer.value as? String)?.contains("Checking the chat") == true, "A live refresh must retain the draft")
        XCTAssertTrue(app.keyboards.firstMatch.exists)

        app.buttons["Send"].tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Checking the chat while I type")).firstMatch
        XCTAssertFalse((composer.value as? String)?.contains("Checking the chat") == true)
        assertVisible(sent)
        // Allow room for the timestamp and padding below the last bubble.
        let gap = composer.frame.minY - sent.frame.maxY
        XCTAssertGreaterThanOrEqual(gap, 0)
        XCTAssertLessThan(gap, 64, "Sending must keep the last bubble next to the composer")
    }

    @MainActor func testReadingOlderMessagesIsPreservedWhileTypingAndReceiving() {
        let app = launchChat()
        defer { app.terminate() }
        let latest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Message 60")).firstMatch
        assertVisible(latest)
        // Move far enough into history that an incoming message must preserve the reader's place.
        for _ in 0..<3 where latest.isHittable {
            app.scrollViews.firstMatch.swipeDown(velocity: .slow)
        }
        XCTAssertFalse(latest.isHittable)
        // Bubbles read "Sam L.: Message 12".
        let messages = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", ".*: Message [0-9]+"))
        guard let visible = messages.allElementsBoundByIndex.first(where: \.isHittable) else {
            XCTFail("Expected an older message on screen")
            return
        }
        let anchor = app.staticTexts[visible.label]
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        composer.tap()
        composer.typeText("Replying while reading earlier messages")
        assertVisible(anchor)
        app.buttons["chat-test-receive"].tap()
        let latestMessage = app.descendants(matching: .any).matching(identifier: "chat-test-latest").firstMatch
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "New live message"), object: latestMessage)
        XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 20), .completed)
        assertVisible(anchor)
        XCTAssertFalse(latest.isHittable, "Receiving must not pull someone away from older messages")

        app.buttons["Send"].tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Replying while reading earlier messages")).firstMatch
        XCTAssertFalse((composer.value as? String)?.contains("Replying while reading") == true)
        assertVisible(sent)
    }

    @MainActor func testReadingEarlierPagesSurvivesBackgroundRefresh() {
        let app = launchChat()
        defer { app.terminate() }
        let latest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Message 60")).firstMatch
        assertVisible(latest)
        let earlier = app.buttons["Earlier messages"]
        // iOS 18 reports rows behind a safe-area inset as hittable. The pinned card's last
        // label has 12 pt of card padding and 8 pt of outer padding below it; clear both
        // before tapping, so XCTest cannot send the tap to the card covering the button.
        let timelineTop = app.staticTexts["No meet-up spot yet"].frame.maxY + 20
        func earlierIsVisible() -> Bool {
            earlier.isHittable && earlier.frame.minY >= timelineTop
        }
        for _ in 0..<8 where !earlierIsVisible() {
            app.scrollViews.firstMatch.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(earlierIsVisible(), "Earlier messages must be below the pinned card before tapping")
        earlier.tap()
        let scrollState = app.descendants(matching: .any).matching(identifier: "chat-test-latest").firstMatch
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "64 messages"), object: scrollState)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 10), .completed, "Earlier page: \(scrollState.label)")
        // The original fixture is older than the newest 50-message page. Anchor to it rather
        // than swiping past a short numbered bubble while looking for a particular message.
        let anchor = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Net's up on the far court")).firstMatch
        for _ in 0..<5 where !anchor.isHittable {
            app.scrollViews.firstMatch.swipeDown(velocity: .slow)
        }
        assertVisible(anchor)
        XCTAssertFalse(latest.isHittable)

        XCUIDevice.shared.press(.home)
        app.activate()
        assertVisible(anchor)
        XCTAssertFalse(latest.isHittable, "Resuming must restore the earlier page instead of jumping to the latest")
        app.buttons["chat-test-receive"].tap()
        let newest = app.descendants(matching: .any).matching(identifier: "chat-test-latest").firstMatch
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "New live message"), object: newest)
        XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 20), .completed)
        assertVisible(anchor)
    }

    @MainActor func testFollowingLatestSurvivesBackgroundRefresh() {
        let app = launchChat()
        defer { app.terminate() }
        let latest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Message 60")).firstMatch
        assertVisible(latest)
        XCUIDevice.shared.press(.home)
        app.activate()
        assertVisible(latest)
        app.buttons["chat-test-receive"].tap()
        assertVisible(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "New live message")).firstMatch)
    }

    /// 20 s, like the launch waits: on a loaded CI runner one hittable lookup can take 3 s or more, so a
    /// 5 s wait can time out before its first answer even though the message is on screen. The wait still
    /// returns as soon as the element is visible.
    @MainActor private func assertVisible(_ element: XCUIElement, timeout: TimeInterval = 20,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: timeout), .completed,
                       "The conversation row must remain visible", file: file, line: line)
    }
}
