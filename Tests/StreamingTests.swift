import AVFoundation
import Network
import XCTest
@testable import SideLens

final class StreamingTests: XCTestCase {
    func testWiFiRejectsChargingCableAndOtherInterfaces() {
        XCTAssertTrue(LANTransport.accepts(name: "en1", type: .wifi))
        XCTAssertFalse(LANTransport.accepts(name: "en0", type: .wiredEthernet))
        XCTAssertFalse(LANTransport.accepts(name: "en9", type: .wiredEthernet))
        XCTAssertTrue(LANTransport.accepts(name: "en9", type: .wifi))
        XCTAssertEqual(LANTransport.wifiParameters().requiredInterfaceType, .wifi)
        XCTAssertEqual(LANTransport.wifiParameters(code: "12345678").requiredInterfaceType, .wifi)
        XCTAssertNotEqual(Transport.usb.parameters(code: "").requiredInterfaceType, .wifi)
        XCTAssertFalse(LANTransport.accepts(name: "bridge101", type: .wiredEthernet))
        for name in ["llw0", "awdl0", "pdp_ip0", "utun2", "anpi1"] {
            XCTAssertFalse(LANTransport.accepts(name: name, type: .wifi))
        }
        XCTAssertFalse(LANTransport.accepts(name: "en1", type: .other))
        for parameters in [NWParameters.tcp, .udp] {
            LANTransport.configure(parameters)
            XCTAssertFalse(parameters.includePeerToPeer)
            XCTAssertTrue(parameters.prohibitedInterfaceTypes?.contains(.cellular) == true)
        }
    }

    func testPeerNetworkBoundary() throws {
        XCTAssertTrue(LANTransport.accepts(peer: .hostPort(host: "127.0.0.1", port: 9000)))
        XCTAssertTrue(LANTransport.accepts(peer: .hostPort(host: "::1", port: 9000)))
        let home = Data([10, 0, 0, 15])
        let mask = Data([255, 255, 255, 0])
        XCTAssertTrue(LANTransport.sameSubnet(Data([10, 0, 0, 16]), home, mask: mask))
        XCTAssertFalse(LANTransport.sameSubnet(Data([10, 0, 1, 16]), home, mask: mask))
        let local = try XCTUnwrap(IPv6Address("fd11::1234")).rawValue
        let prefix = try XCTUnwrap(IPv6Address("ffff:ffff:ffff:ffff::")).rawValue
        XCTAssertTrue(LANTransport.sameSubnet(try XCTUnwrap(IPv6Address("fd11::abcd")).rawValue, local, mask: prefix))
        XCTAssertFalse(LANTransport.sameSubnet(try XCTUnwrap(IPv6Address("fd11:1::abcd")).rawValue, local, mask: prefix))
    }

    func testEarlyCaptureWaitsForItsSlotAndNewerCaptureCanReplaceIt() {
        var limiter = FrameRateLimiter(framesPerSecond: 120)
        let interval = 1.0 / 120
        XCTAssertEqual(limiter.liveDelay(at: 0), 0)
        XCTAssertEqual(limiter.liveDelay(at: 0.005), interval - 0.005, accuracy: 1e-9)
        XCTAssertEqual(limiter.liveDelay(at: 0.007), interval - 0.007, accuracy: 1e-9)
        XCTAssertEqual(limiter.liveDelay(at: interval), 0)
        XCTAssertEqual(limiter.liveDelay(at: interval), interval, accuracy: 1e-9)
    }

    func testLivePacingBoundsCatchUpAndRestartsAfterStall() {
        var limiter = FrameRateLimiter(framesPerSecond: 120)
        let interval = 1.0 / 120
        XCTAssertEqual(limiter.liveDelay(at: 0), 0)
        let late = 1.8 * interval
        XCTAssertEqual(limiter.liveDelay(at: late), 0)
        XCTAssertEqual(limiter.liveDelay(at: late), interval / 2, accuracy: 1e-9)
        XCTAssertEqual(limiter.liveDelay(at: 1), 0)
        XCTAssertEqual(limiter.liveDelay(at: 1), interval, accuracy: 1e-9)
    }

    func testLive125HzCaptureIsPacedWithoutDoubleLengthGaps() {
        var limiter = FrameRateLimiter(framesPerSecond: 120)
        var sent = [Double]()
        var pending: Double?
        for i in 0..<1250 {
            let now = Double(i) / 125
            if let due = pending, due < now {
                XCTAssertEqual(limiter.liveDelay(at: due), 0)
                sent.append(due)
            }
            let wait = limiter.liveDelay(at: now)
            pending = wait == 0 ? nil : now + wait
            if wait == 0 { sent.append(now) }
        }
        XCTAssertEqual(sent.count, 1200)
        XCTAssertTrue(zip(sent, sent.dropFirst()).allSatisfy { $1 - $0 < 0.010 })
    }

