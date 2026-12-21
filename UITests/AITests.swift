import XCTest

/// AI module UI flow. Makes 3 live AI calls (reading pre-pass + Summarize + one follow-up), forced to Haiku.
final class AITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uitest", "-ai-tier", "haiku", "-ai-consent", "granted"]
        app.launch()
    }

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

    /// Waits until the answer finished streaming (the Copy action appears only when done).
    private func waitForAnswer(timeout: TimeInterval = 60) {
        let copy = element("aiCopyButton")
        let ok = copy.waitForExistence(timeout: timeout)
        if !ok {
            shot("3x-answer-timeout")
            if element("aiErrorState").exists || element("aiQuotaState").exists {
                XCTFail("AI answered with an error state")
            } else {
                XCTFail("AI answer did not finish within \(Int(timeout)) s")
            }
        }
    }

    func testLassoChipsAnswerFollowupHistory() throws {
        openSampleNotebook()

        // 1. AI lasso around a question region (a diagonal drag; the lasso closes into its bounding shape).
        element("tool-aiLasso").tap()
        sleep(1)
        let lassoAttach = XCTAttachment(string: "aiLassoView exists: \(element("aiLassoView").exists)\n" + app.debugDescription)
        lassoAttach.name = "29-tree-after-tool"; lassoAttach.lifetime = .keepAlways; add(lassoAttach)
        shot("29-ai-tool")
        let win = app.windows.firstMatch
        let start = win.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24))
        let end = win.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.38))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)

        sleep(1)
        shot("29b-after-drag")
        let summarize = element("aiChip-summarize")
        XCTAssertTrue(summarize.waitForExistence(timeout: 5), "quick-action chips did not appear")
        XCTAssertTrue(element("aiChip-solve").exists)
        XCTAssertTrue(element("aiChip-hint").exists && element("aiChip-check").exists, "secondary actions missing")
        XCTAssertTrue(element("aiAskField").exists, "Ask field missing")
        XCTAssertTrue(element("aiTryFirstToggle").exists, "Try-first toggle missing")
        // The tray must not move under the finger when the reading lands (fixed order, reserved row).
        let hintFrameBefore = element("aiChip-hint").frame
        let summarizeFrameBefore = summarize.frame
        // "I read…" pre-pass (live call #1, Haiku, free of quota). Soft: never block the flow on it.
        if !element("aiReadingRow").waitForExistence(timeout: 12) {
            let note = XCTAttachment(string: "Reading pre-pass did not arrive within 12 s.")
            note.name = "30a-no-reading"
            note.lifetime = .keepAlways
            add(note)
        }
        sleep(1) // let the staggered spring-in settle
        shot("30-chips")
        XCTAssertEqual(element("aiChip-hint").frame, hintFrameBefore, "main action moved when the reading arrived")
        XCTAssertEqual(summarize.frame, summarizeFrameBefore, "secondary action moved when the reading arrived")

        // 2. Summarize → streamed answer (live call #1).
        summarize.tap()
        XCTAssertTrue(element("aiAnswer").waitForExistence(timeout: 10), "answer surface missing")
        waitForAnswer()
        let web = app.webViews["aiAnswer"]
        // WebKit's accessibility tree is slow/flaky on CI simulators; the Copy button above already
        // proves the answer finished streaming, so this is only a soft wait before the screenshot.
        if !web.staticTexts.firstMatch.waitForExistence(timeout: 10) { sleep(3) }
        shot("31-answer-panel")

        // 2b. Model-suggested follow-ups (soft check: Haiku usually, but not always, returns them).
        if !element("aiSuggestion-0").waitForExistence(timeout: 2) {
            let note = XCTAttachment(string: "No AI-suggested follow-ups after the answer (model omitted the block).")
            note.name = "31a-no-suggestions"
            note.lifetime = .keepAlways
            add(note)
        }

        // 2c. Write/draw reply: open the paper, draw a stroke, cancel (no AI call).
        let draw = element("aiDrawButton")
        if draw.waitForExistence(timeout: 3) {
            draw.tap()
            let canvas = element("aiDrawCanvas")
            XCTAssertTrue(canvas.waitForExistence(timeout: 3), "draw canvas missing")
            let a = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
            let b = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
            a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.05)
            shot("31b-draw-reply")
            element("aiDrawCancel").tap()
            // Gone from the hierarchy (or at least no longer on screen), and the answer UI is back.
            let gone = XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false OR hittable == false"), object: canvas)], timeout: 6)
            if gone != .completed { shot("31c-draw-not-closed") }
            XCTAssertEqual(gone, .completed, "draw pad did not close")
            XCTAssertTrue(element("aiFollowupField").waitForExistence(timeout: 3), "follow-up field did not return")
        }

        // 3. Switch to the floating card.
        element("aiModeToggle").tap()
        sleep(1)
        shot("32-answer-card")

        // 4. Follow-up (live call #2).
        let field = element("aiFollowupField")
        XCTAssertTrue(field.exists, "follow-up field missing")
        let simpler = element("aiFollowup-simpler")
        XCTAssertTrue(simpler.exists, "follow-up chips missing")
        simpler.tap()
        // Copy disappears while streaming, then returns when the follow-up is done.
        let copy = element("aiCopyButton")
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                           object: copy)], timeout: 5)
        waitForAnswer()
        shot("33-followup")

        // 5. History.
        element("aiHistoryButton").tap()
        XCTAssertTrue(element("aiHistoryRow").waitForExistence(timeout: 5), "history row missing")
        shot("34-history")

        // Leave the app docked for the next run.
        element("aiHistoryClose").tap()
        if element("aiModeToggle").waitForExistence(timeout: 3) { element("aiModeToggle").tap() }
    }
}
