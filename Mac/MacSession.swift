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
    @Published private(set) var cameraAvailable = false
    @Published private(set) var cameraLive = false
    @Published private(set) var micAvailable = false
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
    private var cameraSink: CameraSink?
    private var micOutput: MicrophoneOutput?
    private var discover: Task<Void, Never>?
    private var browser: NWBrowser?
    private var dial: Task<Void, Never>?
    private var link: Link?
    private var pendingRequest: Task<Void, Never>?
    private var lastMeter: TimeInterval = 0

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
        refreshDiscovery()
    }

    func refreshDevices() {
        wireless.refresh()
        permission = CGPreflightScreenCaptureAccess()
        cameraAvailable = CameraSink.findDevice() != nil
        micAvailable = MicrophoneOutput.device() != nil
        if microphone && micAvailable && micOutput == nil { openMicrophone() }
        if camera && cameraAvailable && cameraSink == nil { openCamera() }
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
            startScreen()
        case .capabilities(let next) where connected && next.valid:
            let changed = settings.constrained(to: capabilities) != settings.constrained(to: next) || capabilities.hevc != next.hevc
            capabilities = next
            if screenOn && changed { startScreen() }
        case .playback(let report) where connected:
            guard screenOn else { return }
            playback.latest = report
            log.info("phone dt=\(report.elapsed, privacy: .public) recv=\(report.frames) shown=\(report.presented) p95ms=\(report.p95, privacy: .public) gaps=\(report.stalls)")
        case .resize(let size) where connected && size.valid:
            guard panel != size else { return }
            panel = size
            if screenOn { startScreen() }
        case .requestDisplay(let enabled) where connected:
            if enabled { startScreen() } else { stopScreen() }
        case .sensors(let useCamera, let useMic, let front) where connected:
            updateSensors(camera: useCamera, microphone: useMic, front: front)
        case .notice(let text):
            clearRequest()
            message = text
        default:
            link?.close("设备发送了不支持的操作")
        }
    }

    private func updateSensors(camera: Bool, microphone: Bool, front: Bool) {
        clearRequest()
        self.front = front
        if self.camera != camera {
            self.camera = camera
            if camera { openCamera() }
            else { cameraSink = nil; cameraLive = false; preview.flush() }
        }
        if self.microphone != microphone {
            self.microphone = microphone
            if microphone { openMicrophone() }
            else { micOutput = nil; micLive = false; micMeter.level = 0 }
        }
    }

    private func openCamera() {
        do { cameraSink = try CameraSink() }
        catch { message = error.localizedDescription }
    }

    private func openMicrophone() {
        do {
            micOutput = try MicrophoneOutput()
            micLive = true
        } catch {
            micLive = false
            message = micAvailable ? error.localizedDescription : "手机正在收音，系统麦克风尚未载入"
        }
    }

    func request(_ sensor: Sensor, enable: Bool) {
        guard connected, requested == nil else { return }
        message = ""
        requested = sensor
        link?.send(.requestSensor(sensor, enable))
        pendingRequest = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled {
                self?.requested = nil
                self?.message = "iPhone 暂未响应，请在手机上确认"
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
