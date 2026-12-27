import AppKit
import Network
import AVFoundation
import CoreMediaIO

/// Local, visual-free media check. Only a temporary desktop is sent to loopback.
/// Camera output is exercised with generated frames only when the sink is idle.
@main
@MainActor
struct Loopback {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await check() }
        app.run()
    }

    static func check() async {
        let test = DuplexTest()
        do {
            try await test.run()
            print("PASS")
            exit(0)
        } catch {
            test.stop()
            print("FAIL", error.localizedDescription)
            exit(1)
        }
    }
}

@MainActor
final class DuplexTest {
    let capture = DesktopFeed()
    let phoneView = VideoSurface()
    let macView = VideoSurface()
    var subscriber: Process?
    var output: CameraSink?
    var listener: NWListener?
    var phone: Link?
    var mac: Link?
    var error: Feedback?
    var desktop: CGDirectDisplayID?
    var window: NSWindow?
    var sender: VideoEncoder?
    var sent = 0, camera = 0, published = 0, audio = 0, screen = 0
    var high = false, low = false
    var wireReady = false

    func connect() throws {
        let code = String(Int.random(in: 10_000_000...99_999_999))
        let params = Transport.wifi.parameters(code: code)
        params.requiredInterfaceType = .loopback
        let server = try NWListener(using: params, on: .any)
        listener = server
        server.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async {
                guard let self else { return }
                let link = Link(connection)
                self.phone = link
                link.onClose = { [weak self] why in if !why.isEmpty { self?.error = Feedback(why) } }
                link.onVideo = { [weak self] in self?.phoneView.show($0) }
                link.onReady = { [weak link] in link?.send(.hello(version: 3, panel: Panel(width: 2796, height: 1290), capabilities: DisplayCapabilities(refresh: 120, hevc: true), key: nil, directAccess: false)) }
                link.start()
            }
        }
        server.stateUpdateHandler = { [weak self, weak server] state in
            DispatchQueue.main.async {
                guard let self else { return }
                switch state {
                case .failed(let failure): self.error = Feedback(failure.localizedDescription)
                case .ready:
                    guard let port = server?.port else { return }
                    let client = NWConnection(host: .ipv4(.loopback), port: port, using: Transport.wifi.parameters(code: code))
                    let link = Link(client)
                    self.mac = link
                    link.onMessage = { [weak self] message in
                        if case .hello(3, let panel, _, _, _) = message, panel.valid { self?.wireReady = true }
                    }
                    link.onVideo = { [weak self] in self?.macView.show($0) }
                    link.onAudio = { [weak self] samples in
                        guard samples.count == 960, samples.first == 42 else { self?.error = Feedback("PCM mismatch"); return }
                        self?.audio += 1
                    }
                    link.onClose = { [weak self] why in if !why.isEmpty { self?.error = Feedback(why) } }
                    link.start()
                default: break
                }
            }
        }
        server.start(queue: .main)
    }

    func stop() {
        window?.orderOut(nil)
        window = nil
        capture.stop()
        output = nil
        sender = nil
        listener?.cancel()
        phone?.close()
        mac?.close()
    }

    func run() async throws {
        try connect()
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if let error { throw error }
            if wireReady { break }
        }
        guard wireReady, let mac, let phone else { throw Feedback("TLS handshake timeout") }
        print("Paired on encrypted loopback")
        if CommandLine.arguments.contains("--camera") {
            guard let pair = CameraSink.devices().first(where: { $0.id == SideLensCamera.uid }) else { throw Feedback("SideLens Camera unavailable") }
            var address = CMIOObjectPropertyAddress(mSelector: UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
            var value: UInt32 = 0, used: UInt32 = 0
            guard CMIOObjectGetPropertyData(pair.device, &address, 0, nil, 4, &used, &value) == 0, value == 0
                else { throw Feedback("Camera in use, skipped") }
            output = try CameraSink(destination: pair)
        }
        let failed: (String) -> Void = { [weak self] reason in
            DispatchQueue.main.async { self?.error = Feedback(reason) }
        }
        capture.onFailure = failed
        capture.onStart = { [weak self] size, id, hiDPI in
            self?.desktop = id
            print("Extended", size.width, size.height, "points", CGDisplayBounds(id).width, CGDisplayBounds(id).height, "hiDPI", hiDPI)
        }
        phoneView.onError = failed
        macView.onError = failed
        phoneView.onFrame = { [weak self] pixel in
            guard let self else { return }
            self.screen += 1
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            let index = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0) * (CVPixelBufferGetHeight(pixel)/2) + CVPixelBufferGetWidth(pixel)/2
            let y = CVPixelBufferGetBaseAddressOfPlane(pixel, 0)!.load(fromByteOffset: index, as: UInt8.self)
            self.high = self.high || y > 210
            self.low = self.low || y < 30
        }
        macView.onFrame = { [weak self] pixel in
            guard let self else { return }
            self.camera += 1
            do { if try self.output?.publish(pixel) == true { self.published += 1 } }
            catch { failed(error.localizedDescription) }
        }
        sender = VideoEncoder(fps: 30, bitrate: 4_000_000, frames: phone.frames, emit: phone.sendVideo, failure: failed)
        guard CGPreflightScreenCaptureAccess() else { throw Feedback("Screen capture permission missing") }
        capture.start(DesktopOptions(), panel: Panel(width: 2796, height: 1290), link: mac)
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(60))
            if let error { throw error }
            if desktop != nil { break }
        }
        guard let desktop, let display = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == desktop
        }) else { throw Feedback("Desktop unavailable") }
        let frame = NSRect(x: display.frame.midX - 200, y: display.frame.midY - 150, width: 400, height: 300)
        let swatch = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window = swatch
        swatch.isReleasedWhenClosed = false
        swatch.orderFrontRegardless()
        if let output {
            let consumer = Process()
            consumer.arguments = [output.destination.id]
            consumer.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("camera-reader")
            try consumer.run()
            subscriber = consumer
        }
        let testFrame = try Self.pattern()
        for i in 0..<180 {
            if let error { throw error }
            if i % 6 == 0 { swatch.backgroundColor = (i / 6).isMultiple(of: 2) ? .white : .black }
            if i.isMultiple(of: 3), sender!.encode(testFrame, time: CMClockGetTime(CMClockGetHostTimeClock())) { sent += 1 }
            phone.sendSound(Data(repeating: 42, count: 960))
            try await Task.sleep(for: .milliseconds(11))
        }
        try await Task.sleep(for: .milliseconds(300))
        if let error { throw error }
        let hasSink = output != nil
        if let subscriber {
            subscriber.waitUntilExit()
            if subscriber.terminationStatus != 0 { throw Feedback("AVFoundation consumer did not match the camera pattern") }
        }
        self.desktop = nil
        capture.start(DesktopOptions(), panel: Panel(width: 1290, height: 2796), link: mac)
        for _ in 0..<90 where self.desktop == nil {
            try await Task.sleep(for: .milliseconds(50))
            if let error { throw error }
        }
        guard self.desktop == desktop, CGDisplayBounds(desktop).height > CGDisplayBounds(desktop).width else {
            throw Feedback("Rotation replaced the virtual screen or failed to resize it")
        }
        stop()
        for _ in 0..<60 where Self.online(desktop) {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Desktop frames \(screen), bright \(high), dark \(low); camera \(camera)/\(sent), sink \(published); audio \(audio)/180; virtual removed \(!Self.online(desktop))")
        guard high, low, camera == sent, sent >= 48, audio == 180, (!hasSink || published >= 48),
              !Self.online(desktop) else { throw Feedback("Media or cleanup check failed") }
    }

    static func online(_ display: CGDirectDisplayID) -> Bool {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        return CGGetOnlineDisplayList(count, &ids, &count) == .success && ids.contains(display)
    }

    static func pattern() throws -> CVPixelBuffer {
        var image: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &image) == noErr, let image
        else { throw Feedback("Cannot allocate test pattern") }
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        for p in 0...1 {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(image, p)
            let base = CVPixelBufferGetBaseAddressOfPlane(image, p)!
            for row in 0..<CVPixelBufferGetHeightOfPlane(image, p) {
                memset(base.advanced(by: stride * row), p == 0 ? Int32(30 + row / 4) : 128, stride)
            }
        }
        return image
    }
}
