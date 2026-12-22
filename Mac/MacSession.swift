import AppKit
import Network
import OSLog
import SwiftUI

// Frequent meter and video statistics updates belong to their own views.
// Publishing them on the app model redraws the menu bar item on every tick.
@MainActor
final class MicrophoneMeter: ObservableObject {
    @Published var level = 0.0
}

@MainActor
final class PlaybackMeter: ObservableObject {
    @Published var latest: PlaybackReport?
}

@MainActor
final class MacSession: ObservableObject {
    struct Device: Identifiable, Equatable {
        let id: String
        let title: String
        let target: Target
        enum Target: Equatable { case wired(Int), nearby(NWEndpoint) }
    }

    @Published var transport: Transport = .usb {
        didSet { if transport != oldValue { refreshDiscovery() } }
    }
    @Published var code = ""
    @Published var selected = ""
    @Published private(set) var devices: [Device] = []
    @Published private(set) var busy = false
    @Published private(set) var connected = false
    @Published private(set) var peer = ""
    @Published private(set) var panel: Panel?
    @Published private(set) var screenOn = false
    @Published private(set) var desktopInfo = ""
    @Published private(set) var codec = ""
    let playback = PlaybackMeter()
    @Published private(set) var capabilities = DisplayCapabilities(refresh: 60, hevc: false)
    let wireless = WirelessSmoothMode()
    private let log = Logger(subsystem: "local.sidelens.mac", category: "display")
    @Published private(set) var camera = false
    @Published private(set) var microphone = false
    @Published private(set) var front = true
    @Published private(set) var requested: Sensor?
    @Published private(set) var cameras = [CameraSink.Device]()
    @Published private(set) var microphones = [MicrophoneOutput.Device]()
    @Published private(set) var usbAudioAvailable = false
    @Published private(set) var cameraID = UserDefaults.standard.string(forKey: "cameraOutputUID") ?? SideLensCamera.uid
    @Published private(set) var microphoneID = UserDefaults.standard.string(forKey: "microphoneOutputUID") ?? MicrophoneOutput.uid
    @Published private(set) var cameraLive = false
    @Published private(set) var micLive = false
    let micMeter = MicrophoneMeter()
    @Published private(set) var permission = false
    @Published var message = ""
    @Published var gain: Float = 1
    @Published var settings = DesktopOptions() {
        didSet {
            guard settings != oldValue, screenOn else { return }
            startScreen()
        }
    }
    let preview = VideoSurface()
    private let display = DesktopFeed()
    private var monitor: DeviceMonitor?
    private var cameraSink: CameraSink?
    private var micOutput: MicrophoneOutput?
    private var sentRoute: MicrophoneRoute?
    private var discover: Task<Void, Never>?
    private var browser: NWBrowser?
    private var dial: Task<Void, Never>?
    private var link: Link?
    private var pendingRequest: Task<Void, Never>?
    private var lastMeter: TimeInterval = 0
    private static let confirmationTimeout = "iPhone 暂未响应，请在手机上确认"

