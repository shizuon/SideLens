import XCTest
import AVFoundation
import Network
@testable import SideLens

final class SideLensTests: XCTestCase {
    func testDirectAccessStaysWithThePairedMac() throws {
        let phone = UUID(), nonce = UUID()
        let first = Pairing(id: UUID(), phone: phone, name: "Mac", key: Pairing.newKey(), directAccess: true)
        let second = Pairing(id: UUID(), phone: phone, name: "Mac", key: Pairing.newKey())
        let saved = Pairings(identity: phone, devices: [first, second])
        for device in [first, second] {
            let result = try saved.authenticate(id: device.id, name: "Mac", proof: device.proof(for: nonce), nonce: nonce)
            XCTAssertEqual(result.directAccess, device.directAccess)
        }
        XCTAssertThrowsError(try saved.authenticate(id: first.id, name: "Mac", proof: second.proof(for: nonce), nonce: nonce))
        XCTAssertThrowsError(try saved.authenticate(id: first.id, name: "Mac", proof: first.proof(for: UUID()), nonce: nonce))
        XCTAssertThrowsError(try saved.authenticate(id: first.id, name: "Mac", proof: nil, nonce: nonce))
        let forgotten = Pairings(identity: phone, devices: [second])
        let fresh = try forgotten.authenticate(id: first.id, name: "Mac", proof: first.proof(for: nonce), nonce: nonce)
        XCTAssertFalse(fresh.directAccess)
        XCTAssertFalse(fresh.accepts(first.proof(for: nonce), for: nonce))
    }

