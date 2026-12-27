import Foundation
import Network
import CryptoKit
import Security

enum Transport: String, CaseIterable, Identifiable {
    case usb = "USB", wifi = "Wi-Fi"
    var id: Self { self }

    static let service = "_sidelens._tcp"
    static let usbPort: UInt16 = 53187

    static func isWiredPeer(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let ip): return ip.isLoopback
        case .ipv6(let ip): return ip.isLoopback || ip.asIPv4?.isLoopback == true
        default: return false
        }
    }

    // The phone offers a one-time code alongside each saved Wi-Fi credential.
    func parameters(code: String, pairings: [Pairing] = []) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        let tls: NWProtocolTLS.Options?
        if self == .wifi {
            let options = NWProtocolTLS.Options()
            let security = options.securityProtocolOptions
            func addKey(_ bytes: Data, label: String) {
                let context = Data(label.utf8)
                let key = HMAC<SHA256>.authenticationCode(for: context, using: SymmetricKey(data: bytes))
                let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
                let identity = context.withUnsafeBytes { DispatchData(bytes: $0) }
                sec_protocol_options_add_pre_shared_key(security, secret as __DispatchData, identity as __DispatchData)
            }
            if !code.isEmpty { addKey(Data(code.utf8), label: "SideLens Wi-Fi v1") }
            for pair in pairings { addKey(pair.key, label: "SideLens Wi-Fi v2 " + pair.id.uuidString) }
            sec_protocol_options_append_tls_ciphersuite(security,
                tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
            tls = options
        } else {
            tls = nil
        }
        let params = NWParameters(tls: tls, tcp: tcp)
        params.allowLocalEndpointReuse = true
        if self == .wifi { LANTransport.configure(params) }
        return params
    }
}

struct Panel: Codable, Equatable {
    let width: Int
    let height: Int
    var valid: Bool { (240...8192).contains(width) && (240...8192).contains(height) }
}

enum Sensor: String, Codable {
    case camera = "摄像头", mic = "麦克风"
}

enum MicrophoneRoute: String, Codable {
    case stream, usb, usbUnavailable
}

struct DisplayCapabilities: Codable, Equatable {
    let refresh: Int
    let hevc: Bool
    var supportsUSBMicrophone: Bool? = nil
    var hevc444: Bool? = nil
    var valid: Bool { (1...120).contains(refresh) }
}

struct PlaybackReport: Codable {
    let received: Double
    let displayed: Double
    let p95: Double
    let stalls: Int
    let elapsed: Double
    let frames: Int
    let presented: Int
    var pipFrames: Int? = nil
}

struct LensSettings: Codable, Equatable {
    var zoom: Float = 1
    var exposure: Float = 0
    var locked = false
    var mirrored = false

    var valid: Bool { (1...3).contains(zoom) && (-2...2).contains(exposure) }

    init(zoom: Float = 1, exposure: Float = 0, locked: Bool = false, mirrored: Bool = false) {
        self.zoom = zoom
        self.exposure = exposure
        self.locked = locked
        self.mirrored = mirrored
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        zoom = try values.decode(Float.self, forKey: .zoom)
        exposure = try values.decode(Float.self, forKey: .exposure)
        locked = try values.decode(Bool.self, forKey: .locked)
        mirrored = try values.decodeIfPresent(Bool.self, forKey: .mirrored) ?? false
    }
}

enum Message: Codable {
    case challenge(phone: UUID, nonce: UUID)
    case identify(id: UUID, name: String, proof: Data?)
    case hello(version: Int, panel: Panel, capabilities: DisplayCapabilities, key: Data?, directAccess: Bool)
    case directAccess(Bool)
    case lens(LensSettings)
    case microphoneGain(Float, limiter: Bool)
    case microphoneRate(Int)
    case usbOutputRate(Int)
    case microphoneLevel(Double)
    case capabilities(DisplayCapabilities)
    case playback(PlaybackReport)
    case resize(Panel)
    case display(enabled: Bool, title: String)
    case requestDisplay(Bool)
    case requestSensor(Sensor, Bool)
    case microphoneRoute(MicrophoneRoute)
    case sensors(camera: Bool, mic: Bool, front: Bool, usbAudio: Bool? = nil)
    case flip
    case notice(String)
}

struct Feedback: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

// Audio has a separate budget from video on the full-duplex connection.
final class FrameWindow {
    private let lock = NSLock()
    private var count = 0
    private let limit: Int

    init(_ limit: Int) { self.limit = limit }

    func reserve() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard count < limit else { return false }
        count += 1
        return true
    }

    func release() {
        lock.lock()
        count = max(0, count - 1)
        lock.unlock()
    }
}

final class Link {
    enum Kind: UInt8 {
        case message = 1, video, sound, videoAck, soundAck, pulse

