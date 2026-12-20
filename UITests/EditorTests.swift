import XCTest

/// Editor module UI tests. Screenshots are named NN-description for the integrator's visual review.
final class EditorTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        launchAndOpen(["-uitest"])
    }

    private func launchAndOpen(_ args: [String]) {
        app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        let tile = element("notebookTile-Calculus Sample")
        XCTAssertTrue(tile.waitForExistence(timeout: 20), "Sample notebook tile missing")
        tile.tap()
        XCTAssertTrue(element("pagePill").waitForExistence(timeout: 20), "Editor did not open")
        resetDockToTopIfNeeded()
        sleep(1)
    }

    // MARK: Helpers

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var canvas: XCUIElement {
        let pdf = element("pdfView")
        return pdf.exists ? pdf : app.windows.firstMatch
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    /// Finger drag that PencilKit records as a stroke (-uitest enables `.anyInput` for drawing tools).
    private func stroke(from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat)) {
        point(a.0, a.1).press(forDuration: 0.05, thenDragTo: point(b.0, b.1))
    }

    /// Slow drag: many touch samples (exercises the live smoothing / builder).
    private func slowStroke(from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat)) {
        point(a.0, a.1).press(forDuration: 0.05, thenDragTo: point(b.0, b.1),
                              withVelocity: .slow, thenHoldForDuration: 0.05)
    }

    private func strokeCount() -> Int {
        Int((element("inkStrokeCount").value as? String) ?? "") ?? -1
    }

    private func waitForStrokeCount(_ check: (Int) -> Bool, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check(strokeCount()) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private func selectEraserMode(_ label: String) {
        element("tool-eraser").tap()
        if element("eraserMode").waitForExistence(timeout: 1) == false { element("tool-eraser").tap() }
        if element("eraserMode").waitForExistence(timeout: 3) {
            let b = app.buttons[label]
            if b.exists { b.tap() }
            dismissPopover()
        }
    }

    private func pillValue() -> String {
        let pill = element("pagePill")
        _ = pill.waitForExistence(timeout: 5)   // the pill animates back after the jump field closes
        return (pill.value as? String) ?? ""
    }

    private func totalPages() -> Int {
        Int(pillValue().split(separator: "/").last?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
    }

    private func waitForPill(prefix: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pillValue().hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func dismissPopover() {
        // Tap a neutral spot on the top bar area (popover dimming view swallows the tap).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).tap()
        sleep(1)
    }

    private func resetDockToTopIfNeeded() {
        let toolbar = element("toolbar")
        guard toolbar.waitForExistence(timeout: 5) else { return }
        if toolbar.frame.height > toolbar.frame.width {
            element("toolbarGrabber").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.2, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
            sleep(1)
        }
    }

    // MARK: Tests

    func test1_InkAndTools() throws {
        shot("20-editor")

        // Pen is the default tool (persisted tool options, tool itself always starts as pen).
        stroke(from: (0.30, 0.40), to: (0.65, 0.42))
        stroke(from: (0.30, 0.46), to: (0.55, 0.52))
        stroke(from: (0.35, 0.56), to: (0.70, 0.50))
        sleep(1)
        XCTAssertTrue(element("undoButton").isEnabled, "Undo should be enabled after drawing")
        shot("21-ink")

        // Pen options popover.
        element("tool-pen").tap()
        XCTAssertTrue(element("penColor-2").waitForExistence(timeout: 3))
        shot("22-pen-options")
        element("penColor-2").tap()
        element("penWidth-2").tap()
        dismissPopover()
        // Each tool panel, for visual review (fit, centring, insets, Turkish lengths).
        element("tool-highlighter").tap()
        element("tool-highlighter").tap()
        if element("toolOptions-highlighter").waitForExistence(timeout: 3) { shot("22b-highlighter-options") }
        dismissPopover()
        element("tool-eraser").tap()
        element("tool-eraser").tap()
        if element("toolOptions-eraser").waitForExistence(timeout: 3) { shot("22c-eraser-options") }
        dismissPopover()
        element("tool-lasso").tap()
        element("tool-lasso").tap()
        if element("toolOptions-lasso").waitForExistence(timeout: 3) { shot("22d-lasso-options") }
        dismissPopover()
        element("tool-pen").tap()
        stroke(from: (0.30, 0.62), to: (0.65, 0.64))

        // Highlighter.
        element("tool-highlighter").tap()
        stroke(from: (0.25, 0.30), to: (0.70, 0.30))
        stroke(from: (0.25, 0.34), to: (0.60, 0.34))

        // Eraser (partial), then stroke mode.
        element("tool-eraser").tap()
        stroke(from: (0.40, 0.38), to: (0.40, 0.66))
        element("tool-eraser").tap()        // options
        if element("eraserMode").waitForExistence(timeout: 3) {
            let stroke = app.buttons["Stroke"]
            if stroke.exists { stroke.tap() }
            dismissPopover()
        }
        self.stroke(from: (0.55, 0.38), to: (0.55, 0.66))

        // Undo / redo.
        let undo = element("undoButton")
        let redo = element("redoButton")
        undo.tap()
        undo.tap()
        XCTAssertTrue(redo.isEnabled, "Redo should be enabled after undo")
        redo.tap()

        // Two-finger tap = undo, three-finger tap = redo (hand mode: fingers don't draw).
        element("tool-hand").tap()
        // XCUITest has no coordinate-based multi-finger tap, and the "pdfView" element is reported
        // as covered by PDFKit's own subviews. Target the page's text element (on the page, below
        // the top bar) so both fingers land on the page — a full-window target put the fingers on
        // the bar's edges and tapped Back.
        let page = app.textViews.allElementsBoundByIndex.first { $0.frame.width > 300 && $0.frame.height > 200 && $0.frame.minY > 60 }
        if let page {
            page.twoFingerTap()
            sleep(1)
            XCTAssertTrue(element("pagePill").exists, "Two-finger tap must not leave the editor")
            XCTAssertTrue(redo.isEnabled, "Two-finger tap should undo")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test2_ScrollJumpThumbnails() throws {
        // Hand mode: everything scrolls.
        element("tool-hand").tap()
        for _ in 0..<8 { canvas.swipeUp(velocity: .fast) }
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(element("pagePill").exists)
        shot("23-scrolled")
        for _ in 0..<8 { canvas.swipeDown(velocity: .fast) }
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)

        // Page pill jump.
        element("pagePill").tap()
        let field = element("pageJumpField")
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("10")
        element("pageJumpGo").tap()
        XCTAssertTrue(waitForPill(prefix: "10 /"), "Expected page 10, got \(pillValue())")
        sleep(1)
        shot("24-jump")

        // Thumbnails: non-modal side panel; it opens scrolled to the current page (10), and its
        // list is lazy, so page 1's cell is not created there — wait for the panel / current page.
        element("thumbnailsButton").tap()
        XCTAssertTrue(element("thumbnailsClose").waitForExistence(timeout: 5), "Thumbnails panel did not open")
        XCTAssertTrue(element("thumb-10").waitForExistence(timeout: 5), "Current page thumbnail missing")
        sleep(2)                            // let background thumbnails render
        shot("25-thumbnails")
        let target = element("thumb-9").exists ? 9 : 11
        element("thumb-\(target)").tap()
        XCTAssertTrue(waitForPill(prefix: "\(target) /"), "Expected page \(target), got \(pillValue())")
        XCTAssertTrue(element("thumbnailsClose").exists, "Panel should stay open")
        element("thumbnailsButton").tap()   // same button closes it
        sleep(1)
        XCTAssertFalse(element("thumbnailsClose").exists, "Panel should close")
    }

    func test3_Search() throws {
        // Search is a non-modal trailing side bar.
        element("searchButton").tap()
        let field = element("searchField")
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("derivative")
        XCTAssertTrue(element("searchResult-0").waitForExistence(timeout: 10), "No search results for 'derivative'")
        sleep(1)
        shot("26-search")
        element("searchResult-0").tap()
        sleep(1)
        XCTAssertTrue(element("searchPanel").exists || element("searchField").exists, "Search panel should stay open")

        // Opening another side bar closes search (only one at a time).
        element("thumbnailsButton").tap()
        XCTAssertTrue(element("thumb-1").waitForExistence(timeout: 5))
        XCTAssertFalse(element("searchField").exists, "Search should close when thumbnails open")
        element("thumbnailsButton").tap()
        sleep(1)

        // Settings opens full screen and returns to the exact same page.
        let pageBefore = pillValue()
        element("moreMenu").tap()
        let settingsItem = element("editorSettings")
        if settingsItem.waitForExistence(timeout: 3) {
            settingsItem.tap()
            var done = element("settingsDone")
            if !done.waitForExistence(timeout: 5) { done = app.buttons["Done"].firstMatch }
            XCTAssertTrue(done.waitForExistence(timeout: 3), "Settings did not open")
            done.tap()
            XCTAssertTrue(element("pagePill").waitForExistence(timeout: 5))
            XCTAssertEqual(pillValue(), pageBefore, "Editor should return to the same page after Settings")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test4_InsertSpace() throws {
        element("tool-hand").tap()
        let before = totalPages()

        // Insert: the page grows in place (one continuous page, no new page cards).
        point(0.5, 0.45).press(forDuration: 1.0)
        XCTAssertTrue(element("space-medium").waitForExistence(timeout: 3), "Insert space menu did not appear")
        element("space-medium").tap()
        sleep(1)
        XCTAssertEqual(totalPages(), before, "Inserting space must not add pages")
        shot("27-space")

        // The new space is active: resize it with its bottom handle (undoable).
        let handle = element("spaceResizeHandle")
        if handle.waitForExistence(timeout: 3) {
            handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 4)))
            sleep(1)
            shot("27b-space-resized")
            XCTAssertEqual(totalPages(), before)
            element("undoButton").tap()
            sleep(1)
        }

        // Long-press inside the new space offers "Remove space".
        point(0.5, 0.52).press(forDuration: 1.0)
        let remove = element("space-remove")
        XCTAssertTrue(remove.waitForExistence(timeout: 3), "Long-press inside a space should offer Remove space")
        remove.tap()
        let confirm = element("confirmRemoveSpace")
        if confirm.waitForExistence(timeout: 1) { confirm.tap() }
        sleep(1)
        XCTAssertEqual(totalPages(), before)

        // Same spot is regular page content again; undo brings the space back.
        point(0.5, 0.52).press(forDuration: 1.0)
        XCTAssertTrue(element("space-medium").waitForExistence(timeout: 3), "Space should be gone after removal")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).tap()   // dismiss menu
        sleep(1)
        let undo = element("undoButton")
        XCTAssertTrue(undo.isEnabled, "Removing a space should be undoable")
        undo.tap()
        sleep(1)
        point(0.5, 0.52).press(forDuration: 1.0)
        XCTAssertTrue(element("space-remove").waitForExistence(timeout: 3), "Undo should restore the space")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test6_ErasePreviewAndZoom() throws {
        // Relaunch with the UI-test hook that keeps the stroke-eraser preview after lift.
        app.terminate()
        launchAndOpen(["-uitest", "-erasePreviewHold"])

        stroke(from: (0.30, 0.40), to: (0.70, 0.42))
        stroke(from: (0.30, 0.46), to: (0.70, 0.48))
        stroke(from: (0.30, 0.52), to: (0.70, 0.54))
        sleep(1)

        // Whole-stroke eraser: touched strokes fade, removed only on the next touch/lift commit.
        selectEraserMode("Stroke")
        stroke(from: (0.50, 0.36), to: (0.50, 0.50))
        sleep(1)
        shot("21b-erase-preview")

        // Zoomed ink sharpness.
        element("tool-pen").tap()
        stroke(from: (0.35, 0.60), to: (0.60, 0.66))
        stroke(from: (0.36, 0.66), to: (0.58, 0.60))
        sleep(1)
        element("tool-hand").tap()
        canvas.pinch(withScale: 3, velocity: 2)
        sleep(2)                            // let PDFKit + PencilKit re-render at the new scale
        shot("29-ink-zoomed")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test7_InkEngine() throws {
        // Pen: several slow strokes (many points each) + a highlighter stroke.
        element("tool-pen").tap()
        if element("penColor-0").waitForExistence(timeout: 1) { dismissPopover() }   // pen was already active
        slowStroke(from: (0.25, 0.40), to: (0.70, 0.46))
        slowStroke(from: (0.25, 0.48), to: (0.70, 0.42))
        slowStroke(from: (0.30, 0.55), to: (0.62, 0.60))
        element("tool-highlighter").tap()
        slowStroke(from: (0.22, 0.34), to: (0.75, 0.34))
        XCTAssertTrue(waitForStrokeCount { $0 >= 4 }, "Expected ≥ 4 strokes, got \(strokeCount())")
        shot("30-ink-engine")

        // Zoom ×3: tiles re-render crisp once the pinch settles.
        element("tool-hand").tap()
        canvas.pinch(withScale: 3, velocity: 2)
        sleep(2)
        shot("29-ink-zoomed")
        canvas.pinch(withScale: 0.34, velocity: -2)
        sleep(1)

        // Partial eraser cuts strokes immediately.
        selectEraserMode("Partial")
        let before = strokeCount()
        stroke(from: (0.47, 0.36), to: (0.47, 0.62))
        sleep(1)
        XCTAssertNotEqual(strokeCount(), before, "Partial erase should change the strokes")
        shot("31-partial-erase")

        // Lasso (diagonal drag = rectangle select), then drag the selection.
        element("tool-lasso").tap()
        stroke(from: (0.16, 0.30), to: (0.80, 0.66))
        sleep(1)
        stroke(from: (0.50, 0.47), to: (0.50, 0.72))
        sleep(1)
        shot("32-lasso-move")

        // Undo / redo.
        let undo = element("undoButton")
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        XCTAssertTrue(element("redoButton").isEnabled)
        element("redoButton").tap()
        sleep(1)

        // Close and reopen: ink persisted.
        let saved = strokeCount()
        XCTAssertGreaterThan(saved, 0)
        element("backButton").tap()
        let tile = element("notebookTile-Calculus Sample")
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        XCTAssertTrue(element("pagePill").waitForExistence(timeout: 10))
        XCTAssertTrue(waitForStrokeCount { $0 == saved }, "Reopened page should have \(saved) strokes, got \(strokeCount())")
        shot("33-ink-reopened")
    }

    func test8_StressHeavyInk() throws {
        let start = Date()
        app.terminate()
        launchAndOpen(["-uitest", "-seedHeavyInk"])
        element("tool-hand").tap()
        for _ in 0..<14 { canvas.swipeUp(velocity: .fast) }
        canvas.pinch(withScale: 2.5, velocity: 2)
        sleep(1)
        for _ in 0..<4 { canvas.swipeUp(velocity: .fast) }
        canvas.pinch(withScale: 0.4, velocity: -2)
        for _ in 0..<14 { canvas.swipeDown(velocity: .fast) }
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "App must survive heavy ink scrolling/zooming")
        XCTAssertTrue(element("pagePill").exists)
        shot("34-heavy-ink")
        XCTAssertLessThan(Date().timeIntervalSince(start), 300, "Stress run took too long")
    }

    func test9_ViewOptions() throws {
        // Page tones are drawn by the pages themselves. "Dark pages" is only offered for notebooks
        // made of blank pages; the sample is a PDF, so it must not be offered here.
        element("moreMenu").tap()
        if element("pageTonePicker").waitForExistence(timeout: 3) {
            element("pageTonePicker").tap()
            XCTAssertFalse(app.buttons["Dark pages"].waitForExistence(timeout: 1), "Dark must not be offered for PDF pages")
        }
        dismissPopover()
        for (label, shotName) in [("Dim paper", "36-dim-paper"), ("Original", "")] {
            element("moreMenu").tap()
            let picker = element("pageTonePicker")
            guard picker.waitForExistence(timeout: 3) else { break }
            picker.tap()
            let option = app.buttons[label]
            if option.waitForExistence(timeout: 3) { option.tap() } else { dismissPopover() }
            sleep(1)
            if !shotName.isEmpty { shot(shotName) }
        }
        // Floating style still works.
        element("moreMenu").tap()
        let style = element("chromeStylePicker")
        if style.waitForExistence(timeout: 3) {
            style.tap()
            let floating = app.buttons["Floating"]
            if floating.waitForExistence(timeout: 3) { floating.tap() }
            sleep(1)
            shot("37-floating-chrome")
            element("moreMenu").tap()
            if element("chromeStylePicker").waitForExistence(timeout: 3) {
                element("chromeStylePicker").tap()
                if app.buttons["Bar"].waitForExistence(timeout: 3) { app.buttons["Bar"].tap() }
            }
        }
        XCTAssertTrue(element("pagePill").waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test10_LassoStripAndPocket() throws {
        XCTAssertTrue(element("pocketButton").waitForExistence(timeout: 5), "Pocket button missing")

        stroke(from: (0.30, 0.42), to: (0.60, 0.44))
        stroke(from: (0.30, 0.50), to: (0.60, 0.52))
        XCTAssertTrue(waitForStrokeCount { $0 >= 2 })
        let base = strokeCount()

        // Lasso (straight drag = rectangle) → action strip.
        element("tool-lasso").tap()
        stroke(from: (0.24, 0.38), to: (0.66, 0.56))
        XCTAssertTrue(element("lassoStrip").waitForExistence(timeout: 3), "Lasso action strip did not appear")
        shot("38-lasso-strip")

        element("lassoDuplicate").tap()
        XCTAssertTrue(waitForStrokeCount { $0 == base + 2 }, "Duplicate should add 2 strokes, got \(strokeCount())")

        element("lassoColor").tap()
        if element("lassoColor-2").waitForExistence(timeout: 2) { element("lassoColor-2").tap() }
        sleep(1)
        shot("39-lasso-recolor")
        if element("lassoColorBack").exists { element("lassoColorBack").tap() }

        element("lassoDelete").tap()
        XCTAssertTrue(waitForStrokeCount { $0 == base }, "Delete should remove the duplicates, got \(strokeCount())")
        XCTAssertTrue(element("undoToast").waitForExistence(timeout: 2), "Delete should offer an Undo toast")

        element("undoButton").tap()
        XCTAssertTrue(waitForStrokeCount { $0 == base + 2 }, "Undo should restore the deleted strokes")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Regression: a freshly inserted page must take ink right away (before, its overlay was
    /// requested before the page had an id, so it had no ink surface until the notebook reopened).
    func test11_WriteOnInsertedPage() throws {
        let before = totalPages()
        let start = Int(pillValue().split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 1

        // Zoom in first: the new page must open at fit-to-width, not at this zoom.
        element("tool-hand").tap()
        canvas.pinch(withScale: 2, velocity: 2)
        sleep(1)
        element("tool-pen").tap()

        // More menu → Insert blank page (after the current page).
        element("moreMenu").tap()
        let insert = element("insertBlankPage")
        XCTAssertTrue(insert.waitForExistence(timeout: 3), "Insert blank page menu item missing")
        insert.tap()
        XCTAssertTrue(waitForPill(prefix: "\(start + 1) /"), "Expected the new page \(start + 1), got \(pillValue())")
        XCTAssertEqual(totalPages(), before + 1, "One page should have been added")
        XCTAssertTrue(waitForStrokeCount { $0 == 0 }, "The new blank page should have a loaded, empty ink surface")
        shot("40-inserted-page")

        // Draw in the middle of the screen: the stroke must land on the new page.
        stroke(from: (0.35, 0.55), to: (0.65, 0.58))
        XCTAssertTrue(waitForStrokeCount { $0 == 1 }, "Stroke should land on the inserted page, got \(strokeCount())")
        XCTAssertTrue(pillValue().hasPrefix("\(start + 1) /"), "Still on the inserted page")
        shot("41-ink-on-inserted-page")

        // Pages panel → Add page (appended at the end) takes ink as well.
        element("thumbnailsButton").tap()
        XCTAssertTrue(element("thumbnailsClose").waitForExistence(timeout: 5), "Thumbnails panel did not open")
        let add = element("thumbnailsAddPage")
        for _ in 0..<12 where !add.exists { element("thumbnailsSheet").swipeUp(velocity: .fast) }
        if add.waitForExistence(timeout: 3) {
            add.tap()
            let last = before + 2
            XCTAssertTrue(waitForPill(prefix: "\(last) /"), "Expected the appended page \(last), got \(pillValue())")
            element("thumbnailsButton").tap()
            sleep(1)
            XCTAssertTrue(waitForStrokeCount { $0 == 0 }, "Appended page should start empty")
            stroke(from: (0.35, 0.55), to: (0.65, 0.58))
            XCTAssertTrue(waitForStrokeCount { $0 == 1 }, "Stroke should land on the appended page, got \(strokeCount())")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test5_DockLeft() throws {
        let grabber = element("toolbarGrabber")
        XCTAssertTrue(grabber.waitForExistence(timeout: 3))
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.2, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)))
        sleep(1)
        let toolbar = element("toolbar")
        XCTAssertTrue(toolbar.frame.height > toolbar.frame.width, "Toolbar should be vertical when docked left")
        XCTAssertLessThan(toolbar.frame.minX, 120)
        shot("28-dock-left")
        // Restore the default (top) dock for other runs.
        element("toolbarGrabber").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.2, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        sleep(1)
    }
}
