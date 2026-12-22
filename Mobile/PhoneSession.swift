import SwiftUI
import Network
import AVFoundation
import VideoToolbox

@MainActor
final class PhoneSession: ObservableObject {
    @Published var transport = Transport.usb {
        didSet { if oldValue != transport { listen() } }
    }
    @Published private(set) var code = ""
    @Published private(set) var waiting = false
    @Published private(set) var connected = false
    @Published private(set) var hasDesktop = false
    @Published private(set) var screenOn = false
    @Published private(set) var title = ""
    @Published private(set) var camera = false
    @Published private(set) var mic = false
    @Published private(set) var front = true
    @Published private(set) var level: Double = 0
    @Published private(set) var pending: Sensor?
    @Published var confirm: Sensor?
    @Published var error = ""
    @Published var zoom: CGFloat = 1 { didSet { applyLens() } }
    @Published var locked = false { didSet { applyLens() } }
    @Published var exposure: Float = 0 { didSet { applyLens() } }
    let monitor = VideoSurface()
    let preview = VideoSurface()
    private let cameraSession = PhoneCapture()
    private var listener: NWListener?
    private var activeLink: Link?
    private var size: Panel?
    private var rotation: Task<Void, Never>?
    private var foreground = false
    private var isPairing = false
    private var reporting: Task<Void, Never>?
    private var stats = PlaybackStats()
    private var capabilities: DisplayCapabilities {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        let maximum = screen?.maximumFramesPerSecond ?? 60
        let rate = ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : min(120, maximum)
        return DisplayCapabilities(refresh: rate, hevc: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC))
    }

    func powerChanged() {
        if connected { activeLink?.send(.capabilities(capabilities)) }
    }

    init() {
        monitor.onPresented = { [weak self] in
            DispatchQueue.main.async { self?.stats.presented += 1 }
        }
        monitor.onFrame = { [weak self] _ in
            if self?.hasDesktop == false { self?.hasDesktop = true }
        }
        monitor.onError = { [weak self] message in self?.error = message }
        cameraSession.onState = { [weak self] camera, mic, front in
            DispatchQueue.main.async {
                guard let self, self.connected else { return }
                self.pending = nil
                let changedLens = self.front != front
                self.camera = camera
                self.mic = mic
                self.front = front
                if !camera { self.preview.flush() }
                if !mic { self.level = 0 }
                if changedLens || !camera { self.resetLens() }
                self.report()
            }
        }
        cameraSession.onImage = { [weak self] frame in
            DispatchQueue.main.async {
                guard let self, self.camera else { return }
                self.preview.present(frame)
            }
        }
        cameraSession.onLevel = { [weak self] value in
            DispatchQueue.main.async { if self?.mic == true { self?.level = value } }
        }
        cameraSession.onError = { [weak self] message in
            DispatchQueue.main.async {
                self?.pending = nil
                self?.error = message
                self?.activeLink?.send(.notice(message))
            }
        }
    }

    func activate() {
        foreground = true
        if listener == nil && activeLink == nil { listen() }
    }

    func suspend() {
        foreground = false
        stopListener()
        if let activeLink { activeLink.close() } else { reset() }
    }

    func updateSize(_ pixels: CGSize) {
        let panel = Panel(width: Int(pixels.width.rounded()), height: Int(pixels.height.rounded()))
        guard panel.valid, panel != size else { return }
        size = panel
        rotation?.cancel()
        if connected {
            rotation = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                if !Task.isCancelled { self?.activeLink?.send(.resize(panel)) }
            }
        }
    }

    private func stopListener() {
        listener?.cancel()
        listener = nil
        waiting = false
    }

    func listen() {
        guard foreground, !connected else { return }
        stopListener()
        if let activeLink { activeLink.close(); return }
        error = ""
        code = transport == .wifi ? String(Int.random(in: 10_000_000...99_999_999)) : ""
        do {
            let params = transport.parameters(code: code)
            let port = transport == .usb ? NWEndpoint.Port(rawValue: Transport.usbPort)! : .any
            let server = try NWListener(using: params, on: port)
            listener = server
            if transport == .wifi {
                server.service = NWListener.Service(name: "映伴 · " + UIDevice.current.model, type: Transport.service)
            }
            server.stateUpdateHandler = { [weak self, weak server] state in
                DispatchQueue.main.async {
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready: self.waiting = true
                    case .failed(let fault), .waiting(let fault):
                        self.waiting = false
                        self.error = "无法等待连接 · " + fault.localizedDescription
                    default: break
                    }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] incoming in
                DispatchQueue.main.async {
                    guard let self, let server, self.listener === server, self.activeLink == nil,
                          self.transport == .wifi ? LANTransport.accepts(peer: incoming.endpoint) : Transport.isWiredPeer(incoming.endpoint) else {
                        incoming.cancel()
                        return
                    }
                    self.accept(incoming)
                }
            }
            server.start(queue: .main)
        } catch { self.error = "开启连接失败 · \(error.localizedDescription)" }
    }

    private func accept(_ connection: NWConnection) {
        let link = Link(connection)
        activeLink = link
        isPairing = true
        link.onReady = { [weak self, weak link] in
            guard let self, let link, let size else { link?.close("请等待屏幕就绪后重试"); return }
            stopListener()
            isPairing = false
            connected = true
            error = ""
            UIApplication.shared.isIdleTimerDisabled = true
            link.send(.hello(version: 2, panel: size, capabilities: capabilities))
        }
        link.onVideo = { [weak self] data in
            guard let self, screenOn else { return }
            stats.receive()
            monitor.show(data)
        }
        link.onMessage = { [weak self] in self?.handle($0) }
        link.onClose = { [weak self] reason in
            guard let self else { return }
            let pairing = isPairing
            reset()
            if foreground {
                listen()
                if !reason.isEmpty { error = pairing ? "配对失败，请使用新的配对码" : reason }
            }
        }
        link.start()
    }

    private func reset() {
        activeLink = nil
        isPairing = false
        connected = false
        confirm = nil
        pending = nil
        cameraSession.stop()
        camera = false
        mic = false
        level = 0
        rotation?.cancel()
        resetLens()
        preview.flush()
        clearDesktop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func disconnect() { activeLink?.close() }

    private func startReporting() {
        reporting?.cancel()
        stats = PlaybackStats()
        reporting = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, let activeLink else { return }
                activeLink.send(.playback(stats.report()))
            }
        }
    }

    private func clearDesktop() {
        reporting?.cancel()
        reporting = nil
        screenOn = false
        title = ""
        hasDesktop = false
        monitor.flush()
    }

    private func handle(_ event: Message) {
        switch event {
        case .display(let enabled, let name):
            if enabled { screenOn = true; title = name; startReporting() }
            else { clearDesktop() }
        case .requestSensor(let sensor, let enabled):
            guard pending == nil && confirm == nil else { activeLink?.send(.notice("请先处理手机上的请求")); return }
            if isOn(sensor) == enabled { report() }
            else if enabled { confirm = sensor }
            else { toggle(sensor) }
        case .flip:
            if camera { flip() }
        case .notice(let message): error = message
        default: activeLink?.close("收到不支持的操作，请更新两端应用")
        }
    }

    private func report() { activeLink?.send(.sensors(camera: camera, mic: mic, front: front)) }

    func isOn(_ sensor: Sensor) -> Bool { sensor == .mic ? mic : camera }
    func requestDisplay() { activeLink?.send(.requestDisplay(!screenOn)) }
    func decline() { confirm = nil; report() }

    func toggle(_ sensor: Sensor) {
        guard let link = activeLink, connected, pending == nil else { return }
        confirm = nil
        pending = sensor
        error = ""
        if isOn(sensor) {
            cameraSession.set(sensor, enabled: false, link: link)
            return
        }
        Task { [weak self, weak link] in
            let allowed = await AVCaptureDevice.requestAccess(for: sensor == .camera ? .video : .audio)
            guard let self, let link, self.activeLink === link, self.connected else { return }
            if allowed {
                cameraSession.set(sensor, enabled: true, link: link)
            } else {
                pending = nil
                error = "请在「设置 → 映伴」允许使用" + sensor.rawValue
                link.send(.notice("请检查 iPhone 的" + sensor.rawValue + "权限"))
                report()
            }
        }
    }

    func flip() { if camera { cameraSession.flip() } }

    func resetLens() {
        zoom = 1
        exposure = 0
        locked = false
    }

    private func applyLens() {
        if camera { cameraSession.adjust(zoom: zoom, locked: locked, exposure: exposure) }
    }
}

private struct PlaybackStats {
    private var start = ProcessInfo.processInfo.systemUptime
    private var previous: TimeInterval?
    private var frames = 0
    private var intervals: [Double] = []
    var presented = 0

    mutating func receive() {
        let now = ProcessInfo.processInfo.systemUptime
        if let previous { intervals.append((now - previous) * 1000) }
        previous = now
        frames += 1
    }

    mutating func report() -> PlaybackReport {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - start
        intervals.sort()
        let p95 = intervals.isEmpty ? 0 : intervals[Int(ceil(Double(intervals.count) * 0.95)) - 1]
        let report = PlaybackReport(received: Double(frames) / elapsed, displayed: Double(presented) / elapsed,
                                    p95: p95, stalls: intervals.filter { $0 > 50 }.count,
                                    elapsed: elapsed, frames: frames, presented: presented)
        frames = 0
        presented = 0
        intervals.removeAll(keepingCapacity: true)
        start = now
        return report
    }
}
