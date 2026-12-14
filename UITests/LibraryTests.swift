import XCTest

final class LibraryTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testLibraryColorSheetAndSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"]
        app.launch()

        let tile = app.buttons["notebookTile-Calculus Sample"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["importButton"].exists)
        attach(app, "10-library")

        tile.press(forDuration: 1.2)
        let colorItem = app.buttons["Color & Icon"]
        XCTAssertTrue(colorItem.waitForExistence(timeout: 5))
        colorItem.tap()

        let swatch = app.buttons["colorSwatch-coral"]
        XCTAssertTrue(swatch.waitForExistence(timeout: 5))
        swatch.tap()
        attach(app, "11-color-sheet")
        app.buttons["colorSheetDone"].tap()

        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["settingsDone"].waitForExistence(timeout: 5))
        attach(app, "12-settings")
        app.buttons["settingsDone"].tap()
    }

    func testLibraryDark() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-AppleInterfaceStyle", "Dark"]
        app.launch()
        XCTAssertTrue(app.buttons["notebookTile-Calculus Sample"].waitForExistence(timeout: 30))
        attach(app, "13-library-dark")
    }
}
