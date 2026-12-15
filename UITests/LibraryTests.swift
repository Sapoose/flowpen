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

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"] + extra
        app.launch()
        return app
    }

    private func dismissPopover(_ app: XCUIApplication) {
        let region = app.otherElements["PopoverDismissRegion"]
        if region.waitForExistence(timeout: 2) {
            region.tap()
        } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        }
    }

    func testLibraryColorPopoverAndSettings() throws {
        let app = launch()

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
        attach(app, "11-color-popover")
        dismissPopover(app)

        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["settingsDone"].waitForExistence(timeout: 5))
        attach(app, "12-settings")
        let storage = app.buttons["settingsCat-storage"]
        XCTAssertTrue(storage.waitForExistence(timeout: 5))
        storage.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "storageStats").firstMatch.waitForExistence(timeout: 5))
        attach(app, "12b-settings-storage")
        app.buttons["settingsDone"].tap()
    }

    func testNewNotebookWithTemplate() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["notebookTile-Calculus Sample"].waitForExistence(timeout: 30))

        app.buttons["importButton"].tap()
        let dotted = app.buttons["paper-dotted"]
        XCTAssertTrue(dotted.waitForExistence(timeout: 5))
        dotted.tap()
        attach(app, "15-new-notebook-popover")
        let create = app.buttons["createNotebookButton"]
        XCTAssertTrue(create.exists)
        create.tap()

        // The new notebook opens straight in the editor.
        let back = app.buttons["backButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()

        let created = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebookTile-Untitled'")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 10))
    }

    func testSelectModeMovesToSubject() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["notebookTile-Linear Algebra"].waitForExistence(timeout: 30))

        app.buttons["selectButton"].tap()
        app.buttons["notebookTile-Linear Algebra"].tap()
        XCTAssertTrue(app.staticTexts["selectionCount"].waitForExistence(timeout: 3))
        attach(app, "16-select-mode")
        app.buttons["bulkMove"].tap()
        let history = app.buttons["History"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.tap()

        // The notebook now lives in the History subject.
        let folder = app.buttons["folder-History"]
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.tap()
        XCTAssertTrue(app.buttons["notebookTile-Linear Algebra"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notebookTile-World History"].exists)
    }

    func testDeleteGoesToRecentlyDeletedWithUndo() throws {
        let app = launch()
        let tile = app.buttons["notebookTile-World History"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        sleep(2)
        tile.press(forDuration: 1.2)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()

        // No alert: a banner offers Undo and the tile is gone.
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let undo = app.buttons["bannerAction"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertFalse(tile.exists)
        attach(app, "17-deleted-banner")
        undo.tap()
        XCTAssertTrue(app.buttons["notebookTile-World History"].waitForExistence(timeout: 5))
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
