import XCTest

/// Permission before the first AI request. `aiRequestCount` counts the network tasks URLSession
/// really creates. "Allow" makes live calls: reading pre-pass (Haiku, free of quota) and quota.
final class ConsentTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-uitest", "-ai-tier", "haiku", "-ai-request-probe"] + extra
        app.launch()
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func openSampleNotebook() {
        let tile = element("notebookTile-Calculus Sample")
        XCTAssertTrue(tile.waitForExistence(timeout: 90), "sample notebook tile missing")
        tile.tap()
        XCTAssertTrue(element("tool-aiLasso").waitForExistence(timeout: 15), "AI lasso tool missing")
    }

    private func circle() {
        element("tool-aiLasso").tap()
        sleep(1)
        let win = app.windows.firstMatch
        win.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24))
            .press(forDuration: 0.1, thenDragTo: win.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.38)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    private var requestCount: Int { Int(element("aiRequestCount").value as? String ?? "") ?? -1 }

    private func waitForRequests(moreThan n: Int, timeout: TimeInterval = 15) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if requestCount > n { return true }
            usleep(300_000)
        }
        return false
    }

    private func waitGone(_ e: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: e)],
                       timeout: timeout) == .completed
    }

    private func closeTray() {
        // Tap the page above the tray.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45)).tap()
        XCTAssertTrue(waitGone(element("aiChip-solve")), "tray did not close")
    }

    func testAskAllowRememberWithdraw() throws {
        launch(["-AppleLanguages", "(en)", "-AppleLocale", "en_US"])
        openSampleNotebook()
        let allow = element("aiConsentAllow"), notNow = element("aiConsentNotNow")
        XCTAssertFalse(allow.exists, "asked before any AI request")

        // First circle asks; nothing is sent while the sheet is up.
        circle()
        XCTAssertTrue(allow.waitForExistence(timeout: 8), "permission sheet missing")
        XCTAssertTrue(element("aiConsentPrivacy").exists, "privacy link missing")
        sleep(2)
        shot("40-consent-sheet")

        // Not now: the circle and tray stay, nothing is sent.
        notNow.tap()
        XCTAssertTrue(waitGone(allow), "sheet did not close")
        let solve = element("aiChip-solve")
        XCTAssertTrue(solve.waitForExistence(timeout: 3), "selection was lost after Not now")
        sleep(3)
        XCTAssertEqual(requestCount, 0, "a request left without permission")
        shot("41-after-not-now")

        // Asked again on the next try; after Allow the question goes on by itself.
        element("aiChip-summarize").tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 5), "did not ask again")
        allow.tap()
        XCTAssertTrue(element("aiAnswerSurface").waitForExistence(timeout: 10), "question did not continue after Allow")
        XCTAssertTrue(waitForRequests(moreThan: 0), "nothing was sent after Allow")
        XCTAssertTrue(element("aiCaution").waitForExistence(timeout: 90), "no caution line under the answer")
        sleep(2)
        shot("42-answer-caution")
        element("aiCloseButton").tap()

        // Later requests don't ask.
        let before = requestCount
        circle()
        XCTAssertTrue(waitForRequests(moreThan: before), "second circle sent nothing")
        XCTAssertFalse(allow.exists, "asked again after Allow")
        closeTray()

        // Withdraw in Settings: the next request asks again and sends nothing.
        openAISettings()
        XCTAssertTrue(element("aiConsentWithdraw").waitForExistence(timeout: 5), "withdraw button missing")
        XCTAssertTrue(element("aiPrivacyLink").exists, "privacy link missing in Settings")
        sleep(2)
        shot("43-settings-allowed")
        element("aiConsentWithdraw").tap()
        XCTAssertTrue(waitGone(element("aiConsentWithdraw")), "permission was not withdrawn")
        sleep(1)
        shot("44-settings-withdrawn")
        element("settingsDone").tap()
        XCTAssertTrue(element("tool-aiPage").waitForExistence(timeout: 8))
        sleep(1)
        let after = requestCount
        element("tool-aiPage").tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 8), "did not ask after withdrawing")
        sleep(3)
        XCTAssertEqual(requestCount, after, "a request left after withdrawing")
        allow.tap()
        XCTAssertTrue(waitForRequests(moreThan: after), "nothing was sent after allowing again")

        // The answer survives a relaunch.
        app.terminate()
        launch(["-ai-consent", "keep"])
        openSampleNotebook()
        circle()
        XCTAssertTrue(waitForRequests(moreThan: 0), "permission was not remembered")
        XCTAssertFalse(allow.exists, "asked again after a relaunch")
    }

    private func openAISettings() {
        element("moreMenu").tap()
        let settings = element("editorSettings")
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Settings menu item missing")
        settings.tap()
        let ai = element("settingsCat-ai")
        XCTAssertTrue(ai.waitForExistence(timeout: 8), "Settings did not open")
        ai.tap()
    }

    /// Turkish, dark, landscape: the longest text in the smallest height.
    func testSheetTurkishDarkLandscape() throws {
        launch(["-dark", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"])
        openSampleNotebook()
        element("tool-aiPage").tap()
        XCTAssertTrue(element("aiConsentAllow").waitForExistence(timeout: 8), "permission sheet missing")
        sleep(1)
        shot("45-consent-tr-dark")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("46-consent-tr-landscape")
        XCTAssertTrue(element("aiConsentAllow").isHittable && element("aiConsentNotNow").isHittable)
        element("aiConsentNotNow").tap()
        XCTAssertTrue(waitGone(element("aiConsentAllow")), "sheet did not close")

        // Typed question: asked again, and "Not now" keeps the text. (In landscape: on a 13" iPad in
        // portrait the tray re-lays out when the keyboard opens and the field loses focus.)
        let field = element("aiAskField")
        field.tap()
        field.typeText("Why?\n")
        XCTAssertTrue(element("aiConsentAllow").waitForExistence(timeout: 5), "did not ask for a typed question")
        element("aiConsentNotNow").tap()
        XCTAssertTrue(waitGone(element("aiConsentAllow")), "sheet did not close")
        XCTAssertEqual(element("aiAskField").value as? String, "Why?", "typed question was lost")
        XCTAssertEqual(requestCount, 0, "a request left without permission")
    }
}
