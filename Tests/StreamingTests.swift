import AVFoundation
import Network
import XCTest
@testable import SideLens

final class StreamingTests: XCTestCase {
    func testLANBrowsesBothWiFiAndEthernet() {
        XCTAssertTrue(LANTransport.accepts(name: "en1", type: .wifi))
        XCTAssertTrue(LANTransport.accepts(name: "en9", type: .wifi))
        let browse = LANTransport.browseParameters()
        XCTAssertNil(browse.requiredInterface)
        XCTAssertEqual(browse.requiredInterfaceType, .other)
        XCTAssertFalse(browse.includePeerToPeer)
        XCTAssertEqual(Set(browse.prohibitedInterfaceTypes ?? []), [.cellular, .other])
        XCTAssertFalse(LANTransport.accepts(name: "en99999", type: .wiredEthernet))
        XCTAssertFalse(LANTransport.accepts(name: "bridge101", type: .wiredEthernet))
        XCTAssertFalse(LANTransport.accepts(name: "anri2", type: .wiredEthernet))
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

    func testPhysicalEthernetIncludesDocksButExcludesPhoneTethering() {
        XCTAssertTrue(LANTransport.isEthernetPort("IOService:/lan0@0/AppleEthernetRL/AppleSkywalkAVBLegacyEthernet/en0"))
        XCTAssertTrue(LANTransport.isEthernetPort("IOService:/USB Hub@1/USB LAN@2/AppleUSBNCM11Data/en9"))
        XCTAssertFalse(LANTransport.isEthernetPort("IOService:/USB Hub@1/iPhone@2/AppleUSBEthernet@2/AppleUSBEthernetHostAQM/en6"))
        XCTAssertFalse(LANTransport.isEthernetPort("IOService:/iPhone@3/NCM Control@4/AppleUSBNCM11Data/en9"))
        XCTAssertFalse(LANTransport.isEthernetPort("IOService:/AppleUSBEthernetHost/en0"))
        XCTAssertFalse(LANTransport.isEthernetPort("IOService:/AppleUSBNCMData@1/AppleUSBDeviceNCM11Data/en4"))
        XCTAssertFalse(LANTransport.isEthernetPort("IOService:/AppleThunderboltIPService/AppleThunderboltIPPort/en2"))
    }

    func testLANConnectionsPinBothPairingMethodsToTheAnnouncingInterface() throws {
        let interface = try XCTUnwrap(IPv6Address("fe80::1%en0")?.interface)
        let phone = UUID()
        let receiver = LANTransport.Receiver(phone: phone, name: "Test", type: Transport.service,
                                             domain: "local.", interface: interface)
        let saved = Pairing(id: UUID(), phone: phone, name: "Test", key: Pairing.newKey())
        for client in [receiver.connection(code: "12345678"), receiver.connection(code: "", pairings: [saved])] {
            defer { client.cancel() }
            XCTAssertEqual(client.endpoint, .service(name: "Test", type: Transport.service, domain: "local.", interface: interface))
            XCTAssertEqual(client.parameters.requiredInterface, interface)
            XCTAssertFalse(client.parameters.includePeerToPeer)
            XCTAssertTrue(client.parameters.defaultProtocolStack.applicationProtocols.contains { $0 is NWProtocolTLS.Options })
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

    func testPixelPlacementPreservesExactOneToOneAlignment() {
        let proMax = PixelPlacement.fit(source: CGSize(width: 2796, height: 1288),
                                        in: CGSize(width: 2796, height: 1290), fill: false)
        XCTAssertTrue(proMax.exact)
        XCTAssertEqual(proMax.transform, CGAffineTransform(translationX: 0, y: 1))

        let mini = PixelPlacement.fit(source: CGSize(width: 2436, height: 1124),
                                      in: CGSize(width: 2436, height: 1125), fill: false)
        XCTAssertTrue(mini.exact)
        XCTAssertEqual(mini.transform, .identity)

        let se = PixelPlacement.fit(source: CGSize(width: 1334, height: 750),
                                    in: CGSize(width: 1334, height: 750), fill: false)
        XCTAssertTrue(se.exact)
        XCTAssertEqual(se.transform, .identity)

        let scaled = PixelPlacement.fit(source: CGSize(width: 2340, height: 1080),
                                        in: CGSize(width: 2796, height: 1290), fill: false)
        XCTAssertFalse(scaled.exact)
        XCTAssertEqual(scaled.transform.a, scaled.transform.d, accuracy: 1e-6)
        XCTAssertEqual(scaled.transform.tx.rounded(), scaled.transform.tx)
        XCTAssertEqual(scaled.transform.ty.rounded(), scaled.transform.ty)

        let filled = PixelPlacement.fit(source: CGSize(width: 1920, height: 1080),
                                        in: CGSize(width: 2796, height: 1290), fill: true)
        XCTAssertFalse(filled.exact)
        XCTAssertEqual(filled.transform.a, 2796.0 / 1920.0, accuracy: 1e-6)
        XCTAssertEqual(filled.transform.d, 2796.0 / 1920.0, accuracy: 1e-6)
    }

    func testTransportSpecificBitratesAndOptions() throws {
        XCTAssertEqual(StreamQuality.best.bitrate(for: .usb), 50_000_000)
        XCTAssertEqual(StreamQuality.best.bitrate(for: .wifi), 30_000_000)
        for quality in StreamQuality.allCases {
            XCTAssertGreaterThan(quality.bitrate(for: .usb), quality.bitrate(for: .wifi))
        }
        XCTAssertGreaterThan(StreamQuality.best.bitrate(for: .usb), StreamQuality.balanced.bitrate(for: .usb))
        XCTAssertGreaterThan(StreamQuality.balanced.bitrate(for: .usb), StreamQuality.fast.bitrate(for: .usb))

        var opts = DesktopOptions()
        XCTAssertTrue(opts.blockNonHiDPI)
        XCTAssertEqual(opts.strategy, .balanced)
        XCTAssertTrue(opts.strategy.lowLatency)
        XCTAssertFalse(opts.strategy.prioritizeSpeed)
        XCTAssertEqual(opts.effectiveBitrate(for: .usb), 50_000_000)
        XCTAssertEqual(opts.effectiveBitrate(for: .wifi), 30_000_000)

        opts.customBitrateMbps = 72
        XCTAssertEqual(opts.effectiveBitrate(for: .usb), 72_000_000)
        XCTAssertEqual(opts.effectiveBitrate(for: .wifi), 72_000_000)
        opts.customBitrateMbps = 2
        XCTAssertEqual(opts.effectiveBitrate(for: .usb), 6_000_000)
        opts.customBitrateMbps = 200
        XCTAssertEqual(opts.effectiveBitrate(for: .usb), 100_000_000)

        var qualityOnly = opts
        qualityOnly.customBitrateMbps = 64
        qualityOnly.strategy = .quality
        XCTAssertFalse(qualityOnly.strategy.lowLatency)
        XCTAssertFalse(qualityOnly.requiresDisplayReconfigure(from: opts))
        var large = opts
        large.largeText = true
        XCTAssertTrue(large.requiresDisplayReconfigure(from: opts))

        let suite = try XCTUnwrap(UserDefaults(suiteName: "SideLensTests.DesktopOptions.\(UUID().uuidString)"))
        opts.fps = 60
        opts.quality = .balanced
        opts.customBitrateMbps = 44
        opts.strategy = .quality
        opts.largeText = true
        opts.blockNonHiDPI = false
        opts.chroma444 = true
        opts.save(to: suite)
        let loaded = DesktopOptions.load(from: suite)
        XCTAssertEqual(loaded, opts)
        XCTAssertFalse(loaded.constrained(to: DisplayCapabilities(refresh: 60, hevc: true, hevc444: false)).chroma444)
        XCTAssertTrue(loaded.constrained(to: DisplayCapabilities(refresh: 60, hevc: true, hevc444: true)).chroma444)
    }

    func testDisplayArrangementPreservesEdgeAndAlignmentAcrossResizes() throws {
        let main = DisplayArrangement.ScreenInfo(id: 1, bounds: CGRect(x: 0, y: 0, width: 2048, height: 1152),
                                                 vendor: 0x4c23, model: 0x2453, serial: 1)
        let lower = DisplayArrangement.ScreenInfo(id: 2, bounds: CGRect(x: 452, y: 1152, width: 1280, height: 720),
                                                  vendor: 0x1253, model: 0x2555, serial: 2)
        let phoneRight = DisplayArrangement.ScreenInfo(id: 5, bounds: CGRect(x: 2048, y: 169, width: 1398, height: 644),
                                                       vendor: 0x534c, model: 0x0101, serial: 0x534c0001)
        let right = try XCTUnwrap(DisplayArrangement.capture(virtual: 5, screens: [main, lower, phoneRight]))
        XCTAssertEqual(right.edge, .right)
        XCTAssertEqual(right.anchorVendor, main.vendor)
        // Toggle largeText: 1398x644 -> 1170x540 stays flush right with same center Y, and back -> exact (2048, 169)
        let enlarged = try XCTUnwrap(right.resolveOrigin(for: CGSize(width: 1170, height: 540),
                                                         excluding: 5, screens: [main, lower, phoneRight], mainID: 1))
        XCTAssertEqual(enlarged, CGPoint(x: 2048, y: 221))
        let restored = try XCTUnwrap(right.resolveOrigin(for: CGSize(width: 1398, height: 644),
                                                         excluding: 5, screens: [main, lower, phoneRight], mainID: 1))
        XCTAssertEqual(restored, CGPoint(x: 2048, y: 169))

        // Left and top edges stay flush with zero gap when width/height shrinks
        let phoneLeft = DisplayArrangement.ScreenInfo(id: 5, bounds: CGRect(x: -1398, y: 200, width: 1398, height: 644),
                                                      vendor: 0x534c, model: 0x0101, serial: 1)
        let left = try XCTUnwrap(DisplayArrangement.capture(virtual: 5, screens: [main, phoneLeft]))
        XCTAssertEqual(left.edge, .left)
        let leftShrunk = try XCTUnwrap(left.resolveOrigin(for: CGSize(width: 1170, height: 540),
                                                          excluding: 5, screens: [main, phoneLeft], mainID: 1))
        XCTAssertEqual(leftShrunk.x, -1170)

        let phoneTop = DisplayArrangement.ScreenInfo(id: 5, bounds: CGRect(x: 342, y: -644, width: 1398, height: 644),
                                                     vendor: 0x534c, model: 0x0101, serial: 1)
        let top = try XCTUnwrap(DisplayArrangement.capture(virtual: 5, screens: [main, phoneTop]))
        XCTAssertEqual(top.edge, .top)
        let topShrunk = try XCTUnwrap(top.resolveOrigin(for: CGSize(width: 1170, height: 540),
                                                        excluding: 5, screens: [main, phoneTop], mainID: 1))
        XCTAssertEqual(topShrunk.y, -540)

        // Fallback to main display if original anchor is unplugged
        let laptop = DisplayArrangement.ScreenInfo(id: 9, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                                   vendor: 0x0610, model: 0x9999, serial: 0)
        let fallback = try XCTUnwrap(right.resolveOrigin(for: CGSize(width: 1398, height: 644),
                                                         excluding: 5, screens: [laptop], mainID: 9))
        XCTAssertEqual(fallback.x, 1512)
    }
}
