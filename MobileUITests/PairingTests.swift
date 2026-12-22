import XCTest

@MainActor
final class PairingTests: XCTestCase {
    func testLandscapePairingAndReturnToUSB() throws {
        let device = XCUIDevice.shared
        let app = XCUIApplication()
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        app.launch()
        let wifi = app.buttons["Wi-Fi"]
        XCTAssertTrue(wifi.waitForExistence(timeout: 6))
        XCTAssertTrue(wifi.isHittable)
        let cableText = app.staticTexts["用数据线连接 Mac"]
        XCTAssertTrue(cableText.waitForExistence(timeout: 3))
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Landscape USB"
        attachment.lifetime = .keepAlways
        add(attachment)
        wifi.tap()
        let codeTitle = app.staticTexts["在 Mac 上输入配对码"]
        XCTAssertTrue(codeTitle.waitForExistence(timeout: 5))
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if system.alerts.firstMatch.waitForExistence(timeout: 1) {
            let allow = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"])).firstMatch
            if allow.exists { allow.tap() }
        }
        device.orientation = .portrait
        let usb = app.buttons["USB"]
        XCTAssertTrue(usb.waitForExistence(timeout: 5))
        XCTAssertTrue(usb.isHittable)
        usb.tap()
        XCTAssertTrue(cableText.waitForExistence(timeout: 5))
        XCTAssertFalse(codeTitle.exists)
    }
}
