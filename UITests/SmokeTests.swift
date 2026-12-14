import XCTest

final class SmokeTests: XCTestCase {
    func testLaunch() throws {
        let app = XCUIApplication()
        app.launch()
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "00-launch"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
