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
    @Published private(set) var micRoute: MicrophoneRoute = .stream
    @Published private(set) var pictureActive = false
    @Published private(set) var picturePreparing = false
    @Published private(set) var front = true
    @Published private(set) var level: Double = 0
    @Published private(set) var pending: Sensor?
    @Published var confirm: Sensor?
    @Published var error = ""
    @Published private(set) var lens = LensSettings()
    @Published private(set) var pairings = Pairings()
    @Published private(set) var currentMac: UUID?
    var directAccess: Bool { currentMac.flatMap(pairings.device)?.directAccess == true }
    let monitor = VideoSurface()
    let preview = VideoSurface()
    private let cameraSession = PhoneCapture()
    private let picture = StreamPicture()
    private var usbAudio = false
    private var layout = FloatingLayout(cameraPrimary: false, showInset: true, top: true, trailing: true, fillCamera: true)
    private var listener: NWListener?
    private var activeLink: Link?
    private var size: Panel?
    private var rotation: Task<Void, Never>?
    private var foreground = false
    private var challenge: UUID?
    private var reporting: Task<Void, Never>?
    private var stats = PlaybackStats()
    private var capabilities: DisplayCapabilities {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        let maximum = screen?.maximumFramesPerSecond ?? 60
        let rate = ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : min(120, maximum)
        return DisplayCapabilities(refresh: rate, hevc: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
                                   supportsUSBMicrophone: transport == .usb,
                                   hevc444: VideoDecoder.supportsHardwareHEVC444)
    }

    func powerChanged() {
        if connected { activeLink?.send(.capabilities(capabilities)) }
    }

    init() {
        monitor.onPresented = { [weak self] in
            DispatchQueue.main.async { self?.stats.presented += 1 }
        }
        monitor.onFrame = { [weak self] frame in
            guard let self else { return }
            if !hasDesktop { hasDesktop = true; updatePicture() }
            if picture.desktopFrame(frame) && pictureActive { stats.submitted += 1 }
        }
        preview.onFrame = { [weak self] frame in
            guard let self else { return }
            if picture.needsCameraPreview { updatePicture() }
            picture.cameraFrame(frame)
        }
        monitor.onError = { [weak self] message in self?.error = message }
        picture.onStart = { [weak self] in
            guard let self else { return }
            picturePreparing = false
            pictureActive = true
            stats = PlaybackStats()
        }
        picture.onHomeUnavailable = { [weak self] in
            self?.error = String(localized: "画中画已启动，请上滑返回主屏幕")
        }
        picture.onStop = { [weak self] returning, failure in
            guard let self else { return }
            picturePreparing = false
            pictureActive = false
            stats = PlaybackStats()
            if !foreground && !returning {
                disconnect()
            } else {
                cameraSession.setPictureAudio(false)
            }
            if let failure { error = failure }
        }
        cameraSession.onState = { [weak self] camera, mic, front, usb in
            DispatchQueue.main.async {
                guard let self, self.connected else { return }
                self.pending = nil
                let changedLens = camera && (!self.camera || self.front != front)
                self.camera = camera
                self.mic = mic
                self.usbAudio = usb
                self.front = front
                if !camera {
                    self.preview.flush()
                    self.lens = LensSettings(mirrored: self.lens.mirrored)
                }
                if !mic { self.level = 0 }
                if changedLens { self.resetLens(keepingMirror: true) }
                self.updatePicture()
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
            DispatchQueue.main.async {
                guard let self, self.mic else { return }
                self.level = value
                if self.usbAudio { self.activeLink?.send(.microphoneLevel(value)) }
            }
        }
        cameraSession.onLens = { [weak self] requested, applied in
            DispatchQueue.main.async {
                guard let self, self.camera, requested == self.lens else { return }
                self.lens = applied
                self.activeLink?.send(.lens(applied))
            }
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
        let returningFromBackground = !foreground && pictureActive
        foreground = true
        monitor.inline = true
        preview.inline = true
        if returningFromBackground { picture.resumeInline() }
        if listener == nil && activeLink == nil { listen() }
    }

    func suspend() {
        foreground = false
        monitor.inline = false
        preview.inline = false
        stopListener()
        if connected && (pictureActive || picturePreparing) {
            if confirm != nil { decline() }
            return
        }
        if let activeLink { activeLink.close() } else { reset() }
    }

    func togglePicture(_ layout: FloatingLayout) {
        guard !picturePreparing else { return }
        if pictureActive { picture.stop(); return }
        guard foreground, connected, let link = activeLink else { return }
        self.layout = layout
        picturePreparing = true
        error = ""
        cameraSession.setPictureAudio(true) { [weak self, weak link] failure in
            DispatchQueue.main.async {
                guard let self, let link, self.activeLink === link, self.picturePreparing else { return }
                if let failure {
                    self.picturePreparing = false
                    self.error = failure
                    if !self.foreground { self.disconnect() }
                    return
                }
                self.picture.start(desktop: self.monitor, preview: self.preview, layout: self.layout,
                                   microphone: self.mic, allowCapture: self.directAccess)
                if self.camera && !self.cameraSession.supportsMultitaskingCamera {
                    self.error = String(localized: "这台 iPhone 暂不支持画中画相机，切到其他应用时相机可能暂停")
                }
            }
        }
    }

    func changeLayout(_ layout: FloatingLayout) {
        self.layout = layout
        updatePicture()
    }

    private func updatePicture() {
        picture.update(desktop: monitor, preview: preview, microphone: mic, layout: layout)
    }

    func updateSize(_ pixels: CGSize) {
        let panel = Panel(width: Int(pixels.width.rounded()), height: Int(pixels.height.rounded()))
        guard foreground || size == nil, panel.valid, panel != size else { return }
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
            pairings = try Pairings.load()
            let params = transport.parameters(code: code, pairings: pairings.devices)
            let port = transport == .usb ? NWEndpoint.Port(rawValue: Transport.usbPort)! : .any
            let server = try NWListener(using: params, on: port)
            listener = server
            if transport == .wifi {
                let record = NWTXTRecord(["phone": pairings.identity.uuidString])
                server.service = NWListener.Service(name: String(localized: "映伴 \(UIDevice.current.model)"),
                                                    type: Transport.service, txtRecord: record)
            }
            server.stateUpdateHandler = { [weak self, weak server] state in
                DispatchQueue.main.async {
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready: self.waiting = true
                    case .failed(let fault), .waiting(let fault):
                        self.waiting = false
                        self.error = String(localized: "无法等待连接，\(fault.localizedDescription)")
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
        } catch { self.error = String(localized: "开启连接失败，\(error.localizedDescription)") }
    }

    private func accept(_ connection: NWConnection) {
        let link = Link(connection)
        activeLink = link
        link.onReady = { [weak self, weak link] in
            guard let self, let link else { return }
            stopListener()
            let nonce = UUID()
            challenge = nonce
            link.send(.challenge(phone: pairings.identity, nonce: nonce))
        }
        link.onVideo = { [weak self] data in
            guard let self, screenOn else { return }
            stats.receive()
            monitor.show(data)
        }
        link.onMessage = { [weak self] in self?.handle($0) }
        link.onClose = { [weak self] reason in
            guard let self else { return }
            let pairing = !connected && challenge == nil && transport == .wifi
            reset()
            if foreground {
                listen()
                if !reason.isEmpty { error = pairing ? String(localized: "配对失败，请使用新的配对码") : reason }
            }
        }
        link.start()
    }

    private func identify(_ event: Message) {
        guard let link = activeLink, let nonce = challenge, let size,
              case .identify(let id, let name, let proof) = event else {
            activeLink?.close(String(localized: "请更新两端的映伴后重试"))
            return
        }
        do {
            let peer = try pairings.authenticate(id: id, name: name, proof: proof, nonce: nonce)
            let first = pairings.device(id) == nil
            if first { try pairings.remember(peer) }
            challenge = nil
            currentMac = id
            connected = true
            error = ""
            UIApplication.shared.isIdleTimerDisabled = true
            link.send(.hello(version: 3, panel: size, capabilities: capabilities,
                             key: first ? peer.key : nil, directAccess: peer.directAccess))
        } catch {
            link.close(error.localizedDescription)
        }
    }

    func setDirectAccess(_ allowed: Bool, for id: UUID) {
        guard var peer = pairings.device(id) else { return }
        peer.directAccess = allowed
        do {
            try pairings.remember(peer)
            if id == currentMac { activeLink?.send(.directAccess(allowed)) }
        } catch { self.error = error.localizedDescription }
    }

    func forget(_ id: UUID) {
        do {
            try pairings.forget(id)
            if id == currentMac { disconnect() }
            else if !connected { listen() }
        } catch { self.error = error.localizedDescription }
    }

    private func reset() {
        activeLink = nil
        challenge = nil
        currentMac = nil
        connected = false
        confirm = nil
        pending = nil
        picture.reset()
        pictureActive = false
        picturePreparing = false
        cameraSession.stop()
        camera = false
        mic = false
        usbAudio = false
        micRoute = .stream
        level = 0
        rotation?.cancel()
        lens = LensSettings()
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
                activeLink.send(.playback(stats.report(floating: pictureActive)))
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
        updatePicture()
    }

    private func handle(_ event: Message) {
        guard connected else { identify(event); return }
        switch event {
        case .display(let enabled, let name):
            if enabled {
                screenOn = true
                title = name == "扩展" ? String(localized: "扩展") : String(localized: "镜像")
                startReporting()
            }
            else { clearDesktop() }
        case .requestSensor(let sensor, let enabled):
            guard pending == nil && confirm == nil else { activeLink?.send(.notice(String(localized: "请先处理手机上的请求"))); return }
            if isOn(sensor) == enabled { report() }
            else if !enabled { toggle(sensor) }
            else if !canStart(sensor) { activeLink?.send(.notice(String(localized: "请先回到 iPhone 上的映伴，再开启采集"))) }
            else if directAccess { toggle(sensor) }
            else { confirm = sensor }
        case .lens(let next) where next.valid:
            if camera {
                setLens(next)
            } else {
                lens.mirrored = next.mirrored
                cameraSession.setMirrored(next.mirrored)
            }
        case .microphoneRate(let rate) where transport == .usb && (8000...192000).contains(rate):
            cameraSession.setUSBRate(rate)
        case .microphoneGain(let gain, let limiter) where transport == .usb && Sound.gainRange.contains(gain):
            cameraSession.setUSBGain(gain, limiter: limiter)
        case .microphoneRoute(let next) where transport == .usb:
            if micRoute != next {
                if confirm == .mic { decline() }
                if next != .usb { cameraSession.setUSBRate(nil) }
                micRoute = next
                if mic { toggle(.mic) }
            }
        case .flip:
            if camera { flip() }
        case .notice(let message): error = message
        default: activeLink?.close(String(localized: "收到不支持的操作，请更新两端应用"))
        }
    }

    private func report() {
        activeLink?.send(.sensors(camera: camera, mic: mic, front: front, usbAudio: usbAudio ? true : nil))
    }

    func isOn(_ sensor: Sensor) -> Bool { sensor == .mic ? mic : camera }
    func requestDisplay() { activeLink?.send(.requestDisplay(!screenOn)) }
    func decline() { confirm = nil; report() }

    private func canStart(_ sensor: Sensor) -> Bool {
        if foreground { return true }
        return directAccess && pictureActive && picture.supportsCapture &&
            (sensor == .mic || cameraSession.supportsMultitaskingCamera) &&
            AVCaptureDevice.authorizationStatus(for: sensor == .camera ? .video : .audio) == .authorized
    }

    func toggle(_ sensor: Sensor) {
        guard let link = activeLink, connected, pending == nil else { return }
        confirm = nil
        pending = sensor
        error = ""
        if isOn(sensor) {
            cameraSession.set(sensor, enabled: false, link: link)
            return
        }
        let route = micRoute
        if sensor == .mic && route == .usbUnavailable {
            pending = nil
            error = String(localized: "请在 Mac 的「音频 MIDI 设置」启用 iPhone，再连接映伴")
            link.send(.notice(error))
            report()
            return
        }
        Task { [weak self, weak link] in
            let allowed = await AVCaptureDevice.requestAccess(for: sensor == .camera ? .video : .audio)
            guard let self, let link, self.activeLink === link, self.connected else { return }
            if !canStart(sensor) || (sensor == .mic && route != micRoute) {
                pending = nil
                report()
            } else if allowed {
                cameraSession.set(sensor, enabled: true, link: link, usb: sensor == .mic && route == .usb)
            } else {
                pending = nil
                error = sensor == .camera
                    ? String(localized: "请在「设置 → 映伴」允许使用相机")
                    : String(localized: "请在「设置 → 映伴」允许使用麦克风")
                link.send(.notice(sensor == .camera
                    ? String(localized: "请检查 iPhone 的相机权限") : String(localized: "请检查 iPhone 的麦克风权限")))
                report()
            }
        }
    }

    func flip() { if camera { cameraSession.flip() } }

    func resetLens(keepingMirror: Bool = false) {
        setLens(LensSettings(mirrored: keepingMirror ? lens.mirrored : false))
    }

    func setLens(_ next: LensSettings) {
        guard camera else { return }
        lens = next
        cameraSession.adjust(next)
    }
}

private struct PlaybackStats {
    private var start = ProcessInfo.processInfo.systemUptime
    private var previous: TimeInterval?
    private var frames = 0
    private var intervals: [Double] = []
    var presented = 0
    var submitted = 0

    mutating func receive() {
        let now = ProcessInfo.processInfo.systemUptime
        if let previous { intervals.append((now - previous) * 1000) }
        previous = now
        frames += 1
    }

    mutating func report(floating: Bool) -> PlaybackReport {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - start
        intervals.sort()
        let p95 = intervals.isEmpty ? 0 : intervals[Int(ceil(Double(intervals.count) * 0.95)) - 1]
        let report = PlaybackReport(received: Double(frames) / elapsed, displayed: Double(presented) / elapsed,
                                    p95: p95, stalls: intervals.filter { $0 > 50 }.count,
                                    elapsed: elapsed, frames: frames, presented: presented, pipFrames: floating ? submitted : nil)
        frames = 0
        presented = 0
        submitted = 0
        intervals.removeAll(keepingCapacity: true)
        start = now
        return report
    }
}