    var chosen: Device? { devices.first { $0.id == selected } }
    var canConnect: Bool { chosen != nil && !busy && (transport == .usb || code.count == 8) }
    var displays: [(id: CGDirectDisplayID, name: String)] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  id != display.virtualID else { return nil }
            return (id, screen.localizedName)
        }
    }

    init() {
        display.onStart = { [weak self] size, _ in
            guard let self else { return }
            desktopInfo = "\(size.width) × \(size.height)"
            if transport == .wifi { wireless.setStreaming(true, for: self) }
        }
        display.onCodec = { [weak self] in self?.codec = $0 }
        display.onFailure = { [weak self] text in
            self?.stopScreen()
            self?.message = text
        }
        preview.onFrame = { [weak self] frame in
            guard let self, let cameraSink else { return }
            do {
                if try cameraSink.publish(frame), !cameraLive { cameraLive = true }
            } catch {
                self.cameraSink = nil
                cameraLive = false
                message = error.localizedDescription
            }
        }
        preview.onError = { [weak self] in self?.message = $0 }
        refreshDevices()
        monitor = DeviceMonitor { [weak self] in self?.refreshOutputs() }
        refreshDiscovery()
    }

    func refreshDevices() {
        wireless.refresh()
        permission = CGPreflightScreenCaptureAccess()
        refreshOutputs()
    }

    var cameraDestination: CameraSink.Device? { cameras.first { $0.id == cameraID } }
    var micDestination: MicrophoneOutput.Device? { microphones.first { $0.id == microphoneID } }
    var usesUSBMicrophone: Bool { microphoneID == MicrophoneOutput.usbRouteID }
    var canUseUSBMicrophone: Bool {
        connected && transport == .usb && capabilities.supportsUSBMicrophone == true && usbAudioAvailable
    }
    var usbAudioHelp: String {
        if transport != .usb { return "请用数据线并在两端选择 USB" }
        if connected && capabilities.supportsUSBMicrophone != true { return "请更新 iPhone 上的映伴" }
        if !usbAudioAvailable { return "请在「音频 MIDI 设置」启用 iPhone，再连接映伴" }
        return "在应用的麦克风列表选择 iPhone（USB）"
    }

    var cameraName: String {
        cameraDestination?.name ?? (cameraID == SideLensCamera.uid ? SideLensCamera.name : "所选摄像头")
    }

    var microphoneName: String {
        if usesUSBMicrophone { return "iPhone · USB 直连" }
        return micDestination?.name ?? (microphoneID == MicrophoneOutput.uid ? MicrophoneOutput.name : "所选麦克风")
    }

    func selectCamera(_ uid: String) {
        cameraID = uid
        UserDefaults.standard.set(uid, forKey: "cameraOutputUID")
        message = ""
        refreshOutputs()
    }

    func selectMicrophone(_ uid: String) {
        guard uid != microphoneID else { return }
        if (microphone || requested == .mic) && (usesUSBMicrophone || uid == MicrophoneOutput.usbRouteID) {
            message = "切换 USB 直连前，请先关闭麦克风"
            return
        }
        microphoneID = uid
        UserDefaults.standard.set(uid, forKey: "microphoneOutputUID")
        message = ""
        refreshOutputs()
    }

    func openAudioSetup() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.audio.AudioMIDISetup"),
              NSWorkspace.shared.open(url) else {
            message = "请在「应用程序 → 实用工具」打开「音频 MIDI 设置」"
            return
        }
        message = "在音频设备列表里启用 iPhone，确认默认输入后重连映伴。手机播放的其他声音也可能传给 Mac。"
    }

    private func syncMicrophoneRoute() {
        guard connected, capabilities.supportsUSBMicrophone == true else { return }
        let route: MicrophoneRoute = usesUSBMicrophone ? (canUseUSBMicrophone ? .usb : .usbUnavailable) : .stream
        guard sentRoute != route else { return }
        sentRoute = route
        link?.send(.microphoneRoute(route))
        if route == .usbUnavailable && microphone {
            micLive = false
            message = "USB 音频已断开，请重新启用 iPhone 输入"
        }
    }

    func openCameraManager() {
        let url = URL(fileURLWithPath: "/Applications/SideLens Camera.app")
        guard Bundle(url: url)?.bundleIdentifier == "local.sidelens.camera" else {
            message = "请先将 SideLens Camera.app 放入「应用程序」，再启用相机扩展"
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.message = error.localizedDescription } }
        }
    }

    private func refreshOutputs() {
        let video = CameraSink.devices()
        let audio = MicrophoneOutput.devices()
        let usb = MicrophoneOutput.hasUSBPhoneInput()
        if usbAudioAvailable != usb { usbAudioAvailable = usb }
        syncMicrophoneRoute()
        if cameras != video { cameras = video }
        if microphones != audio { microphones = audio }
        // A missing destination must never redirect a live feed to a different device.
        if cameraSink?.destination != cameraDestination {
            cameraSink = nil
            cameraLive = false
            if camera, let target = cameraDestination {
                do { cameraSink = try CameraSink(destination: target) }
                catch { message = error.localizedDescription }
            }
        }
        if micOutput?.destination != micDestination {
            micOutput = nil
            micLive = false
            if microphone, let target = micDestination {
                do {
                    micOutput = try MicrophoneOutput(uid: target.id)
                    micLive = true
                } catch { message = error.localizedDescription }
            }
        }
    }

    private func stopDiscovery() {
        discover?.cancel()
        discover = nil
        browser?.cancel()
        browser = nil
    }

    func refreshDiscovery() {
        guard !connected && !busy else { return }
        stopDiscovery()
        devices = []
        selected = ""
        code = ""
        message = ""
        if transport == .usb {
            discover = Task { [weak self] in
                var names: [Int: String] = [:]
                while !Task.isCancelled {
                    do {
                        let wired = try await Usbmux.listDevices(queue: .main)
                        names = names.filter { id, _ in wired.contains { $0.deviceID == id } }
                        for item in wired where names[item.deviceID] == nil {
                            // A locked phone can still be listed before it offers a friendly name.
                            names[item.deviceID] = (try? await Usbmux.deviceName(deviceID: item.deviceID, queue: .main)) ?? "iPhone"
                        }
                        guard !Task.isCancelled else { return }
                        self?.setDevices(wired.map { item in
                            Device(id: String(item.deviceID), title: names[item.deviceID] ?? "iPhone", target: .wired(item.deviceID))
                        })
                    } catch {
                        if !Task.isCancelled { self?.message = error.localizedDescription }
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        } else {
            let parameters = LANTransport.wifiParameters()
            let search = NWBrowser(for: .bonjour(type: Transport.service, domain: nil), using: parameters)
            browser = search
            search.browseResultsChangedHandler = { [weak self, weak search] results, _ in
                DispatchQueue.main.async {
                    guard let self, let search, self.browser === search else { return }
                    self.setDevices(results.compactMap { result in
                        guard let endpoint = LANTransport.endpoint(for: result),
                              case .service(let name, _, _, let scope) = endpoint else { return nil }
                        return Device(id: name + (scope?.name ?? ""), title: name, target: .nearby(endpoint))
                    }.sorted { $0.title < $1.title })
                }
            }
            search.stateUpdateHandler = { [weak self, weak search] state in
                DispatchQueue.main.async {
                    guard let self, let search, self.browser === search else { return }
                    switch state {
                    case .waiting, .failed: self.message = "无法搜索，请检查 Mac 的「本地网络」权限"
                    case .ready: self.message = ""
                    default: break
                    }
                }
            }
            search.start(queue: .main)
        }
    }

    private func setDevices(_ values: [Device]) {
        guard devices != values else { return }
        devices = values
        if chosen == nil { selected = values.first?.id ?? "" }
    }

    func connect() {
        guard let device = chosen, canConnect else { return }
        stopDiscovery()
        busy = true
        message = ""
        peer = device.title
        dial = Task { [weak self] in
            guard let self else { return }
            do {
                let connection: NWConnection
                switch device.target {
                case .wired(let id):
                    connection = try await Usbmux.connect(deviceID: id, port: Transport.usbPort, queue: .main)
                case .nearby(let endpoint):
                    connection = NWConnection(to: endpoint, using: LANTransport.wifiParameters(code: code))
                }
                if Task.isCancelled { connection.cancel(); return }
                attach(connection)
            } catch {
                guard !Task.isCancelled else { return }
                reset(error.localizedDescription)
            }
        }
    }

    private func attach(_ connection: NWConnection) {
        let active = Link(connection)
        link = active
        active.onClose = { [weak self] in self?.reset($0) }
        active.onMessage = { [weak self] in self?.handle($0) }
        active.onVideo = { [weak self] data in
            guard let self, camera else { return }
            preview.show(data)
        }
        active.onAudio = { [weak self] data in
            guard let self, microphone else { return }
            micOutput?.samples.append(data, gain: gain)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastMeter > 0.06 {
                micMeter.level = min(1, Sound.peak(data) * Double(sqrt(gain)))
                lastMeter = now
            }
        }
        active.start(adoptingUSB: transport == .usb)
    }

    func disconnect() {
        if let link { link.close() } else { reset("") }
    }

    private func reset(_ reason: String) {
        dial?.cancel()
        dial = nil
        link = nil
        sentRoute = nil
        connected = false
        busy = false
        panel = nil
        stopScreen()
        updateSensors(camera: false, microphone: false, front: true)
        refreshDiscovery()
        message = reason
    }

    private func handle(_ event: Message) {
        switch event {
        case .hello(let version, let size, let capabilities):
            guard version == 2, size.valid, capabilities.valid, !connected else { link?.close("设备版本或显示尺寸不兼容"); return }
            panel = size
            self.capabilities = capabilities
            busy = false
            connected = true
            code = ""
            refreshOutputs()
            startScreen()
        case .capabilities(let next) where connected && next.valid:
            let changed = settings.constrained(to: capabilities) != settings.constrained(to: next) || capabilities.hevc != next.hevc
            capabilities = next
            if screenOn && changed { startScreen() }
        case .playback(let report) where connected:
            guard screenOn else { return }
            playback.latest = report
            log.info("phone dt=\(report.elapsed, privacy: .public) recv=\(report.frames) shown=\(report.presented) p95ms=\(report.p95, privacy: .public) gaps=\(report.stalls) pip=\(report.pipFrames ?? -1)")
        case .resize(let size) where connected && size.valid:
            guard panel != size else { return }
            panel = size
            if screenOn { startScreen() }
        case .requestDisplay(let enabled) where connected:
            if enabled { startScreen() } else { stopScreen() }
        case .sensors(let useCamera, let useMic, let front, let usb) where connected:
            if useMic && ((usb == true) != usesUSBMicrophone || (usesUSBMicrophone && !canUseUSBMicrophone)) {
                link?.send(.requestSensor(.mic, false))
                updateSensors(camera: useCamera, microphone: false, front: front)
                message = "麦克风路径已变化，请确认输出设备后重新开启"
                return
            }
            updateSensors(camera: useCamera, microphone: useMic, front: front)
            if useMic && usesUSBMicrophone { micLive = true }
        case .notice(let text):
            clearRequest()
            message = text
        default:
            link?.close("设备发送了不支持的操作")
        }
    }

    private func updateSensors(camera: Bool, microphone: Bool, front: Bool) {
        clearRequest()
        if message == Self.confirmationTimeout { message = "" }
        self.front = front
        let needsOutput = (!self.camera && camera) || (!self.microphone && microphone)
        if self.camera && !camera {
            cameraSink = nil
            cameraLive = false
            preview.flush()
        }
        if self.microphone && !microphone {
            micOutput = nil
            micLive = false
            micMeter.level = 0
        }
        self.camera = camera
        self.microphone = microphone
        if needsOutput { refreshOutputs() }
    }

    func request(_ sensor: Sensor, enable: Bool) {
        guard connected, requested == nil else { return }
        if sensor == .mic && enable && usesUSBMicrophone && !canUseUSBMicrophone {
            message = usbAudioHelp
            return
        }
        message = ""
        requested = sensor
        link?.send(.requestSensor(sensor, enable))
        pendingRequest = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled {
                self?.requested = nil
                self?.message = Self.confirmationTimeout
            }
        }
    }

    private func clearRequest() {
        requested = nil
        pendingRequest?.cancel()
        pendingRequest = nil
    }

    func flip() { link?.send(.flip) }

    func startScreen() {
        guard let panel, let link, connected else { return }
        message = ""
        permission = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        guard permission else {
            stopScreen()
            message = "请在「录屏与系统录音」中允许映伴，再打开副屏"
            return
        }
        screenOn = true
        desktopInfo = "正在准备"
        playback.latest = nil
        codec = ""
        display.start(settings.constrained(to: capabilities), panel: panel, hevc: capabilities.hevc, link: link)
    }

    func stopScreen() {
        display.stop()
        wireless.setStreaming(false, for: self)
        playback.latest = nil
        codec = ""
        screenOn = false
        desktopInfo = ""
        link?.send(.display(enabled: false, title: ""))
    }

    func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func openDisplays() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)
    }
}