    func testLensAndGainControls() throws {
        let lens = LensSettings(zoom: 3, exposure: -2, locked: true, mirrored: true)
        let data = try JSONEncoder().encode(Message.lens(lens))
        guard case .lens(let settings) = try JSONDecoder().decode(Message.self, from: data) else {
            return XCTFail("Missing lens state")
        }
        XCTAssertEqual(settings, lens)
        XCTAssertTrue(settings.mirrored)
        XCTAssertTrue(settings.valid)
        let legacy = Data(#"{"lens":{"_0":{"zoom":1.5,"exposure":0.5,"locked":true}}}"#.utf8)
        guard case .lens(let decoded) = try JSONDecoder().decode(Message.self, from: legacy) else {
            return XCTFail("Legacy lens message failed to decode")
        }
        XCTAssertEqual(decoded, LensSettings(zoom: 1.5, exposure: 0.5, locked: true, mirrored: false))
        XCTAssertFalse(LensSettings(zoom: 3.1).valid)
        XCTAssertFalse(LensSettings(exposure: -2.1).valid)
        let pcm = [Int16](repeating: 8192, count: 960).withUnsafeBytes { Data($0) }
        for gain: Float in [0, 0.5, 1, 2] {
            XCTAssertTrue(Sound.gainRange.contains(gain))
            let samples = SoundBuffer()
            samples.append(pcm, gain: gain)
            var frame = [Float](repeating: -1, count: 2)
            samples.render(&frame, frames: 1)
            XCTAssertEqual(frame, [gain / 4, gain / 4])
        }
        XCTAssertFalse(Sound.gainRange.contains(-1))
        XCTAssertTrue(Sound.gainRange.contains(Sound.amplitude(36)))
        XCTAssertFalse(Sound.gainRange.contains(Sound.amplitude(37)))
        XCTAssertEqual(Sound.previousGain(4), 12)
        XCTAssertEqual(Sound.previousGain(0), 26)
        XCTAssertEqual(Sound.previousGain(1), 0)
        XCTAssertEqual(Sound.amplitude(-6), 0.5012, accuracy: 0.001)
        XCTAssertEqual(Sound.amplitude(26), 19.953, accuracy: 0.001)
        for enabled in [false, true] {
            let command = try JSONEncoder().encode(Message.microphoneGain(2, limiter: enabled))
            guard case .microphoneGain(2, let limiter) = try JSONDecoder().decode(Message.self, from: command) else {
                return XCTFail("Missing microphone gain")
            }
            XCTAssertEqual(limiter, enabled)
        }
        for rate in [44100, 48000] {
            let command = try JSONEncoder().encode(Message.microphoneRate(rate))
            guard case .microphoneRate(let value) = try JSONDecoder().decode(Message.self, from: command) else {
                return XCTFail("Missing sample rate")
            }
            XCTAssertEqual(rate, value)
        }
    }

    func testVoiceRouteAndPictureReport() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let previous = Data(#"{"sensors":{"camera":true,"mic":true,"front":true}}"#.utf8)
        guard case .sensors(true, true, true, nil) = try decoder.decode(Message.self, from: previous) else {
            return XCTFail("A regular microphone must remain on the media link")
        }
        let mic = Message.sensors(camera: true, mic: true, front: false, usbAudio: true)
        guard case .sensors(true, true, false, true) = try decoder.decode(Message.self, from: encoder.encode(mic)) else {
            return XCTFail("USB microphone state was lost")
        }
        let report = PlaybackReport(received: 60, displayed: 0, p95: 17, stalls: 0, elapsed: 5, frames: 300,
                                    presented: 0, pipFrames: 275)
        let item = try decoder.decode(Message.self, from: encoder.encode(Message.playback(report)))
        guard case .playback(let received) = item else { return XCTFail("Playback report was lost") }
        XCTAssertEqual(received.pipFrames, 275)
        XCTAssertEqual(received.presented, 0)
    }

    func testCompactDisplaysKeepHiDPIInBothOrientations() {
        var options = DesktopOptions()
        for (short, long, width, height, zoomedHeight) in [
            (750, 1334, 576, 1024, 960),  // Both iPhone SE generations
            (1170, 2532, 584, 1266, 1168),
            (1125, 2436, 562, 1218, 1170)
        ] {
            let portrait = Panel(width: short, height: long)
            let landscape = Panel(width: long, height: short)
            options.largeText = false
            XCTAssertEqual(options.desktop(for: portrait), Panel(width: width, height: height))
            XCTAssertEqual(options.desktop(for: landscape), Panel(width: height, height: width))
            let stream = Panel(width: min(width * 2, short), height: min(height * 2, long))
            XCTAssertEqual(options.videoSize(width: width * 2, height: height * 2, inside: portrait), stream)
            options.largeText = true
            XCTAssertEqual(options.desktop(for: portrait), Panel(width: 540, height: zoomedHeight))
            XCTAssertEqual(options.desktop(for: landscape), Panel(width: zoomedHeight, height: 540))
            let enlarged = Panel(width: min(zoomedHeight * 2, long), height: min(1080, short))
            XCTAssertEqual(options.videoSize(width: zoomedHeight * 2, height: 1080, inside: landscape), enlarged)
        }
    }

    func testNativeLandscapeAndPortraitMatchThe14ProMax() {
        var settings = DesktopOptions()
        XCTAssertEqual(settings.desktop(for: Panel(width: 2796, height: 1290)), Panel(width: 1398, height: 644))
        XCTAssertEqual(settings.desktop(for: Panel(width: 1290, height: 2796)), Panel(width: 644, height: 1398))
        settings.largeText = true
        XCTAssertEqual(settings.desktop(for: Panel(width: 2796, height: 1290)), Panel(width: 1170, height: 540))
        settings.mode = .mirror
        let mirrored = settings.videoSize(width: 4096, height: 2304, inside: Panel(width: 2796, height: 1290))
        XCTAssertEqual(mirrored, Panel(width: 2292, height: 1290))
    }

    func testOnlyLoopbackIsAcceptedAsUSB() {
        let port = NWEndpoint.Port(rawValue: Transport.usbPort)!
        XCTAssertTrue(Transport.isWiredPeer(.hostPort(host: .ipv4(.loopback), port: port)))
        XCTAssertTrue(Transport.isWiredPeer(.hostPort(host: .ipv6(.loopback), port: port)))
        XCTAssertTrue(Transport.isWiredPeer(.hostPort(host: "::ffff:127.0.0.1", port: port)))
        XCTAssertFalse(Transport.isWiredPeer(.hostPort(host: "192.168.2.2", port: port)))
        XCTAssertFalse(Transport.isWiredPeer(.hostPort(host: "fe80::1234", port: port)))
        XCTAssertNil(Usbmux.device(fromProperties: ["DeviceID": 1, "ConnectionType": "Network"]))
        XCTAssertEqual(Usbmux.device(fromProperties: ["DeviceID": 5, "ConnectionType": "USB"])?.deviceID, 5)
    }

    func testFramingRejectsBadNetworkSizes() {
        XCTAssertFalse(Link.Kind.sound.accepts(127))
        XCTAssertFalse(Link.Kind.video.accepts(9_000_000))
        XCTAssertFalse(Link.Kind.message.accepts(0))
        XCTAssertFalse(Link.Kind.videoAck.accepts(1))
        XCTAssertTrue(Link.Kind.sound.accepts(960))
        var bad = Data()
        bad.appendBig(200)
        bad.append(Data(repeating: 0, count: 50))
        XCTAssertThrowsError(try VideoReader().sample(bad))
    }

    func testAudioPrimeUnderflowAndBoundedLatency() {
        let input = SoundBuffer()
        var stereo = [Float](repeating: -1, count: 960)
        let chunk: [Int16] = Array(repeating: 8192, count: 480)
        let pcm = chunk.withUnsafeBytes { Data($0) }
        input.append(pcm, gain: 1)
        input.render(&stereo, frames: 480)
        XCTAssertEqual(stereo, [Float](repeating: 0, count: 960))
        input.append(pcm, gain: 2)
        input.render(&stereo, frames: 480)
        XCTAssertEqual(stereo, [Float](repeating: 0.25, count: 960))
        input.render(&stereo, frames: 480)
        XCTAssertEqual(stereo, [Float](repeating: 0.5, count: 960))
        input.render(&stereo, frames: 480)
        XCTAssertEqual(stereo, [Float](repeating: 0, count: 960))
        for _ in 0..<12 { input.append(pcm, gain: 1) }
        for _ in 0..<10 {
            input.render(&stereo, frames: 480)
            XCTAssertEqual(stereo[0], 0.25)
        }
        input.render(&stereo, frames: 480)
        XCTAssertEqual(stereo[0], 0)
    }

    func testAudioRouteResamplingAndMeter() throws {
        let converter = PCMConverter()
        for rate in [48_000.0, 44_100.0] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            let count = Int(rate / 100)
            let audio = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            audio.frameLength = AVAudioFrameCount(count)
            for i in 0..<count { audio.floatChannelData![0][i] = 0.25 }
            var description: CMAudioFormatDescription?
            XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: nil, asbd: format.streamDescription,
                layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
                formatDescriptionOut: &description), noErr)
            let stream = try XCTUnwrap(description)
            var sample: CMSampleBuffer?
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)),
                presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            XCTAssertEqual(CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: stream, sampleCount: count,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
                sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
            let captured = try XCTUnwrap(sample)
            XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(captured,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: audio.audioBufferList), noErr)
            CMSampleBufferSetDataReady(captured)
            var pcm = Data()
            for _ in 0..<10 { pcm.append(try converter.convert(captured)) }
            XCTAssertEqual(pcm.count / 2, 4800, accuracy: 50)
            XCTAssertEqual(Sound.peak(pcm), 0.5, accuracy: 0.06)
        }
    }

    func testBackpressureDoesNotBuildUpOrLoseCapacity() {
        let frames = FrameWindow(2)
        XCTAssertTrue(frames.reserve())
        XCTAssertTrue(frames.reserve())
        XCTAssertFalse(frames.reserve())
        frames.release()
        XCTAssertTrue(frames.reserve())
        XCTAssertFalse(frames.reserve())
        frames.release()
        frames.release()
        XCTAssertTrue(frames.reserve())
    }

    @MainActor
    func testSavedMacsAndFreshCodeShareOneWirelessListener() async throws {
        let phone = UUID()
        let devices = (1...2).map { Pairing(id: UUID(), phone: phone, name: "Mac \($0)", key: Pairing.newKey()) }
        let code = "53748162"
        let parameters = Transport.wifi.parameters(code: code, pairings: devices)
        parameters.requiredInterfaceType = .loopback
        let server = try NWListener(using: parameters, on: .any)
        let ready = expectation(description: "Waiting for pairing")
        var peers: [Link] = []
        defer {
            server.cancel()
            for peer in peers { peer.close() }
        }
        server.newConnectionHandler = { connection in
            DispatchQueue.main.async {
                let peer = Link(connection)
                peers.append(peer)
                peer.onReady = { [weak peer] in peer?.send(.challenge(phone: phone, nonce: UUID())) }
                peer.start()
            }
        }
        server.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        server.start(queue: .main)
        await fulfillment(of: [ready], timeout: 4)
        let port = try XCTUnwrap(server.port)
        let clients = devices.map { Transport.wifi.parameters(code: "", pairings: [$0]) }
        for options in clients + [Transport.wifi.parameters(code: code)] {
            let paired = expectation(description: "Admitted client")
            let client = Link(NWConnection(host: .ipv4(.loopback), port: port, using: options))
            client.onMessage = { message in
                if case .challenge(let id, _) = message, id == phone { paired.fulfill() }
            }
            client.start()
            await fulfillment(of: [paired], timeout: 4)
            client.close()
        }
    }

    func testWrongPairingCodeNeverStartsMedia() async throws {
        let params = Transport.wifi.parameters(code: "87654321")
        params.requiredInterfaceType = .loopback
        let listener = try NWListener(using: params, on: .any)
        defer { listener.cancel() }
        let rejected = expectation(description: "Peer must reject mismatched TLS pairing codes")
        let ready = expectation(description: "Listener active")
        let peers = Connections()
        listener.newConnectionHandler = { client in
            peers.inbound = client
            client.start(queue: .main)
        }
        listener.stateUpdateHandler = { state in if case .ready = state { ready.fulfill() } }
        listener.start(queue: .main)
        await fulfillment(of: [ready], timeout: 4)
        let port = try XCTUnwrap(listener.port)
        let link = Link(NWConnection(host: .ipv4(.loopback), port: port,
                                     using: Transport.wifi.parameters(code: "12345678")))
        link.onReady = { XCTFail("Mismatched code accepted") }
        link.onClose = { _ in rejected.fulfill() }
        await MainActor.run { link.start() }
        await fulfillment(of: [rejected], timeout: 5)
        await MainActor.run { link.close(); peers.inbound?.cancel() }
    }
}

private final class Connections {
    var inbound: NWConnection?
}
