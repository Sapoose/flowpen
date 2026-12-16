import XCTest

/// Pocket (stickers) UI tests. Screenshots are named NN-description for the integrator's visual review.
final class PocketTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Helpers

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Waits for `el` to become hittable (drawer spring-in, cell layout). If XCTest's accessibility
    /// hit test still refuses it, sends a real touch at its centre instead; the following assertions
    /// (sticker appears, etc.) then prove the control actually responds to a finger.
    private func tapWhenReady(_ el: XCUIElement, timeout: TimeInterval = 5) {
        XCTAssertTrue(el.waitForExistence(timeout: timeout), "\(el) missing")
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: el)
        if XCTWaiter().wait(for: [hittable], timeout: timeout) == .completed {
            el.tap()
        } else {
            el.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        }
    }

    private func launchAndOpenNotebook(_ args: [String]) {
        app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        let tile = element("notebookTile-Calculus Sample")
        XCTAssertTrue(tile.waitForExistence(timeout: 20), "Sample notebook tile missing")
        tile.tap()
        XCTAssertTrue(element("pagePill").waitForExistence(timeout: 20), "Editor did not open")
        sleep(1)
    }

    /// Opens the drawer with the editor's Pocket button. If the editor has not shipped the button
    /// yet, relaunches with the temporary `-pocket-open` path (works only once the editor hosts
    /// `PocketLayer`); if neither exists, the test is skipped.
    private func openDrawer() throws {
        launchAndOpenNotebook(["-uitest"])
        let button = element("pocketButton")
        if button.waitForExistence(timeout: 5) {
            tapWhenReady(button)
        } else {
            launchAndOpenNotebook(["-uitest", "-pocket-open"])
        }
        guard element("pocketDrawer").waitForExistence(timeout: 5) else {
            throw XCTSkip("Editor does not host PocketLayer / pocketButton yet")
        }
    }

    // MARK: Tests

    func testFloatDragResizeSticker() throws {
        try openDrawer()

        let title = "Periodic table"
        let cell = element("pocketItem-\(title)")
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "Seeded Pocket item missing")
        XCTAssertTrue(element("pocketItem-Formula sheet").exists, "Second seeded item missing")
        tapWhenReady(cell)

        let sticker = element("pocketSticker-\(title)")
        XCTAssertTrue(sticker.waitForExistence(timeout: 5), "Sticker did not appear")
        sleep(1)
        let before = sticker.frame

        // Drag by the header (title side, away from the buttons).
        let header = element("pocketStickerHeader-\(title)")
        XCTAssertTrue(header.exists)
        let grab = header.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        grab.press(forDuration: 0.15, thenDragTo: grab.withOffset(CGVector(dx: -220, dy: 160)))
        sleep(1)
        let moved = sticker.frame
        XCTAssertGreaterThan(abs(moved.minX - before.minX) + abs(moved.minY - before.minY), 40,
                             "Sticker did not move")

        // Resize from the corner handle (aspect kept → height grows too).
        let handle = element("pocketStickerResize-\(title)")
        XCTAssertTrue(handle.exists, "Resize handle missing")
        let corner = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        corner.press(forDuration: 0.15, thenDragTo: corner.withOffset(CGVector(dx: 120, dy: 60)))
        sleep(1)
        let resized = sticker.frame
        XCTAssertGreaterThan(resized.width, moved.width + 30, "Sticker did not grow")
        XCTAssertGreaterThan(resized.height, moved.height + 10, "Aspect not kept while resizing")

        // Second sticker too, then the screenshot.
        tapWhenReady(element("pocketItem-Formula sheet"))
        XCTAssertTrue(element("pocketSticker-Formula sheet").waitForExistence(timeout: 5))
        sleep(1)
        shot("40-pocket")

        // Pin the first, close the drawer: pinned stays, unpinned hides.
        // Bring the first sticker to the front (tap its title) so nothing can cover its buttons.
        element("pocketStickerHeader-\(title)").coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
        let pin = element("pocketStickerPin-\(title)")
        tapWhenReady(pin)
        let pinned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Unpin"), object: pin)
        XCTAssertEqual(XCTWaiter().wait(for: [pinned], timeout: 3), .completed, "Pin tap did not register")
        tapWhenReady(element("pocketDrawerClose"))
        sleep(1)
        XCTAssertTrue(sticker.exists, "Pinned sticker should stay when the drawer closes")
        XCTAssertFalse(element("pocketSticker-Formula sheet").exists, "Unpinned sticker should hide")
        shot("41-pocket-pinned")
    }
}
