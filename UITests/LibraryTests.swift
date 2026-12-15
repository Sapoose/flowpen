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

        sleep(2) // let the first-page previews finish loading so the tile view is stable
        tile.press(forDuration: 1.2)
        let colorItem = app.buttons["Color & Icon"]
        XCTAssertTrue(colorItem.waitForExistence(timeout: 5))
        colorItem.tap()

        let swatch = app.buttons["colorSwatch-coral"]
        XCTAssertTrue(swatch.waitForExistence(timeout: 5))
        swatch.tap()
        attach(app, "11-color-sheet")
        let done = app.descendants(matching: .any).matching(identifier: "colorSheetDone").firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() } else { app.buttons["Done"].firstMatch.tap() }

        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "settingsDone").firstMatch.waitForExistence(timeout: 5)
                      || app.buttons["Done"].firstMatch.waitForExistence(timeout: 2))
        attach(app, "12-settings")
        app.swipeUp()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "storageStats").firstMatch.waitForExistence(timeout: 5))
        attach(app, "12b-settings-storage")
        let sDone = app.descendants(matching: .any).matching(identifier: "settingsDone").firstMatch
        if sDone.exists { sDone.tap() } else { app.buttons["Done"].firstMatch.tap() }
    }

    func testLibrarySortByName() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"]
        app.launch()
        XCTAssertTrue(app.buttons["notebookTile-Calculus Sample"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "onboarding").firstMatch.exists)

        app.buttons["sortButton"].tap()
        let byName = app.buttons["Name"].firstMatch
        XCTAssertTrue(byName.waitForExistence(timeout: 5))
        byName.tap()

        // Alphabetical: "Calculus Sample" comes before "World History".
        let first = app.buttons["notebookTile-Calculus Sample"]
        let last = app.buttons["notebookTile-World History"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        // Same row when the tops are within a few points (a subject label above a title shifts a tile).
        if abs(first.frame.minY - last.frame.minY) < 40 {
            XCTAssertLessThan(first.frame.minX, last.frame.minX)
        } else {
            XCTAssertLessThan(first.frame.minY, last.frame.minY)
        }
        attach(app, "14-library-sorted")

        // Restore the default so later runs start from "Recently opened".
        app.buttons["sortButton"].tap()
        let recent = app.buttons["Recently opened"].firstMatch
        if recent.waitForExistence(timeout: 5) { recent.tap() }
    }

    func testLibraryDark() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-dark"]
        app.launch()
        XCTAssertTrue(app.buttons["notebookTile-Calculus Sample"].waitForExistence(timeout: 30))
        attach(app, "13-library-dark")
    }
}
