import XCTest

final class AppUITests: XCTestCase {
    @MainActor func testStreamingReplyAndReadingHistory() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-testing-chat"]
        app.launch()
        let composer = app.descendants(matching: .any).matching(identifier: "message-agent").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        if app.buttons["Continue"].waitForExistence(timeout: 2) { app.buttons["Continue"].tap() }
        composer.typeText("Show me a live reply")
        app.buttons["send-message"].tap()
        let partial = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "This reply is arriving")).firstMatch
        XCTAssertTrue(partial.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Stop"].exists, "Partial text must be visible before the turn finishes")
        let progress = XCTAttachment(screenshot: app.screenshot()); progress.name = "Reply arriving live"; progress.lifetime = .keepAlways; add(progress)

        let earlier = app.staticTexts["Earlier message 1. This conversation stays readable while the next answer arrives."]
        for _ in 0..<7 where !earlier.isHittable { app.scrollViews["conversation-transcript"].swipeDown() }
        XCTAssertTrue(earlier.isHittable)
        XCTAssertTrue(app.buttons["latest-message"].exists)
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["Stop"])
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 15), .completed)
        XCTAssertTrue(earlier.isHittable, "Incoming text must not pull the reader away from history")
        app.buttons["latest-message"].tap()
        let final = app.staticTexts["This reply is arriving live, while the agent is still working. Now it is complete."]
        XCTAssertTrue(final.waitForExistence(timeout: 3))
        XCTAssertTrue(final.isHittable)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Show me a live reply").count, 1)
        let complete = XCTAttachment(screenshot: app.screenshot()); complete.name = "Completed live conversation"; complete.lifetime = .keepAlways; add(complete)

        composer.tap()
        composer.typeText("Keep this follow-up")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["Recent chats"].waitForExistence(timeout: 5))
        app.buttons["Live chat test"].tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Keep this follow-up")
    }

    @MainActor func testConnectionScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.textFields["pairing-link"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["connect-mac"].exists)
        XCTAssertFalse(app.buttons["connect-mac"].isEnabled)
    }
    @MainActor func testLiveMacConversation() throws {
        let app = XCUIApplication()
        app.launch()
        if app.alerts.buttons["Allow"].waitForExistence(timeout: 2) { app.alerts.buttons["Allow"].tap() }
        guard app.buttons["Pocket connection test"].firstMatch.waitForExistence(timeout: 12) else { throw XCTSkip("Needs the paired Pocket QA desktop fixture") }
        app.buttons["Pocket connection test"].firstMatch.tap()
        let composer = app.textViews["message-agent"].exists ? app.textViews["message-agent"].firstMatch : app.textFields["message-agent"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap(); composer.typeText("iPhone says hello")
        app.buttons["send-message"].tap()
        XCTAssertTrue(app.staticTexts["iPhone says hello"].firstMatch.waitForExistence(timeout: 10))
    }
}
