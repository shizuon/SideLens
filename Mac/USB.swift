// Adapted from peetzweg/OpenDisplay, Mac/Usbmux.swift, GPL-3.0.
// Only the transient USB handle and display name are used by SideLens.
import Foundation
import Network
import os

struct UsbmuxDevice: Hashable, Identifiable {
    let deviceID: Int     // usbmuxd's handle — changes on every replug
    var id: Int { deviceID }
}

enum Usbmux {
    static let socketPath = "/var/run/usbmuxd"
    // lockdownd, the device-side service that answers GetValue queries.
    static let lockdownPort: UInt16 = 62078

    enum Failure: Error, LocalizedError {
        case noDevice
        case refused           // device present, nothing listening on the port
        case result(Int)
        case protocolError(String)

        var errorDescription: String? {
            switch self {
            case .noDevice: return String(localized: "请用数据线连接设备并解锁")
            case .refused: return String(localized: "请打开手机上的「映伴」，选择 USB")
            case .result(let code): return String(localized: "USB 连接失败，错误 \(code)")
            case .protocolError(let detail): return String(localized: "USB 应答异常：\(detail)")
            }
        }
    }

    // MARK: - Requests

    static func listDevices(queue: DispatchQueue) async throws -> [UsbmuxDevice] {
        let conn = try await open(queue: queue)
        defer { conn.cancel() }
        try await send(["MessageType": "ListDevices"], on: conn)
        let reply = try await readMessage(on: conn)
        guard let entries = reply["DeviceList"] as? [[String: Any]] else { throw Failure.protocolError(String(localized: "无法读取设备列表")) }
        return entries.compactMap {
            device(fromProperties: $0["Properties"] as? [String: Any] ?? [:])
        }
    }

    /// Open a TCP connection to `port` on the device. On success the returned
    /// connection is a transparent pipe — usbmuxd is out of the picture.
    static func connect(deviceID: Int, port: UInt16,
                        queue: DispatchQueue) async throws -> NWConnection {
        let conn = try await open(queue: queue)
        do {
            try await send([
                "MessageType": "Connect",
                "DeviceID": deviceID,
                // usbmuxd expects the port in network byte order.
                "PortNumber": Int((port << 8) | (port >> 8)),
            ], on: conn)
            let reply = try await readMessage(on: conn)
            guard reply["MessageType"] as? String == "Result" else {
                throw Failure.protocolError(String(localized: "USB 连接应答异常"))
            }
            switch reply["Number"] as? Int ?? -1 {
            case 0: break
            case 2: throw Failure.noDevice    // BadDevice — unplugged mid-dial
            case 3: throw Failure.refused     // nothing listening on the port
            case let code: throw Failure.result(code)
            }
            conn.stateUpdateHandler = nil   // the adopter installs its own
            return conn
        } catch {
            conn.cancel()
            throw error
        }
    }

    /// Best-effort friendly name ("Philip's iPhone") from lockdownd, which
    /// answers DeviceName without a pairing session. Note lockdown framing
    /// differs from usbmuxd framing: [UInt32 BE length][XML plist].
    static func deviceName(deviceID: Int, queue: DispatchQueue) async throws -> String {
        let conn = try await connect(deviceID: deviceID, port: lockdownPort, queue: queue)
        defer { conn.cancel() }
        let request = try PropertyListSerialization.data(fromPropertyList: [
            "Request": "GetValue", "Key": "DeviceName", "Label": "SideLens",
        ] as [String: Any], format: .xml, options: 0)
        var packet = withUnsafeBytes(of: UInt32(request.count).bigEndian) { Data($0) }
        packet.append(request)
        try await send(raw: packet, on: conn)
        let header = try await receive(exactly: 4, on: conn)
        let length = Int(UInt32(bigEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard length > 0, length < 1 << 16 else {
            throw Failure.protocolError(String(localized: "设备名称应答长度无效 \(length)"))
        }
        let body = try await receive(exactly: length, on: conn)
        guard let plist = try? PropertyListSerialization.propertyList(from: body, format: nil)
                as? [String: Any],
              let name = plist["Value"] as? String, !name.isEmpty else {
            throw Failure.protocolError(String(localized: "无法读取设备名称"))
        }
        return name
    }

    static func device(fromProperties props: [String: Any]) -> UsbmuxDevice? {
        // usbmuxd also lists WiFi-paired devices (ConnectionType "Network");
        // those are served by the app's Bonjour path — wired only here.
        guard props["ConnectionType"] as? String == "USB",
              let deviceID = props["DeviceID"] as? Int else { return nil }
        return UsbmuxDevice(deviceID: deviceID)
    }

    // MARK: - Socket plumbing

    static func open(queue: DispatchQueue) async throws -> NWConnection {
        let conn = NWConnection(to: .unix(path: socketPath), using: .tcp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let pending = OSAllocatedUnfairLock(initialState: true)
            conn.stateUpdateHandler = { state in
                let result: Result<Void, Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let error), .waiting(let error): result = .failure(error)
                default: return
                }
                guard pending.withLock({ active in
                    defer { active = false }
                    return active
                }) else { return }
                if case .failure = result { conn.cancel() }
                cont.resume(with: result)
            }
            conn.start(queue: queue)
        }
        conn.stateUpdateHandler = nil
        return conn
    }

    static func send(_ message: [String: Any], on conn: NWConnection) async throws {
        var message = message
        message["ProgName"] = "SideLens"
        message["ClientVersionString"] = "SideLens"
        let body = try PropertyListSerialization.data(
            fromPropertyList: message, format: .xml, options: 0)
        var packet = Data(capacity: 16 + body.count)
        for field in [UInt32(16 + body.count), 1, 8, 1] {   // length, version, plist, tag
            withUnsafeBytes(of: field.littleEndian) { packet.append(contentsOf: $0) }
        }
        packet.append(body)
        try await send(raw: packet, on: conn)
    }

    static func readMessage(on conn: NWConnection) async throws -> [String: Any] {
        let header = try await receive(exactly: 16, on: conn)
        let total = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard total >= 16, total < 1 << 20 else {
            throw Failure.protocolError(String(localized: "USB 消息长度无效 \(total)"))
        }
        guard total > 16 else { return [:] }
        let body = try await receive(exactly: total - 16, on: conn)
        guard let plist = try? PropertyListSerialization.propertyList(from: body, format: nil)
                as? [String: Any] else {
            throw Failure.protocolError(String(localized: "USB 消息格式无效"))
        }
        return plist
    }

    private static func send(raw data: Data, on conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    private static func receive(exactly count: Int, on conn: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            conn.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    cont.resume(returning: data)
                } else {
                    cont.resume(throwing: error ?? Failure.protocolError(String(localized: "USB 连接已关闭")))
                }
            }
        }
    }
}
