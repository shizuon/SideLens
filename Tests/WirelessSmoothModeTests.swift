import Security
import XCTest

final class WirelessSmoothModeTests: XCTestCase {
    func testXPCRequirementsCompileAndRejectUnrelatedCode() async throws {
        var code: SecStaticCode?
        XCTAssertEqual(SecStaticCodeCreateWithPath(URL(fileURLWithPath: "/bin/ls") as CFURL, [], &code), errSecSuccess)
        let unrelated = try XCTUnwrap(code)
        for identifier in [WirelessService.appID, WirelessService.name] {
            var requirement: SecRequirement?
            let text = WirelessService.requirement(for: identifier, team: "TESTTEAM01")
            XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &requirement), errSecSuccess)
            XCTAssertEqual(SecStaticCodeCheckValidity(unrelated, [], try XCTUnwrap(requirement)), errSecCSReqFailed)
        }
    }

    private final class Interface {
        var up: Bool? = true
        var changes: [Bool] = []
        var ignorePause = false
        var failedRestores = 0
        var controller: WirelessController {
            WirelessController(read: { self.up }, set: { requested in
                self.changes.append(requested)
                if requested && self.failedRestores > 0 {
                    self.failedRestores -= 1
                    return false
                }
                if requested || !self.ignorePause { self.up = requested }
                return true
            })
        }
    }

    func testOnlyLastConnectionRestoresAndReleasesOnce() {
        let device = Interface(), a = UUID(), b = UUID()
        let control = device.controller
        XCTAssertEqual(control.acquire(a), .success)
        XCTAssertEqual(control.acquire(a), .success)
        XCTAssertEqual(control.acquire(b), .success)
        XCTAssertEqual(control.release(a), .success)
        XCTAssertEqual(control.release(a), .success)
        XCTAssertEqual(device.changes, [false])
        XCTAssertEqual(control.release(b), .success)
        XCTAssertEqual(control.release(b), .success)
        XCTAssertEqual(device.changes, [false, true])
    }

    func testDisabledOrAbsentInterfaceIsNotChanged() {
        let device = Interface(), owner = UUID()
        let control = device.controller
        device.up = false
        XCTAssertEqual(control.acquire(owner), .alreadyDown)
        XCTAssertEqual(control.release(owner), .success)
        device.up = nil
        XCTAssertEqual(control.acquire(owner), .unavailable)
        XCTAssertEqual(control.restore(), .success)
        XCTAssertTrue(device.changes.isEmpty)
    }

    func testReactivationsStopBeingHandledOnDisconnect() {
        let device = Interface(), owner = UUID()
        let control = device.controller
        XCTAssertEqual(control.acquire(owner), .success)
        for _ in 0..<3 {
            device.up = true
            XCTAssertEqual(control.maintain(), .success)
            XCTAssertEqual(device.up, false)
        }
        XCTAssertEqual(control.release(owner), .success)
        XCTAssertEqual(control.maintain(), .success)
        XCTAssertEqual(device.changes, [false, false, false, false, true])
    }

    func testFailedRestoreIsRetriedWithoutAClient() {
        let device = Interface(), owner = UUID()
        let control = device.controller
        XCTAssertEqual(control.acquire(owner), .success)
        device.failedRestores = 3
        XCTAssertEqual(control.release(owner), .restoreFailed)
        XCTAssertTrue(control.ownsPause)
        XCTAssertEqual(control.maintain(), .success)
        XCTAssertEqual(device.up, true)
        XCTAssertFalse(control.ownsPause)
    }

    func testShutdownRestoresWhileClientsAreStillConnected() {
        let device = Interface()
        let control = device.controller
        XCTAssertEqual(control.acquire(UUID()), .success)
        XCTAssertEqual(control.restore(), .success)
        XCTAssertEqual(device.changes, [false, true])
    }

    func testCannotClaimSuccessWhenInterfaceRemainsUp() {
        let device = Interface()
        device.ignorePause = true
        let control = device.controller
        XCTAssertEqual(control.acquire(UUID()), .unavailable)
        XCTAssertFalse(control.ownsPause)
        XCTAssertEqual(device.up, true)
    }
}
