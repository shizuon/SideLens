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

    func testCameraInsetClearsLensControls() throws {
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        let adjust = app.buttons["调节"]
        let inset = app.buttons["相机小窗"]
        let zoom = app.sliders["缩放"]
        let mirror = app.buttons["镜像翻转"]
        app.activate()
        if !adjust.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        try XCTSkipUnless(adjust.exists && inset.exists, "请先连接副屏并将相机放在小窗里")
        let original = device.orientation
        let wasOpen = zoom.exists
        defer {
            if !wasOpen && zoom.exists { adjust.tap() }
            device.orientation = original
        }
        device.orientation = .portrait
        if !zoom.exists { adjust.tap() }
        XCTAssertTrue(zoom.waitForExistence(timeout: 2))
        let corner = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.8))
        inset.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: corner)
        XCTAssertLessThan(inset.frame.midX, app.frame.midX)
        XCTAssertLessThan(inset.frame.maxY, zoom.frame.minY)
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            device.orientation = orientation
            XCTAssertTrue(zoom.waitForExistence(timeout: 2))
            for button in [inset, adjust, mirror, app.buttons["复位"], app.buttons["交换主画面与小窗"], app.buttons["结束连接"]] {
                XCTAssertTrue(button.isHittable)
                XCTAssertTrue(app.frame.contains(button.frame))
                XCTAssertGreaterThanOrEqual(button.frame.width, 44, button.label)
                XCTAssertGreaterThanOrEqual(button.frame.height, 44, button.label)
            }
            XCTAssertTrue(zoom.isHittable)
            XCTAssertTrue(app.frame.contains(zoom.frame))
            XCTAssertFalse(inset.frame.intersects(zoom.frame))
            XCTAssertFalse(inset.frame.intersects(mirror.frame))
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
        XCTAssertTrue(app.frame.contains(cableText.frame))
        XCTAssertTrue(app.frame.contains(app.staticTexts["摄像头和麦克风默认关闭"].frame))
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
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connect with a cable"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Camera and mic are off by default"].exists)
        app.buttons["Wi-Fi"].tap()
        XCTAssertTrue(app.staticTexts["Enter the pairing code on Mac"].waitForExistence(timeout: 4))
        device.orientation = .landscapeRight
        let usb = app.buttons["USB"]
        XCTAssertTrue(usb.waitForExistence(timeout: 4))
        XCTAssertTrue(usb.isHittable)
        XCTAssertTrue(app.frame.contains(app.staticTexts["Enter the pairing code on Mac"].frame))
        usb.tap()
        XCTAssertTrue(app.staticTexts["Connect with a cable"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.frame.contains(app.staticTexts["Camera and mic are off by default"].frame))
    }
}