    func testFourCombinedSlotsAndInOrderCompletion() throws {
        let flow = VideoWindow()
        var sent: [UInt8] = []
        func reserve() -> UInt64? {
            flow.reserve(bitrate: 18_000_000, parallelism: 2, emit: { sent.append($0[0]) })
        }
        let a = try XCTUnwrap(reserve())
        let b = try XCTUnwrap(reserve())
        XCTAssertNil(reserve())
        flow.complete(b, data: Data([2]))
        XCTAssertTrue(sent.isEmpty)
        flow.complete(a, data: Data([1]))
        let c = try XCTUnwrap(reserve())
        let d = try XCTUnwrap(reserve())
        flow.complete(c, data: Data([3]))
        XCTAssertNil(reserve())
        flow.complete(d, data: Data([4]))
        XCTAssertNil(reserve())
        XCTAssertEqual(sent, [1, 2, 3, 4])
        flow.acknowledge()
        XCTAssertNotNil(reserve())
        XCTAssertNil(reserve())
    }

    func testOversizedKeyframeWaitsAndWakesLatestCapture() throws {
        let flow = VideoWindow()
        var sent: [Int] = []
        var wakes = 0
        func reserve() -> UInt64? {
            flow.reserve(bitrate: 8_000, parallelism: 2, emit: { sent.append($0.count) }, retry: { wakes += 1 })
        }
        let a = try XCTUnwrap(reserve()), b = try XCTUnwrap(reserve())
        flow.complete(a, data: Data(repeating: 42, count: 500))
        flow.complete(b, data: Data(repeating: 20, count: 25))
        XCTAssertEqual(sent, [500])
        XCTAssertNil(reserve())
        XCTAssertTrue(flow.timedOut(at: ProcessInfo.processInfo.systemUptime + 6))
        flow.acknowledge()
        XCTAssertEqual(wakes, 1)
        XCTAssertEqual(sent, [500, 25])
        let c = try XCTUnwrap(reserve())
        flow.complete(c, data: nil)
        flow.acknowledge()
        XCTAssertFalse(flow.timedOut(at: ProcessInfo.processInfo.systemUptime + 6))
    }

    func testDesktopQualityAndLowPowerRate() {
        var settings = DesktopOptions()
        let landscape = Panel(width: 2796, height: 1290)
        XCTAssertEqual(settings.constrained(to: DisplayCapabilities(refresh: 60, hevc: true)).fps, 60)
        XCTAssertEqual(settings.constrained(to: DisplayCapabilities(refresh: 120, hevc: true)).fps, 120)
        settings.quality = .balanced
        XCTAssertEqual(settings.videoSize(width: 2796, height: 1288, inside: landscape), Panel(width: 2096, height: 966))
        settings.quality = .fast
        XCTAssertEqual(settings.videoSize(width: 2796, height: 1288, inside: landscape), Panel(width: 1398, height: 644))
    }

    func testPanelAsksOnlyDuringMotion() {
        final class Link: PanelRateLink {
            var isPaused = true
            var invalid = false
            func invalidate() { invalid = true }
        }
        final class Tick: PanelRateTimer { func cancel() {} }
        let link = Link()
        var tick: (() -> Void)?
        var clock = 1.0
        let hold = PanelRateHold(isPhone: true, makeLink: { link },
                                 makeTimer: { _, fn in tick = fn; return Tick() }, now: { clock })
        hold.panelRate = 60
        XCTAssertFalse(hold.isHolding)
        hold.panelRate = 120
        hold.noteFrame()
        XCTAssertTrue(link.isPaused)
        clock += 0.01
        hold.noteFrame()
        XCTAssertFalse(link.isPaused)
        clock += 0.55
        hold.noteFrame()
        tick?()
        XCTAssertTrue(link.isPaused)
        hold.panelRate = 0
        XCTAssertTrue(link.invalid)
    }

    func testVideoParametersRejectMissingOrTruncatedSets() {
        let reader = VideoReader()
        for data in [Data([3]), Data([2, 0, 0, 1, 0, 0]), Data([3, 0, 0, 0, 1, 42, 0, 0, 0, 0])] {
            XCTAssertThrowsError(try reader.sample(data))
        }
    }
}