        func accepts(_ size: Int) -> Bool {
            switch self {
            case .video: return (6...8_388_608).contains(size)
            case .sound: return (2...16_384).contains(size) && size.isMultiple(of: 2)
            case .message: return (1...8192).contains(size)
            case .videoAck, .soundAck, .pulse: return size == 0
            }
        }
    }
    let frames = VideoWindow()
    private let sounds = FrameWindow(7)
    private let connection: NWConnection
    private var timer: DispatchSourceTimer?
    private var lastReceive = DispatchTime.now()
    private var closed = false
    private var ready = false
    var onReady: () -> Void = {}
    var onMessage: (Message) -> Void = { _ in }
    var onVideo: (Data) -> Void = { _ in }
    var onAudio: (Data) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }

    init(_ connection: NWConnection) { self.connection = connection }
    deinit { timer?.cancel(); connection.cancel() }

    // Callbacks and connection state live on the main queue, including adopted USB sockets.
    func start(adoptingUSB: Bool = false) {
        let pulse = DispatchSource.makeTimerSource(queue: .main)
        pulse.schedule(deadline: .now() + 2, repeating: 2)
        pulse.setEventHandler { [weak self] in
            guard let self else { return }
            if self.frames.timedOut(at: ProcessInfo.processInfo.systemUptime) {
                self.close(String(localized: "画面确认超时，请重新连接"))
            } else if DispatchTime.now().uptimeNanoseconds - self.lastReceive.uptimeNanoseconds > 8_000_000_000 {
                self.close(String(localized: "设备响应超时，请重新连接"))
            } else if self.ready {
                self.transmit(.pulse)
            }
        }
        timer = pulse
        pulse.resume()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.begin()
            case .failed(.tls): self?.close(String(localized: "配对失败，请核对手机上最新的配对码"))
            case .failed(let error), .waiting(let error): self?.close(String(localized: "连接中断，\(error.localizedDescription)"))
            case .cancelled: self?.close(String(localized: "连接已断开"))
            default: break
            }
        }
        if adoptingUSB { begin() } else { connection.start(queue: .main) }
    }

    private func begin() {
        guard !ready, !closed else { return }
        ready = true
        onReady()
        receiveHeader()
    }

    func close(_ reason: String = "") {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose(reason)
    }

    func send(_ message: Message) {
        do { transmit(.message, try JSONEncoder().encode(message)) }
        catch { close(String(localized: "无法发送控制消息")) }
    }

    func sendSound(_ data: Data) {
        guard sounds.reserve() else { return }
        transmit(.sound, data)
    }

    func sendVideo(_ data: Data) { transmit(.video, data) }

    private func transmit(_ kind: Kind, _ data: Data = Data()) {
        guard kind.accepts(data.count) else {
            DispatchQueue.main.async { [weak self] in self?.close(String(localized: "媒体数据长度异常")) }
            return
        }
        var packet = Data(capacity: 5 + data.count)
        packet.append(kind.rawValue)
        packet.appendBig(UInt32(data.count))
        packet.append(data)
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            if let error { self?.close(String(localized: "发送中断，\(error.localizedDescription)")) }
        })
    }

    private func receiveHeader() {
        read(5) { [weak self] header in
            guard let self else { return }
            let size = Int(header.bigUInt32(at: 1))
            guard let kind = Kind(rawValue: header[header.startIndex]), kind.accepts(size) else {
                self.close(String(localized: "收到无法识别的数据，请检查两端版本"))
                return
            }
            if size == 0 {
                self.consume(kind, Data())
            } else {
                self.read(size) { [weak self] in self?.consume(kind, $0) }
            }
        }
    }

    private func read(_ size: Int, then: @escaping (Data) -> Void) {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, _, error in
            guard let self, !self.closed else { return }
            guard let data, data.count == size else {
                self.close(error?.localizedDescription ?? String(localized: "对方已断开"))
                return
            }
            then(data)
        }
    }

    private func consume(_ kind: Kind, _ body: Data) {
        lastReceive = .now()
        switch kind {
        case .message:
            do { onMessage(try JSONDecoder().decode(Message.self, from: body)) }
            catch { close(String(localized: "两端协议不兼容，请使用同一版本")) }
        case .video:
            onVideo(body)
            transmit(.videoAck)
        case .sound:
            onAudio(body)
            transmit(.soundAck)
        case .videoAck: frames.acknowledge()
        case .soundAck: sounds.release()
        case .pulse: break
        }
        receiveHeader()
    }
}

extension Data {
    mutating func appendBig(_ number: UInt32) {
        Swift.withUnsafeBytes(of: number.bigEndian) { append(contentsOf: $0) }
    }

    func bigUInt32(at offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
