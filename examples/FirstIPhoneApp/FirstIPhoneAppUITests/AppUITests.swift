import XCTest

final class AppUITests: XCTestCase {
    @MainActor func testAddsTask() {
        let app = XCUIApplication()
        app.launch()
        let field = app.textFields["new-item"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("UI smoke test")
        app.buttons["add-item"].tap()
        XCTAssertTrue(app.switches["UI smoke test"].firstMatch.waitForExistence(timeout: 5))
    }
}
