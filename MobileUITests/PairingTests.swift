import XCTest

@MainActor
final class PairingTests: XCTestCase {
    #if !targetEnvironment(simulator)
    func testReopenPictureInPictureWithCamera() throws {
        let app = XCUIApplication()
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard").icons.firstMatch
        let start = app.buttons["开启画中画"]
        let flip = app.buttons["翻转"]
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        app.activate()
        if !start.exists { center.tap() }
        try XCTSkipUnless(flip.waitForExistence(timeout: 2), "请先在真机连接映伴并开启相机")
        for _ in 0..<3 {
            XCTAssertTrue(start.waitForExistence(timeout: 3))
            start.tap()
            XCTAssertTrue(home.waitForExistence(timeout: 5))
            app.activate()
            XCTAssertTrue(home.waitForNonExistence(timeout: 5))
            if !start.waitForExistence(timeout: 1) { center.tap() }
            XCTAssertTrue(flip.waitForExistence(timeout: 3))
            XCTAssertTrue(start.exists)
        }
    }
    #endif

    func testLandscapePairingAndReturnToUSB() throws {
        let device = XCUIDevice.shared
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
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

    func testEnglishPairing() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connect with a cable"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Camera and mic are off by default"].exists)
        app.buttons["Wi-Fi"].tap()
        XCTAssertTrue(app.staticTexts["Enter the pairing code on Mac"].waitForExistence(timeout: 4))
        app.buttons["USB"].tap()
        XCTAssertTrue(app.staticTexts["Connect with a cable"].waitForExistence(timeout: 4))
    }
}
