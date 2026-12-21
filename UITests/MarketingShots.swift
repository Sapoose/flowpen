import XCTest

/// Marketing screenshots for dotrift.com (portrait iPad, English, light). Run on CI with
/// `only_testing: FlowPenUITests/MarketingShots`. Launches with `-marketing`, which seeds a demo
/// library and a handwritten calculus worksheet (App/Sources/Library/MarketingDemo.swift).
/// Live AI answers (Sonnet; the second opinion asks Opus). Attachments are named after the
/// site's shot list (e.g. "editor-answer").
final class MarketingShots: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    // MARK: Launch + helpers

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-uitest", "-marketing", "-ai-consent", "granted",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-appearance", "light", "-modelTier", "sonnet",
                               "-aiTryFirst", "NO"] + extra
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func note(_ name: String, _ text: String) {
        let a = XCTAttachment(string: text)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func openWorksheet() {
        launch()
        let tile = element("notebookTile-Calculus · Worksheet 5")
        XCTAssertTrue(tile.waitForExistence(timeout: 60), "worksheet tile missing")
        tile.tap()
        XCTAssertTrue(element("pagePill").waitForExistence(timeout: 20), "editor did not open")
        sleep(2)
    }

    /// Waits for the answer (Copy appears when done). On a server error, waits and taps Retry.
    private func waitForAnswer(_ name: String, timeout: TimeInterval = 150) -> Bool {
        let copy = element("aiCopyButton")
        for attempt in 0..<3 {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if copy.exists { return true }
                if element("aiErrorState").exists { break }
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
            if copy.exists { return true }
            let retry = element("aiRetryButton")
            guard retry.exists, attempt < 2 else { break }
            note("retry-\(name)-\(attempt)", "AI error, retrying")
            sleep(30)
            retry.tap()
        }
        shot("x-\(name)-timeout")
        return false
    }

    /// Let the web view lay out KaTeX before capturing.
    private func settleAnswer() {
        _ = app.webViews.firstMatch.staticTexts.firstMatch.waitForExistence(timeout: 8)
        sleep(4)
    }

    // MARK: Page geometry (fit-to-width portrait page; calibrated on the 13" iPad)

    /// Screen point for a point on page 1 (A4 page points, origin top-left).
    private func pagePoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let w = app.windows.firstMatch.frame.width
        let left = w * 0.0921
        let scale = (w - 2 * left) / 595.2
        return CGPoint(x: left + x * scale, y: Self.pageTop + y * scale)
    }

    private var pageScale: CGFloat {
        let w = app.windows.firstMatch.frame.width
        return (w - 2 * w * 0.0921) / 595.2
    }

    private static let pageTop: CGFloat = 112.5

    // MARK: Touch synthesis (curved paths; XCUICoordinate can only drag straight lines)

    private typealias AllocFn = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer
    private typealias InitPathFn = @convention(c) (UnsafeMutableRawPointer, Selector, CGPoint, Double) -> UnsafeMutableRawPointer
    private typealias MoveFn = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
    private typealias LiftFn = @convention(c) (AnyObject, Selector, Double) -> Void
    private typealias InitRecFn = @convention(c) (UnsafeMutableRawPointer, Selector, NSString, Int) -> UnsafeMutableRawPointer
    private typealias AddFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias SynthFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool

    private static var synthWorks: Bool?

    private func makeRecord(_ strokes: [[CGPoint]], dt: Double, holdAfter: Int? = nil, hold: Double = 0) -> AnyObject? {
        guard let pathClass = NSClassFromString("XCPointerEventPath"),
              let recClass = NSClassFromString("XCSynthesizedEventRecord") else { return nil }
        let allocSel = NSSelectorFromString("alloc")
        let initPathSel = NSSelectorFromString("initForTouchAtPoint:offset:")
        let moveSel = NSSelectorFromString("moveToPoint:atOffset:")
        let liftSel = NSSelectorFromString("liftUpAtOffset:")
        let initRecSel = NSSelectorFromString("initWithName:interfaceOrientation:")
        let addSel = NSSelectorFromString("addPointerEventPath:")
        guard let meta1 = object_getClass(pathClass), let meta2 = object_getClass(recClass),
              let allocP = class_getMethodImplementation(meta1, allocSel),
              let allocR = class_getMethodImplementation(meta2, allocSel),
              class_respondsToSelector(pathClass, initPathSel), class_respondsToSelector(pathClass, moveSel),
              class_respondsToSelector(pathClass, liftSel), class_respondsToSelector(recClass, initRecSel),
              class_respondsToSelector(recClass, addSel),
              let initPathIMP = class_getMethodImplementation(pathClass, initPathSel),
              let moveIMP = class_getMethodImplementation(pathClass, moveSel),
              let liftIMP = class_getMethodImplementation(pathClass, liftSel),
              let initRecIMP = class_getMethodImplementation(recClass, initRecSel),
              let addIMP = class_getMethodImplementation(recClass, addSel) else { return nil }
        let rawRec = unsafeBitCast(allocR, to: AllocFn.self)(recClass, allocSel)
        let recPtr = unsafeBitCast(initRecIMP, to: InitRecFn.self)(rawRec, initRecSel, "FlowPen stroke" as NSString, 1)
        let record = Unmanaged<AnyObject>.fromOpaque(recPtr).takeRetainedValue()
        var t = 0.0
        for stroke in strokes where !stroke.isEmpty {
            let rawPath = unsafeBitCast(allocP, to: AllocFn.self)(pathClass, allocSel)
            let pathPtr = unsafeBitCast(initPathIMP, to: InitPathFn.self)(rawPath, initPathSel, stroke[0], t)
            let path = Unmanaged<AnyObject>.fromOpaque(pathPtr).takeRetainedValue()
            let move = unsafeBitCast(moveIMP, to: MoveFn.self)
            for (i, p) in stroke.enumerated().dropFirst() {
                t += dt
                move(path, moveSel, p, t)
                if let h = holdAfter, i == h { t += hold; move(path, moveSel, p, t) }
            }
            t += dt
            unsafeBitCast(liftIMP, to: LiftFn.self)(path, liftSel, t)
            t += 0.06
            unsafeBitCast(addIMP, to: AddFn.self)(record, addSel, path)
        }
        return record
    }

    private func synthesize(_ record: AnyObject) -> Bool {
        let synthSel = NSSelectorFromString("synthesizeWithError:")
        if (record as? NSObject)?.responds(to: synthSel) == true, let imp = class_getMethodImplementation(type(of: record), synthSel) {
            var err: NSError?
            let ok = unsafeBitCast(imp, to: SynthFn.self)(record, synthSel, &err)
            if !ok { note("synth-error", String(describing: err)) }
            return ok
        }
        note("synth-missing", "XCSynthesizedEventRecord has no synthesizeWithError:")
        return false
    }

    /// Draws `strokes` (screen points) with real curved touches. One record per stroke so a
    /// path never overlaps the next. Returns false when the private API is unavailable.
    @discardableResult
    private func draw(_ strokes: [[CGPoint]], dt: Double = 0.010) -> Bool {
        if Self.synthWorks == false { return false }
        for s in strokes {
            guard let rec = makeRecord([s], dt: dt) else { Self.synthWorks = false; return false }
            if !synthesize(rec) { Self.synthWorks = false; return false }
            usleep(120_000)
        }
        Self.synthWorks = true
        return true
    }

    /// A hand-drawn loop (superellipse, slight wobble, overshoot at the close) around `rect`.
    private func loop(around rect: CGRect, pad: CGFloat = 10) -> [CGPoint] {
        let r = rect.insetBy(dx: -pad, dy: -pad)
        let c = CGPoint(x: r.midX, y: r.midY)
        // |x/a|^4 + |y/b|^4 = 1 passes through the rect corners when a = half-width * 2^(1/4).
        let a = r.width / 2 * 1.19, b = r.height / 2 * 1.19
        var pts: [CGPoint] = []
        let n = 110
        let start = Double.pi * 0.80
        for i in 0...n {
            let th = start - Double(i) / Double(n) * (2 * Double.pi + 0.10)   // clockwise on screen
            let ct = cos(th), st = sin(th)
            let ex = (ct < 0 ? -1.0 : 1.0) * pow(abs(ct), 0.5)
            let ey = (st < 0 ? -1.0 : 1.0) * pow(abs(st), 0.5)
            let wobble = 1 + 0.014 * sin(Double(i) * 0.19) - 0.02 * Double(i) / Double(n)
            pts.append(CGPoint(x: c.x + CGFloat(ex * wobble) * a, y: c.y - CGFloat(ey * wobble) * b))
        }
        return pts
    }

    /// Fallback when touch synthesis is unavailable: a diagonal drag (rectangle selection).
    private func dragRect(_ r: CGRect) {
        let win = app.windows.firstMatch
        let o = win.coordinate(withNormalizedOffset: .zero)
        o.withOffset(CGVector(dx: r.minX, dy: r.minY))
            .press(forDuration: 0.1, thenDragTo: o.withOffset(CGVector(dx: r.maxX, dy: r.maxY)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    private func lasso(pageRect: CGRect) {
        let p0 = pagePoint(pageRect.minX, pageRect.minY), p1 = pagePoint(pageRect.maxX, pageRect.maxY)
        let screen = CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y)
        if !draw([loop(around: screen)], dt: 0.012) { dragRect(screen.insetBy(dx: -8, dy: -8)) }
    }

    /// Decodes "x y x y…" strokes (one per line), scales and offsets them to screen points.
    private func strokes(_ encoded: String, origin: CGPoint, scale: CGFloat) -> [[CGPoint]] {
        encoded.split(separator: "\n").compactMap { line in
            let v = line.split(separator: " ").compactMap { Double($0) }
            guard v.count >= 2 else { return nil }
            return stride(from: 0, to: v.count - 1, by: 2).map {
                CGPoint(x: origin.x + CGFloat(v[$0]) * scale, y: origin.y + CGFloat(v[$0 + 1]) * scale)
            }
        }
    }

    private func openTray(pageRect: CGRect) -> Bool {
        element("tool-aiLasso").tap()
        sleep(1)
        lasso(pageRect: pageRect)
        guard element("aiChip-solve").waitForExistence(timeout: 8) else {
            shot("x-no-tray")
            return false
        }
        if !element("aiReadingRow").waitForExistence(timeout: 20) { note("no-reading", "reading pre-pass missing") }
        sleep(2)
        return true
    }

    // Problem rects on page 1 (page points).
    private let problem1 = CGRect(x: 50, y: 138, width: 494, height: 132)
    private let problem2 = CGRect(x: 50, y: 292, width: 270, height: 132)
    private let problem4 = CGRect(x: 50, y: 637, width: 420, height: 22)

    // MARK: Shots

    func test01_Library() throws {
        launch()
        XCTAssertTrue(element("notebookTile-Calculus · Worksheet 5").waitForExistence(timeout: 60))
        sleep(4)   // cover previews
        shot("step-library")
    }

    /// Hero: circled word problem → step-by-step answer (Sonnet) → second opinion (Opus) → note.
    func test03_AnswerSecondOpinionNote() throws {
        openWorksheet()
        guard openTray(pageRect: problem1) else { return }
        shot("lasso-presets-problem")
        element("aiChip-solve").tap()
        guard waitForAnswer("editor-answer") else { return }
        settleAnswer()
        shot("editor-answer-top")
        // Scroll the answer to its end (final answer in bold) and drop the "New" pill.
        let web = app.webViews.firstMatch
        if web.exists {
            web.swipeUp(velocity: .slow)
            sleep(2)
        }
        shot("editor-answer")

        let second = element("aiStrongerButton")
        if second.waitForExistence(timeout: 5) {
            second.tap()
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                               object: element("aiCopyButton"))], timeout: 8)
            if waitForAnswer("second-opinion", timeout: 200) {
                settleAnswer()
                shot("second-opinion")
                if element("aiOpinionPicker").exists {
                    app.segmentedControls["aiOpinionPicker"].buttons.element(boundBy: 0).tap()
                    sleep(2)
                    shot("second-opinion-first")
                }
            }
        }

        let noteButton = element("aiNoteButton")
        if noteButton.waitForExistence(timeout: 5) {
            noteButton.tap()
            sleep(1)
            element("aiCloseButton").tap()
            sleep(2)
            shot("step-note")
        }

        // Whole page: "Ask AI about this page".
        let pageButton = element("tool-aiPage")
        if pageButton.waitForExistence(timeout: 3) {
            pageButton.tap()
            if element("aiChip-solve").waitForExistence(timeout: 8) {
                _ = element("aiReadingRow").waitForExistence(timeout: 20)
                sleep(2)
                shot("lasso-page-whole")
            }
        }
    }

    /// Check my work: handwritten integral with a wrong antiderivative (4x² instead of 2x²).
    func test02_CheckMyWork() throws {
        openWorksheet()
        guard openTray(pageRect: problem2) else { return }
        shot("lasso-presets")
        element("aiChip-check").tap()
        guard waitForAnswer("check-pins") else { return }
        settleAnswer()
        shot("check-pins")
        if element("aiCheckPin-2").exists || element("aiCheckPin-1").exists {
            note("pins", "check pins visible")
        }
    }

    /// Try first (guided steps) → "I'll write it" → handwritten step on the draw pad.
    func test04_TryFirstDrawReply() throws {
        openWorksheet()
        guard openTray(pageRect: problem4) else { return }
        let toggle = element("aiTryFirstToggle")
        if toggle.exists {
            let sw = app.switches["aiTryFirstToggle"]
            if sw.exists { sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() } else { toggle.tap() }
            sleep(1)
        }
        shot("try-first-tray")
        element("aiChip-solve").tap()
        guard waitForAnswer("try-first") else { return }
        settleAnswer()
        shot("try-first")

        let writeIt = app.webViews.buttons["I'll write it"].firstMatch
        if writeIt.waitForExistence(timeout: 5) {
            writeIt.tap()
        } else if element("aiDrawButton").exists {
            element("aiDrawButton").tap()
        }
        let canvas = element("aiDrawCanvas")
        guard canvas.waitForExistence(timeout: 5) else { shot("x-no-drawpad"); return }
        sleep(1)
        let f = canvas.frame
        let ok = draw(strokes(Self.reply, origin: CGPoint(x: f.minX + 36, y: f.minY + min(90, f.height * 0.45)),
                              scale: 0.85))
        if !ok {
            let a = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
            a.press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45)))
        }
        sleep(1)
        shot("draw-reply")
        let send = element("aiDrawSend")
        if send.exists {
            send.tap()
            sleep(2)
            if waitForAnswer("draw-reply-checked") {
                settleAnswer()
                shot("draw-reply-checked")
            }
        }
    }

    /// Solution space between problems 1 and 2, with handwriting inside.
    func test05_InsertSpace() throws {
        openWorksheet()
        element("tool-hand").tap()
        let at = pagePoint(300, 283)
        let win = app.windows.firstMatch
        win.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: at.x, dy: at.y)).press(forDuration: 1.0)
        guard element("space-medium").waitForExistence(timeout: 4) else { shot("x-no-space-menu"); return }
        element("space-medium").tap()
        sleep(2)
        shot("insert-space-empty")
        element("tool-pen").tap()
        if element("penColor-0").waitForExistence(timeout: 1) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).tap()
            sleep(1)
        }
        element("tool-pen").tap()
        if element("penColor-1").waitForExistence(timeout: 2) {
            element("penColor-1").tap()
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).tap()
            sleep(1)
        }
        let origin = pagePoint(84, 283 + 44)
        draw(strokes(Self.space, origin: origin, scale: pageScale), dt: 0.016)
        sleep(5)
        shot("insert-space")
        // Long-press inside the space shows its menu (paper / remove) for an alternative capture.
        element("tool-hand").tap()
        let inside = pagePoint(470, 283 + 60)
        win.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: inside.x, dy: inside.y)).press(forDuration: 1.0)
        sleep(1)
        shot("insert-space-menu")
    }

    /// Pocket drawer with three references; one floating at reduced opacity and pinned.
    func test06_Pocket() throws {
        openWorksheet()
        let button = element("pocketButton")
        guard button.waitForExistence(timeout: 5) else { shot("x-no-pocket"); return }
        sleep(1)
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(3)
        guard element("pocketItem-Formula sheet").waitForExistence(timeout: 15) else { shot("x-no-drawer"); return }
        sleep(1)
        for title in ["Unit circle", "Formula sheet"] {
            let cell = element("pocketItem-\(title)")
            if cell.waitForExistence(timeout: 4) {
                cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
                sleep(1)
            }
        }
        // Move the unit circle over the page's right margin and fade it a little.
        let header = element("pocketStickerHeader-Unit circle")
        if header.waitForExistence(timeout: 4) {
            let grab = header.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            grab.press(forDuration: 0.15, thenDragTo: grab.withOffset(CGVector(dx: -260, dy: 250)))
            sleep(1)
            let opacity = element("pocketStickerOpacity-Unit circle")
            if opacity.exists {
                opacity.tap()
                let slider = app.sliders["pocketStickerOpacitySlider-Unit circle"]
                if slider.waitForExistence(timeout: 2) { slider.adjust(toNormalizedSliderPosition: 0.5) }
                sleep(1)
            }
            let pin = element("pocketStickerPin-Unit circle")
            if pin.exists { pin.tap() }
            sleep(1)
        }
        shot("pocket")
    }

    /// Settings › AI Tutor › Model (Auto / Haiku / Sonnet / Opus).
    func test07_ModelSettings() throws {
        openWorksheet()
        element("moreMenu").tap()
        let item = element("editorSettings")
        guard item.waitForExistence(timeout: 4) else { shot("x-no-settings"); return }
        item.tap()
        let ai = element("settingsCat-ai")
        guard ai.waitForExistence(timeout: 5) else { shot("x-no-ai-settings"); return }
        ai.tap()
        sleep(1)
        shot("settings-ai")
        let picker = element("aiModelPicker")
        if picker.waitForExistence(timeout: 3) {
            picker.tap()
            sleep(1)
            shot("second-opinion-models")
        }
    }

    /// Extras: ink close-up, page thumbnails, search.
    func test08_Extras() throws {
        openWorksheet()
        element("thumbnailsButton").tap()
        if element("thumbnailsClose").waitForExistence(timeout: 5) {
            sleep(3)
            shot("thumbnails")
            element("thumbnailsButton").tap()
            sleep(1)
        }
        element("searchButton").tap()
        let field = element("searchField")
        if field.waitForExistence(timeout: 3) {
            field.typeText("tangent")
            _ = element("searchResult-0").waitForExistence(timeout: 8)
            sleep(1)
            shot("search")
            element("searchButton").tap()
            sleep(1)
        }
        element("tool-hand").tap()
        element("pdfView").pinch(withScale: 2.6, velocity: 1.5)
        sleep(1)
        // Pan so the handwritten work (left half of the page) fills the screen.
        let mid = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        mid.press(forDuration: 0.05, thenDragTo: mid.withOffset(CGVector(dx: 330, dy: 60)), withVelocity: .slow,
                  thenHoldForDuration: 0.3)
        sleep(3)
        shot("ink-closeup")
    }

    /// The loop mid-gesture (shimmer stroke): the touch is held still near the end while the
    /// screenshot is taken from the main thread. Last, as it drives XCTest from a second thread.
    func test09_LassoMidGesture() throws {
        openWorksheet()
        element("tool-aiLasso").tap()
        sleep(1)
        let p0 = pagePoint(problem1.minX, problem1.minY), p1 = pagePoint(problem1.maxX, problem1.maxY)
        let pts = loop(around: CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y))
        guard let rec = makeRecord([pts], dt: 0.012, holdAfter: Int(Double(pts.count) * 0.78), hold: 6) else {
            note("mid-gesture", "touch synthesis unavailable")
            return
        }
        let done = expectation(description: "synth")
        let box = UncheckedBox(rec)
        DispatchQueue.global().async {
            _ = self.synthesize(box.value)
            done.fulfill()
        }
        sleep(3)
        shot("lasso-page")
        wait(for: [done], timeout: 30)
        sleep(1)
        shot("lasso-page-closed")
    }

    // MARK: Handwriting (generated offline from the EMS Tech single-stroke font, SIL OFL)

    /// "y = 200 − 2x / A = x(200 − 2x) = 200x − 2x² / A′ = 200 − 4x = 0, x = 50" in page points.
    private static let space = """
4.1 -10.8 5.0 -9.1 5.7 -7.5 6.5 -5.8 7.3 -4.0 8.2 -2.2 9.1 -0.7 10.2 0.8 11.8 1.1 13.0 -0.5 14.0 -2.3 14.7 -3.8 15.3 -5.3 15.9 -6.7 16.6 -8.7 17.2 -10.5 16.4 -9.1 15.6 -7.5 14.9 -6.1 14.1 -4.5 13.3 -2.8 12.4 -1.1 11.5 0.7 10.6 2.5 9.7 4.3 8.9 6.0 8.1 7.5 7.3 9.3 6.6 10.7 6.3 11.2
26.0 -7.1 27.8 -7.3 29.6 -7.5 31.5 -7.7 33.1 -7.9 33.8 -7.9
25.9 -3.6 27.8 -3.8 29.7 -4.1 31.5 -4.3 33.2 -4.6 34.0 -4.7
45.3 -13.9 46.6 -15.0 48.0 -15.9 49.5 -16.6 51.2 -16.9 53.1 -16.6 54.0 -14.8 53.6 -13.0 52.9 -11.2 51.8 -9.5 51.0 -8.1 50.1 -6.8 49.1 -5.4 48.1 -4.2 47.0 -3.1 45.8 -1.9 44.6 -0.7 46.4 -0.5 48.1 -0.6 49.7 -0.8 51.3 -1.1 52.9 -1.4 54.6 -1.8 55.4 -2.0
65.9 -17.3 67.5 -17.2 69.1 -16.6 70.4 -15.5 71.3 -14.0 71.7 -12.4 72.0 -10.6 71.9 -9.0 71.6 -7.4 71.0 -5.8 70.2 -4.4 69.2 -3.2 67.6 -1.8 65.8 -1.0 64.1 -0.7 62.4 -0.7 60.6 -1.0 59.1 -1.7 58.0 -3.4 57.6 -4.9 57.9 -6.9 58.2 -8.4 58.7 -10.1 59.3 -11.6 60.2 -13.2 61.1 -14.6 62.2 -15.8 63.8 -16.9 65.5 -17.3 65.9 -17.3
82.6 -18.0 84.4 -17.8 86.1 -17.3 87.3 -16.2 88.2 -14.9 88.8 -13.2 89.1 -11.6 89.1 -10.0 88.9 -8.3 88.5 -6.7 87.7 -4.8 86.8 -3.5 85.6 -2.3 84.3 -1.2 82.9 -0.6 81.3 -0.2 79.7 -0.1 78.1 -0.1 76.5 -0.5 74.7 -1.6 73.9 -3.0 73.6 -4.7 73.8 -6.8 74.2 -8.5 74.7 -10.0 75.5 -11.9 76.3 -13.4 77.2 -14.8 78.3 -16.1 79.5 -17.1 80.9 -17.9 82.6 -18.0
98.3 -6.4 100.2 -6.8 101.8 -7.1 103.3 -7.3
114.1 -13.9 115.4 -15.0 116.8 -16.0 118.4 -16.7 120.1 -17.2 122.1 -16.9 123.0 -15.1 122.7 -13.2 122.0 -11.3 121.0 -9.5 120.1 -8.0 119.3 -6.6 118.3 -5.3 117.3 -4.0 116.2 -2.8 114.9 -1.5 113.8 -0.3 115.7 -0.1 117.3 -0.3 119.0 -0.5 120.7 -0.8 122.3 -1.2 124.0 -1.7 124.8 -1.9
127.9 -11.8 129.1 -10.3 130.2 -9.1 131.3 -7.7 132.4 -6.4 133.5 -5.2 134.8 -3.7 136.2 -2.2 137.3 -1.0 135.5 -2.2 133.9 -3.7 133.0 -5.2 133.5 -7.0 134.7 -8.6 136.2 -10.1 137.5 -11.3 136.3 -9.5 135.0 -7.9 133.8 -6.3 132.7 -5.0 131.5 -3.8 130.0 -2.4 128.9 -1.3 127.7 -0.3 127.4 -0.1
2.9 31.8 3.8 30.0 4.5 28.5 5.2 26.8 6.0 25.2 6.7 23.8 7.4 22.2 8.0 20.7 8.8 19.0 9.6 17.1 10.4 15.4 11.2 13.8 12.3 15.2 13.2 17.0 14.0 18.9 14.6 20.5 15.1 22.0 15.7 23.6 16.1 25.2 16.6 26.8 17.1 28.5 17.7 30.0 18.4 31.4 18.6 31.7
5.8 25.4 7.8 25.0 9.6 24.6 11.2 24.1 12.8 23.6 14.4 23.3 16.4 22.9 18.1 22.6 18.9 22.4
28.6 23.6 30.3 23.4 32.1 23.1 34.0 22.8 35.7 22.5 36.9 22.4
28.6 27.4 30.4 27.1 32.3 26.8 33.9 26.5 35.9 26.1 37.3 25.8
48.4 21.0 49.7 22.5 50.7 23.8 51.8 25.2 52.9 26.4 54.0 27.7 55.4 29.3 56.7 30.7 57.7 31.9 56.2 30.7 54.6 29.3 53.4 27.7 53.3 25.9 54.4 24.3 55.9 22.8 57.2 21.6 56.0 23.4 54.7 25.1 53.5 26.5 52.3 27.8 51.1 29.1 49.8 30.3 48.2 31.7 47.9 31.9
66.8 11.4 65.3 12.9 64.2 14.3 63.4 15.7 62.5 17.3 61.8 18.9 61.3 20.4 60.8 22.4 60.4 24.5 60.5 26.1 60.7 27.8 61.0 29.4 61.5 31.1 62.3 32.8 62.4 33.1
68.5 18.1 69.9 17.0 71.3 16.0 72.8 15.4 74.5 15.0 76.4 15.4 77.3 17.2 76.9 19.0 76.2 20.8 75.1 22.5 74.2 23.9 73.3 25.3 72.4 26.6 71.3 27.8 70.2 28.9 69.0 30.1 67.8 31.2 69.6 31.5 71.3 31.4 72.9 31.3 74.5 31.0 76.1 30.6 77.8 30.2 78.6 30.0
90.0 14.2 91.7 14.4 93.3 15.0 94.6 16.2 95.5 17.8 95.9 19.5 96.1 21.5 96.0 23.1 95.6 24.8 95.0 26.4 94.1 27.9 93.0 29.1 91.8 30.2 90.4 30.9 88.4 31.4 86.8 31.5 84.7 31.3 82.9 30.6 81.7 29.4 81.0 27.6 81.1 26.0 81.4 24.3 81.8 22.7 82.5 20.8 83.5 19.0 84.4 17.6 85.3 16.4 86.5 15.3 87.9 14.5 89.6 14.2 90.0 14.2
106.2 14.4 107.9 14.6 109.5 15.1 110.8 16.4 111.7 17.9 112.2 19.6 112.4 21.6 112.3 23.2 111.9 24.9 111.3 26.5 110.4 27.9 109.3 29.2 108.1 30.3 106.3 31.2 104.3 31.6 102.7 31.6 100.9 31.4 99.3 30.8 98.1 29.7 97.4 27.8 97.4 26.2 97.7 24.5 98.1 23.0 98.8 21.1 99.7 19.2 100.6 17.9 101.6 16.6 102.8 15.5 104.1 14.7 105.8 14.4 106.2 14.4
121.6 25.6 123.6 25.2 125.2 25.0 126.7 24.8
138.3 17.6 139.9 16.4 141.3 15.5 143.0 14.9 144.8 14.5 146.6 14.8 147.7 16.2 147.5 18.2 147.0 19.7 146.2 21.2 145.3 22.6 144.3 24.1 143.1 25.7 141.8 27.3 140.6 28.6 139.4 29.8 137.9 31.1 139.0 32.2 140.8 32.1 142.6 32.0 144.4 31.8 146.1 31.4 147.9 31.0 148.8 30.8
152.5 20.0 153.7 21.6 154.7 22.9 155.9 24.3 157.0 25.6 158.0 26.9 159.3 28.4 160.7 29.9 161.8 31.2 160.5 30.4 158.9 28.9 157.7 27.3 157.7 25.6 158.7 24.1 160.1 22.6 161.5 21.3 162.7 20.3 161.5 21.8 160.3 23.3 159.0 24.8 157.9 26.2 156.7 27.4 155.5 28.6 154.1 29.9 152.8 31.1 151.8 31.9
165.8 11.3 167.4 12.5 168.5 13.8 169.3 15.4 169.9 16.9 170.4 18.3 170.8 19.9 171.0 21.5 171.0 23.3 170.8 25.0 170.3 26.9 169.4 28.6 168.6 30.0 167.5 31.4 166.3 32.6
182.0 24.1 183.7 23.9 185.6 23.7 187.5 23.5 189.3 23.3 190.4 23.2
181.8 27.9 183.7 27.7 185.5 27.5 187.2 27.3 189.0 27.0 190.7 26.7
202.2 16.8 203.8 15.5 205.2 14.6 206.8 13.9 208.3 13.5 210.1 13.5 211.4 14.4 211.7 16.4 211.2 18.2 210.5 19.7 209.7 21.1 208.7 22.7 207.6 24.4 206.7 25.6 205.4 27.2 204.0 28.7 202.7 30.0 201.4 31.2 203.4 31.5 205.2 31.3 207.0 31.2 208.6 30.9 210.5 30.5 212.3 30.0 213.2 29.8
224.1 14.7 225.7 14.9 227.2 15.5 228.5 16.6 229.4 18.2 229.8 19.8 230.0 21.6 229.8 23.3 229.5 24.9 228.9 26.4 228.0 27.8 226.9 29.0 225.3 30.4 223.4 31.1 221.7 31.3 220.0 31.3 218.2 31.0 216.7 30.2 215.6 28.5 215.3 26.9 215.6 25.0 216.0 23.4 216.6 21.8 217.2 20.2 218.0 18.9 219.2 17.3 220.3 16.1 221.9 15.0 223.6 14.7 224.1 14.7
240.1 14.6 241.8 14.7 243.4 15.3 244.7 16.5 245.6 18.0 246.1 19.7 246.3 21.5 246.2 23.2 245.9 24.8 245.3 26.4 244.4 27.9 243.4 29.1 242.2 30.2 240.4 31.1 238.8 31.5 236.9 31.6 235.1 31.4 233.5 30.8 232.3 29.7 231.6 27.9 231.7 25.8 232.0 24.1 232.5 22.5 233.1 20.9 233.8 19.4 234.7 18.0 235.6 16.8 236.8 15.7 238.1 14.9 239.7 14.6 240.1 14.6
249.2 20.2 250.5 21.8 251.6 23.1 252.8 24.5 253.9 25.9 255.0 27.1 256.3 28.6 257.6 30.0 258.8 31.3 257.0 30.0 255.5 28.6 254.3 27.1 254.3 25.4 255.4 23.9 256.8 22.4 258.1 21.1 257.4 22.5 256.1 24.1 254.9 25.6 253.8 26.8 252.6 28.0 251.2 29.4 249.7 30.8 248.7 31.6
268.2 26.3 270.2 26.0 271.9 25.8 273.3 25.7
283.9 18.2 285.2 17.1 286.6 16.2 288.1 15.6 289.8 15.2 291.7 15.6 292.6 17.3 292.2 19.1 291.5 20.9 290.4 22.7 289.6 24.0 288.7 25.4 287.7 26.7 286.6 27.9 285.6 29.0 284.3 30.2 283.2 31.3 285.0 31.6 286.6 31.5 288.2 31.3 289.8 31.1 291.4 30.7 293.1 30.3 293.9 30.1
297.7 20.5 299.0 22.1 300.0 23.4 301.1 24.8 302.2 26.1 303.2 27.4 304.6 28.9 305.9 30.5 307.0 31.7 305.7 30.9 304.1 29.4 303.0 27.8 302.9 26.1 303.9 24.6 305.3 23.1 306.8 21.8 308.0 20.8 306.8 22.4 305.6 23.8 304.3 25.4 303.2 26.7 302.0 27.9 300.8 29.1 299.4 30.4 298.0 31.6 297.0 32.4
310.5 15.2 312.1 14.0 314.1 13.4 315.6 14.0 315.5 15.8 314.8 17.4 313.8 19.0 312.8 20.4 311.6 21.7 310.1 23.0 312.1 23.3 313.9 23.1 315.6 22.8 316.5 22.5
2.8 63.9 3.6 62.1 4.2 60.6 5.0 59.0 5.7 57.4 6.4 55.6 7.2 53.9 7.8 52.4 8.6 50.6 9.2 49.0 9.9 47.4 11.6 47.7 12.4 49.3 13.2 51.2 13.8 52.7 14.4 54.1 14.9 55.7 15.4 57.2 16.0 58.8 16.5 60.4 17.1 62.0 17.9 63.5
5.5 57.6 7.4 57.2 9.1 56.7 10.6 56.2 12.2 55.8 13.7 55.4 15.8 55.0 17.6 54.5 18.0 54.4
23.1 47.6 22.5 49.1 21.8 50.8 21.6 51.2
34.3 55.7 35.9 55.5 37.8 55.3 39.7 55.0 41.4 54.8 42.6 54.7
34.1 59.5 36.0 59.2 37.8 59.0 39.4 58.7 41.5 58.4 42.9 58.2
54.6 49.9 55.9 48.8 57.3 47.9 58.8 47.3 60.5 46.9 62.5 47.2 63.4 49.0 63.0 50.8 62.2 52.6 61.2 54.4 60.3 55.8 59.4 57.1 58.5 58.5 57.4 59.7 56.3 60.8 55.1 62.1 53.9 63.2 55.7 63.5 57.4 63.3 59.0 63.2 60.7 62.9 62.2 62.5 63.9 62.1 64.7 61.9
76.2 47.4 77.8 47.6 79.3 48.2 80.6 49.4 81.4 50.9 81.8 52.6 81.9 54.4 81.7 56.0 81.4 57.6 80.7 59.1 79.8 60.5 78.7 61.7 77.1 63.0 75.2 63.7 73.5 63.9 71.8 63.8 70.0 63.4 68.6 62.6 67.5 60.9 67.2 59.4 67.6 57.4 68.0 55.8 68.6 54.2 69.3 52.7 70.1 51.4 71.2 49.8 72.4 48.6 74.0 47.6 75.8 47.3 76.2 47.4
93.3 46.0 95.1 46.2 96.7 46.8 97.9 47.9 98.8 49.3 99.3 51.0 99.6 52.6 99.6 54.2 99.3 55.9 98.8 57.6 98.0 59.4 97.0 60.7 95.8 61.9 94.4 62.9 93.0 63.5 91.4 63.8 89.7 63.9 88.1 63.8 86.6 63.4 85.2 62.6 84.2 61.2 83.7 59.7 83.8 58.1 84.2 56.4 84.7 54.7 85.2 53.2 85.9 51.8 86.7 50.4 87.7 49.0 88.8 47.7 90.2 46.7 91.6 46.0 93.3 46.0
108.4 58.0 110.5 57.7 112.2 57.4 113.7 57.3
131.8 63.7 131.9 61.8 132.1 60.2 132.2 58.5 132.3 56.6 132.5 54.7 132.6 52.9 132.7 51.4 132.8 49.8 132.9 47.8 132.2 46.0 130.3 47.4 129.1 48.8 128.0 50.1 126.9 51.4 125.7 52.8 124.3 54.1 125.7 55.2 127.5 55.1 129.3 55.0 131.0 54.9 132.6 54.7 134.3 54.4 135.4 54.2
137.8 52.4 139.2 54.0 140.3 55.4 141.4 56.8 142.6 58.1 143.7 59.3 145.0 60.8 146.3 62.2 147.5 63.5 145.7 62.2 144.2 60.8 143.0 59.3 143.0 57.6 144.0 56.1 145.4 54.5 146.8 53.2 146.0 54.6 144.7 56.3 143.5 57.8 142.5 59.0 141.3 60.3 139.9 61.6 138.4 63.1 137.4 63.9
157.5 56.0 159.1 55.7 160.8 55.5 162.7 55.2 164.3 54.9 165.5 54.8
157.5 59.7 159.2 59.4 161.0 59.1 162.6 58.8 164.5 58.4 165.9 58.1
185.3 46.8 187.0 47.0 188.5 47.5 189.9 48.7 190.8 50.3 191.2 51.9 191.5 53.9 191.3 55.5 191.0 57.1 190.4 58.7 189.6 60.2 188.5 61.4 187.3 62.5 185.5 63.5 183.5 63.8 182.0 63.9 180.2 63.7 178.6 63.2 177.4 62.0 176.7 60.2 176.7 58.6 177.0 56.9 177.4 55.3 178.0 53.7 178.7 52.1 179.5 50.7 180.7 49.0 181.9 48.0 183.2 47.1 184.8 46.8 185.3 46.8
209.1 62.4 208.3 63.9 207.3 65.5 207.0 65.8
227.0 52.0 228.0 53.1 229.1 54.4 230.3 55.7 231.5 57.1 232.6 58.3 233.9 59.7 235.3 61.1 236.5 62.3 234.6 61.1 233.1 59.7 232.2 58.3 232.5 56.5 233.7 54.9 235.1 53.4 236.3 52.2 235.2 54.0 234.0 55.6 232.9 57.2 231.8 58.4 230.7 59.7 229.3 61.1 227.8 62.6 226.9 63.4
247.1 57.0 248.8 56.8 250.7 56.6 252.5 56.3 254.1 56.1 254.8 56.0
247.0 60.5 249.0 60.2 250.9 60.0 252.6 59.7 254.4 59.4 255.1 59.2
278.2 46.7 276.5 47.3 274.8 47.8 273.1 48.4 271.5 48.8 269.8 49.0 268.1 49.3 266.5 48.9 266.7 47.1 266.6 48.8 266.3 50.7 266.0 52.6 265.8 54.4 266.1 56.2 267.6 55.4 269.6 54.9 271.3 54.7 273.0 54.6 274.7 54.6 276.5 55.4 277.2 56.9 277.1 58.8 276.3 60.2 275.0 61.2 273.6 62.0 272.0 62.6 270.4 63.1 268.7 63.4 266.8 63.7 265.4 63.0
287.5 46.5 289.1 46.6 290.7 47.1 292.0 48.2 292.9 49.7 293.3 51.4 293.6 53.1 293.5 54.8 293.2 56.4 292.7 58.0 291.8 59.4 290.8 60.6 289.3 62.0 287.4 62.8 285.7 63.1 284.0 63.2 282.2 62.9 280.7 62.2 279.5 60.5 279.2 59.0 279.4 57.0 279.8 55.4 280.2 53.7 280.9 52.2 281.6 50.8 282.7 49.2 283.8 47.9 285.3 46.8 287.1 46.5 287.5 46.5
"""

    /// "g′(x) = 3x² − 12x + 9" for the draw pad (screen points at scale 1).
    private static let reply = """
35.7 -16.9 33.9 -13.7 31.9 -10.7 29.3 -8.1 26.3 -5.8 23.2 -3.9 19.7 -2.3 16.2 -1.2 12.5 -0.5 8.7 -1.1 7.9 -4.9 9.3 -8.6 11.1 -12.0 13.3 -15.4 15.5 -18.3 18.4 -21.3 21.4 -23.8 24.8 -26.1 28.2 -27.8 32.0 -27.7 35.8 -27.1 36.3 -23.3 36.3 -19.3 36.2 -15.5 36.1 -11.4 35.9 -7.7 35.7 -3.6 35.5 0.0 35.2 4.2 34.8 8.3 34.0 12.0 32.8 15.6 30.9 19.2 28.5 22.3 25.5 24.8 21.6 25.5 17.6 25.6 13.6 25.5 12.5 25.5
47.3 -38.0 45.7 -34.2 44.3 -30.8 43.8 -29.7
64.8 -48.6 62.0 -45.8 59.6 -42.7 57.6 -39.1 56.0 -35.9 54.7 -32.5 53.6 -29.1 52.7 -25.5 52.0 -21.6 51.6 -17.7 52.0 -13.6 52.7 -10.0 53.5 -6.5 54.8 -3.0 56.6 0.3 57.1 1.3
70.3 -27.4 72.8 -24.5 75.3 -21.6 78.0 -18.5 80.6 -15.4 83.1 -12.6 85.8 -9.8 88.6 -6.8 91.1 -4.1 93.6 -1.5 90.6 -3.6 87.5 -6.0 84.6 -8.9 82.3 -12.2 82.8 -16.0 84.9 -19.1 87.6 -22.1 90.3 -24.9 93.0 -27.4 90.7 -24.1 88.4 -21.0 85.9 -17.8 83.6 -14.8 81.1 -11.8 78.4 -8.9 75.6 -6.2 73.0 -3.6 70.2 -1.1 69.7 -0.7
103.0 -46.7 105.8 -44.2 108.5 -41.4 110.3 -37.9 111.6 -34.5 112.8 -30.9 113.7 -27.3 114.1 -23.7 114.1 -19.6 113.5 -15.6 112.4 -11.6 110.8 -8.4 108.7 -5.0 106.1 -1.8 103.3 0.8 102.8 1.3
136.8 -18.2 140.4 -18.7 144.5 -19.4 148.2 -19.9 152.1 -20.5 155.2 -21.0
136.8 -9.8 140.8 -10.5 144.3 -11.1 148.1 -11.7 151.6 -12.4 155.5 -13.2 156.1 -13.4
181.2 -36.2 185.1 -37.2 188.8 -38.6 192.4 -39.7 196.4 -40.4 200.1 -40.7 203.8 -40.5 205.7 -37.3 204.4 -33.5 201.6 -30.5 198.7 -28.2 195.8 -26.0 192.7 -23.9 189.2 -21.8 185.8 -20.0 189.4 -21.6 193.3 -23.1 197.2 -23.9 200.9 -23.7 204.0 -21.8 204.7 -18.2 203.3 -14.8 200.8 -11.6 197.9 -8.7 195.1 -6.4 192.1 -4.3 188.7 -2.6 184.9 -1.3 181.5 -0.5
211.6 -26.2 214.1 -23.2 216.5 -20.3 219.1 -17.1 221.7 -14.0 224.1 -11.1 226.8 -8.2 229.5 -5.2 232.2 -2.3 228.6 -4.5 225.6 -7.4 223.4 -10.3 223.1 -14.1 225.4 -17.7 228.2 -20.8 231.0 -23.5 233.8 -25.9 231.5 -22.9 229.2 -19.9 226.6 -16.7 224.3 -13.8 221.7 -10.9 218.9 -8.0 216.1 -5.3 213.3 -2.7 210.5 -0.4
238.9 -37.8 242.0 -40.2 245.8 -41.7 249.5 -41.7 251.1 -38.5 250.1 -35.0 248.2 -31.6 246.1 -28.4 243.8 -25.5 241.3 -22.8 238.3 -19.9 242.2 -19.1 246.1 -19.5 249.9 -20.2 252.8 -21.0
273.6 -14.5 277.5 -15.2 281.5 -15.9 285.2 -16.3 285.9 -16.4
314.8 -41.6 314.4 -37.9 314.1 -34.0 313.8 -30.2 313.5 -26.0 313.2 -22.2 312.8 -18.5 312.5 -14.8 312.2 -10.7 311.9 -7.0 311.6 -3.1 311.4 -0.9
326.9 -33.0 330.1 -35.5 333.3 -37.5 337.1 -39.0 340.8 -39.8 344.7 -39.8 347.8 -37.2 348.2 -33.5 347.1 -29.7 345.6 -26.4 343.5 -23.0 341.4 -19.8 339.1 -16.5 336.9 -13.6 334.5 -10.8 331.9 -8.1 328.9 -5.2 325.9 -2.6 328.8 -0.2 332.6 -0.3 336.3 -0.6 339.9 -1.0 343.9 -1.8 347.9 -2.6 350.5 -3.2
357.0 -28.2 359.4 -25.4 361.7 -22.6 364.4 -19.5 367.0 -16.4 369.4 -13.7 372.3 -10.5 375.0 -7.6 377.6 -4.8 380.2 -2.0 377.1 -4.0 374.0 -6.6 371.1 -9.5 369.2 -12.8 370.1 -16.7 372.4 -19.8 375.1 -22.9 377.9 -25.6 380.6 -28.1 378.4 -25.0 376.2 -22.1 373.7 -18.9 371.4 -15.9 369.0 -13.0 366.6 -10.3 364.0 -7.7 361.4 -5.2 358.4 -2.3 356.2 -0.5
414.3 -28.6 414.3 -24.7 414.3 -20.5 414.4 -16.7 414.6 -12.8 414.8 -9.1 415.0 -5.2 415.2 -3.2
401.2 -14.9 405.0 -15.8 408.7 -16.6 412.3 -17.3 415.9 -17.9 419.5 -18.4 423.4 -18.7 427.3 -18.9 428.8 -18.9
477.8 -27.0 474.0 -25.9 470.1 -24.9 466.4 -24.3 462.7 -23.8 458.8 -23.7 455.0 -24.3 451.8 -25.9 451.7 -29.7 453.7 -33.0 456.9 -35.6 460.1 -37.4 463.6 -38.5 467.2 -39.3 471.2 -39.3 474.3 -37.5 476.7 -34.7 477.9 -31.0 477.8 -27.0 477.2 -23.3 476.0 -19.7 474.6 -16.3 472.9 -13.0 471.0 -9.8 468.8 -6.9 465.8 -4.2 462.4 -2.2 461.2 -1.7
"""
}

private final class UncheckedBox: @unchecked Sendable {
    let value: AnyObject
    init(_ v: AnyObject) { value = v }
}
