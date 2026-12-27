import AppKit
import CoreAudio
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
        enum Target: Equatable { case wired(Int), nearby(NWEndpoint, UUID) }
    }

    @Published var transport: Transport = .usb {
        didSet { if transport != oldValue { refreshDiscovery() } }
    }
    @Published var code = ""
    @Published var selected = "" {
        didSet {
            if selected != oldValue { enterCode = false; code = "" }
        }
    }
    @Published var enterCode = false
    @Published private(set) var directAccess = false
    @Published private(set) var lens = LensSettings(mirrored: UserDefaults.standard.bool(forKey: "cameraMirrored"))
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
    @Published var gainDB: Float { didSet { updateGain() } }
    @Published var muted: Bool { didSet { updateGain() } }
    @Published var limiterEnabled = UserDefaults.standard.object(forKey: "microphoneLimiter") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(limiterEnabled, forKey: "microphoneLimiter")
            sendGain()
        }
    }
    @Published private(set) var rates: MicrophoneOutput.Rates?
    @Published private(set) var changingRate = false
    private var gain: Float { muted ? 0 : Sound.amplitude(gainDB) }
    private var audioDevice: AudioDeviceID?
    private func updateGain() {
        UserDefaults.standard.set(gainDB, forKey: "microphoneGainDB")
        UserDefaults.standard.set(muted, forKey: "microphoneMuted")
        sendGain()
    }

    private func sendGain() {
        if sentRoute == .usb { link?.send(.microphoneGain(gain, limiter: limiterEnabled)) }
    }

    @Published var settings = DesktopOptions.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            guard screenOn else { return }
            let needsReconfigure = settings.requiresDisplayReconfigure(from: oldValue)
            let bitrateOnly = !needsReconfigure &&
                settings.quality == oldValue.quality &&
                settings.strategy == oldValue.strategy &&
                settings.source == oldValue.source &&
                settings.chroma444 == oldValue.chroma444 &&
                settings.customBitrateMbps != oldValue.customBitrateMbps
            applySettingsTask?.cancel()
            if bitrateOnly {
                applySettingsTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(220))
                    guard let self, !Task.isCancelled, self.screenOn else { return }
                    self.startScreen(reconfigure: false)
                }
            } else {
                startScreen(reconfigure: needsReconfigure)
            }
        }
    }
    let preview = VideoSurface()
    private let display = DesktopFeed()
    private var monitor: DeviceMonitor?
    private var cameraSink: CameraSink?
    private var micOutput: MicrophoneOutput?
    private var sentRoute: MicrophoneRoute?
    private var sentRate: Int?
    private var discover: Task<Void, Never>?
    private var browser: NWBrowser?
    private var pairings = Pairings()
    private var handshake: (phone: UUID, id: UUID)?
    private var dial: Task<Void, Never>?
    private var link: Link?
    private var pendingRequest: Task<Void, Never>?
    private var applySettingsTask: Task<Void, Never>?
    private var lastMeter: TimeInterval = 0
    private var screenObserver: NSObjectProtocol?
    private static let confirmationTimeout = String(localized: "iPhone 暂未响应，请在手机上确认")
    private static let lowResNotice = String(localized: "副屏当前为 1× 低分辨率，请在「显示器」设置选择默认分辨率")
    private static let restoredHiDPINotice = String(localized: "已自动恢复 HiDPI，避免 1× 低分辨率发糊")

    var chosen: Device? { devices.first { $0.id == selected } }
    var remembered: Pairing? {
        guard case .nearby(_, let phone) = chosen?.target else { return nil }
        return pairings.devices.first { $0.phone == phone }
    }

    var requiresCode: Bool { transport == .wifi && (remembered == nil || enterCode) }
    var canConnect: Bool { chosen != nil && !busy && (!requiresCode || code.count == 8) }
    var displays: [(id: CGDirectDisplayID, name: String)] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  id != display.virtualID else { return nil }
            return (id, screen.localizedName)
        }
    }

    init() {
        let defaults = UserDefaults.standard
        let previous = (defaults.object(forKey: "microphoneGain") as? NSNumber)?.floatValue
        gainDB = (defaults.object(forKey: "microphoneGainDB") as? NSNumber)?.floatValue ?? Sound.previousGain(previous)
        muted = (defaults.object(forKey: "microphoneMuted") as? Bool) ?? (previous == 0)
        display.onStart = { [weak self] size, _, hiDPI in
            guard let self else { return }
            desktopInfo = "\(size.width) × \(size.height)"
            if settings.mode == .extend && !hiDPI {
                if message.isEmpty { message = Self.lowResNotice }
            } else if message == Self.lowResNotice {
                message = ""
            }
            if transport == .wifi { wireless.setStreaming(true, for: self) }
        }
        display.onRestoredHiDPI = { [weak self] in
            guard let self else { return }
            message = Self.restoredHiDPINotice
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
        monitor = DeviceMonitor { [weak self] in self?.refreshOutputs() }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.screenOn else { return }
                self.display.reconcileDisplayMode()
            }
        }
        refreshDevices()
        refreshDiscovery()
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func refreshDevices() {
        wireless.refresh()
        permission = CGPreflightScreenCaptureAccess()
        refreshOutputs()
    }

    var cameraDestination: CameraSink.Device? { cameras.first { $0.id == cameraID } }
    var micDestination: MicrophoneOutput.Device? { microphones.first { $0.id == microphoneID } }
    var usesUSBMicrophone: Bool { microphoneID == MicrophoneOutput.usbRouteID }
    var offersUSBMicrophone: Bool {
        transport == .usb && usbAudioAvailable && (!connected || capabilities.supportsUSBMicrophone == true)
    }
    var canUseUSBMicrophone: Bool {
        connected && offersUSBMicrophone
    }
    var usbAudioHelp: String {
        if transport != .usb { return String(localized: "请用数据线并在两端选择 USB") }
        if connected && capabilities.supportsUSBMicrophone != true { return String(localized: "请更新 iPhone 上的映伴") }
        if !usbAudioAvailable { return String(localized: "请在「音频 MIDI 设置」启用 iPhone，再连接映伴") }
        return String(localized: "在应用的麦克风列表选择 iPhone（USB）")
    }

    var cameraName: String {
        cameraDestination?.name ?? String(localized: "选择输出设备")
    }

    var microphoneName: String {
        if usesUSBMicrophone && offersUSBMicrophone { return String(localized: "iPhone USB 输入") }
        return micDestination?.name ?? String(localized: "选择输出设备")
    }

    func selectCamera(_ uid: String) {
        cameraID = uid
        UserDefaults.standard.set(uid, forKey: "cameraOutputUID")
        message = ""
        refreshOutputs()
    }

    func selectMicrophone(_ uid: String) {
        guard uid != microphoneID, !changingRate else { return }
        guard uid == MicrophoneOutput.usbRouteID ? offersUSBMicrophone : microphones.contains(where: { $0.id == uid }) else { return }
        if (microphone || requested == .mic) && (usesUSBMicrophone || uid == MicrophoneOutput.usbRouteID) {
            message = String(localized: "切换 USB 直连前，请先关闭麦克风")
            return
        }
        microphoneID = uid
        UserDefaults.standard.set(uid, forKey: "microphoneOutputUID")
        message = ""
        refreshOutputs()
    }

    func chooseRate(_ rate: Int) {
        guard !microphone, requested != .mic, !changingRate, let device = audioDevice,
              let rates, rates.current != rate, rates.choices.contains(rate) else { return }
        changingRate = true
        message = ""
        Task {
            defer { changingRate = false; refreshOutputs() }
            do {
                try await MicrophoneOutput.selectRate(rate, on: device)
            } catch { message = error.localizedDescription }
        }
    }

    func openAudioSetup() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.audio.AudioMIDISetup"),
              NSWorkspace.shared.open(url) else {
            message = String(localized: "请在「应用程序 → 实用工具」打开「音频 MIDI 设置」")
            return
        }
        message = String(localized: "在音频设备列表里启用 iPhone，确认默认输入后重连映伴。手机播放的其他声音也可能传给 Mac。")
    }

    private func syncMicrophoneRoute() {
        guard connected, capabilities.supportsUSBMicrophone == true else { return }
        let route: MicrophoneRoute = usesUSBMicrophone ? (canUseUSBMicrophone ? .usb : .usbUnavailable) : .stream
        // Send only the clock read back from the active USB device, never a saved preference.
        if route == .usb, let rate = rates?.current, rate != sentRate {
            sentRate = rate
            link?.send(.microphoneRate(rate))
        }
        guard sentRoute != route else { return }
        sentRoute = route
        if route == .usb { sendGain() } else { sentRate = nil }
        link?.send(.microphoneRoute(route))
        if route == .usbUnavailable && microphone {
            micLive = false
            message = String(localized: "USB 音频已断开，请重新启用 iPhone 输入")
        }
    }

    func openCameraManager() {
        let url = URL(fileURLWithPath: "/Applications/SideLens Camera.app")
        guard Bundle(url: url)?.bundleIdentifier == "local.sidelens.camera" else {
            message = String(localized: "请先将 SideLens Camera.app 放入「应用程序」，再启用相机扩展")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.message = error.localizedDescription } }
        }
    }

    private func refreshOutputs() {
        let video = CameraSink.devices()
        let audio = MicrophoneOutput.devices()
        let phones = MicrophoneOutput.usbPhoneInputs()
        let usb = !phones.isEmpty
        if usbAudioAvailable != usb { usbAudioAvailable = usb }
        if cameras != video { cameras = video }
        if microphones != audio { microphones = audio }
        let device = usesUSBMicrophone ? (phones.count == 1 ? phones[0] : nil) : micDestination?.objectID
        if device != audioDevice {
            audioDevice = device
            monitor?.observeRate(device)
        }
        let next = device.flatMap(MicrophoneOutput.rates)
        if next != rates { rates = next }
        syncMicrophoneRoute()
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
            do { pairings = try Pairings.load() }
            catch { message = error.localizedDescription; return }
            let parameters = LANTransport.wifiParameters()
            let search = NWBrowser(for: .bonjourWithTXTRecord(type: Transport.service, domain: nil), using: parameters)
            browser = search
            search.browseResultsChangedHandler = { [weak self, weak search] results, _ in
                DispatchQueue.main.async {
                    guard let self, let search, self.browser === search else { return }
                    self.setDevices(results.compactMap { result in
                        guard let endpoint = LANTransport.endpoint(for: result),
                              case .service(let name, _, _, _) = endpoint,
                              case .bonjour(let record) = result.metadata,
                              let value = record["phone"], let phone = UUID(uuidString: value) else { return nil }
                        return Device(id: phone.uuidString, title: name, target: .nearby(endpoint, phone))
                    }.sorted { $0.title < $1.title })
                }
            }
            search.stateUpdateHandler = { [weak self, weak search] state in
                DispatchQueue.main.async {
                    guard let self, let search, self.browser === search else { return }
                    switch state {
                    case .waiting, .failed: self.message = String(localized: "无法搜索，请检查 Mac 的「本地网络」权限")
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
                    pairings = try Pairings.load()
                    connection = try await Usbmux.connect(deviceID: id, port: Transport.usbPort, queue: .main)
                case .nearby(let endpoint, _):
                    let parameters: NWParameters
                    if let remembered, !enterCode {
                        parameters = LANTransport.wifiParameters(code: "", pairings: [remembered])
                    } else {
                        parameters = LANTransport.wifiParameters(code: code)
                    }
                    connection = NWConnection(to: endpoint, using: parameters)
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
            let level = micOutput?.samples.append(data, gain: gain, limiter: limiterEnabled)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastMeter > 0.06 {
                micMeter.level = level ?? min(1, Sound.peak(data) * Double(sqrt(gain)))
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
        sentRate = nil
        handshake = nil
        directAccess = false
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
        case .challenge(let phone, let nonce) where !connected && handshake == nil:
            if case .nearby(_, let advertised) = chosen?.target, advertised != phone {
                link?.close(String(localized: "iPhone 身份已变化，请重新选择设备"))
                return
            }
            let known = pairings.devices.first { $0.phone == phone }
            let id = known?.id ?? UUID()
            handshake = (phone, id)
            link?.send(.identify(id: id, name: Host.current().localizedName ?? "Mac", proof: known?.proof(for: nonce)))
        case .hello(let version, let size, let capabilities, let key, let direct):
            guard version == 3, size.valid, capabilities.valid, let handshake, !connected else {
                link?.close(String(localized: "设备版本或显示尺寸不兼容"))
                return
            }
            if let key {
                guard key.count == 32, !direct else { link?.close(String(localized: "配对信息无效")); return }
                do {
                    try pairings.remember(Pairing(id: handshake.id, phone: handshake.phone, name: peer, key: key))
                } catch { link?.close(error.localizedDescription); return }
            } else if pairings.device(handshake.id) == nil {
                link?.close(String(localized: "请重新配对 iPhone"))
                return
            }
            self.handshake = nil
            directAccess = direct
            panel = size
            self.capabilities = capabilities
            busy = false
            connected = true
            code = ""
            let mirrored = UserDefaults.standard.bool(forKey: "cameraMirrored")
            lens = LensSettings(mirrored: mirrored)
            if mirrored { link?.send(.lens(lens)) }
            refreshOutputs()
            startScreen()
        case .directAccess(let allowed) where connected:
            directAccess = allowed
        case .usbOutputRate(let rate) where connected && transport == .usb && (8000...192000).contains(rate):
            log.info("USB input \(self.sentRate ?? 0) Hz, phone engine \(rate) Hz")
            refreshOutputs()
        case .microphoneLevel(let value) where connected && (0...1).contains(value):
            if microphone && usesUSBMicrophone { micMeter.level = value }
        case .lens(let settings) where connected && settings.valid:
            if camera {
                lens = settings
                UserDefaults.standard.set(settings.mirrored, forKey: "cameraMirrored")
            }
        case .capabilities(let next) where connected && next.valid:
            let changed = settings.constrained(to: capabilities) != settings.constrained(to: next) ||
                capabilities.hevc != next.hevc || capabilities.hevc444 != next.hevc444
            capabilities = next
            if screenOn && changed { startScreen(reconfigure: false) }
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
                message = String(localized: "麦克风路径已变化，请确认输出设备后重新开启")
                return
            }
            updateSensors(camera: useCamera, microphone: useMic, front: front)
            if useMic && usesUSBMicrophone { micLive = true }
        case .notice(let text):
            clearRequest()
            message = text
        default:
            link?.close(String(localized: "设备发送了不支持的操作"))
        }
    }

    private func updateSensors(camera: Bool, microphone: Bool, front: Bool) {
        clearRequest()
        if message == Self.confirmationTimeout { message = "" }
        if !camera || self.front != front {
            lens = LensSettings(mirrored: UserDefaults.standard.bool(forKey: "cameraMirrored"))
        }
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
        if sensor == .mic && enable && changingRate { message = String(localized: "采样率切换中，请稍后再开启"); return }
        if sensor == .mic && enable && usesUSBMicrophone && !canUseUSBMicrophone {
            message = usbAudioHelp
            return
        }
        if sensor == .mic && enable && !usesUSBMicrophone && micDestination == nil {
            message = String(localized: "请先选择可用的麦克风输出设备")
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

    func setLens(_ settings: LensSettings) {
        guard camera else { return }
        lens = settings
        UserDefaults.standard.set(settings.mirrored, forKey: "cameraMirrored")
        link?.send(.lens(settings))
    }

    func toggleMirror() {
        guard camera else { return }
        var next = lens
        next.mirrored.toggle()
        setLens(next)
    }

    func startScreen(reconfigure: Bool = true) {
        guard let panel, let link, connected else { return }
        applySettingsTask?.cancel()
        applySettingsTask = nil
        message = ""
        permission = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        guard permission else {
            stopScreen()
            message = String(localized: "请在「录屏与系统录音」中允许映伴，再打开副屏")
            return
        }
        screenOn = true
        desktopInfo = String(localized: "正在准备")
        playback.latest = nil
        codec = ""
        display.start(settings.constrained(to: capabilities), panel: panel, hevc: capabilities.hevc,
                      transport: transport, reconfigure: reconfigure, link: link)
    }

    func stopScreen() {
        applySettingsTask?.cancel()
        applySettingsTask = nil
        display.stop()
        wireless.setStreaming(false, for: self)
        playback.latest = nil
        codec = ""
        screenOn = false
        desktopInfo = ""
        if message == Self.lowResNotice || message == Self.restoredHiDPINotice { message = "" }
        link?.send(.display(enabled: false, title: ""))
    }

    func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func openDisplays() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)
    }
}
