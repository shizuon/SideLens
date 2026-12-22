import Combine
import Foundation
import OSLog
import ServiceManagement

/// Optional Wi-Fi smoothness helper. Default off. The user must install and
/// enable it; this type never registers the daemon on its own.
///
/// One XPC connection covers all Wi-Fi streams. Closing it also releases the
/// hold if the sender is terminated before an explicit release can complete.
@MainActor
final class WirelessSmoothMode: ObservableObject {
    enum State: Equatable {
        case idle, connecting, active, alreadyDown, restoring, failed(String)
    }

    private let helper = SMAppService.daemon(plistName: WirelessService.daemonPlist)
    private let requirement = WirelessService.requirement(for: WirelessService.name)
    private let log = Logger(subsystem: WirelessService.appID, category: "wireless")
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "wirelessSmoothMode")
    @Published private(set) var state: State = .idle
    private var streams: Set<ObjectIdentifier> = []
    private var connection: NSXPCConnection?
    private var approval: Task<Void, Never>?
    private var timeout: Task<Void, Never>?

    var canRegister: Bool { requirement != nil && Bundle.main.bundleIdentifier == WirelessService.appID }
    var canRemove: Bool { connection == nil && !enabled }
    var message: String {
        switch state {
        case .active: return String(localized: "已暂停 AWDL，隔空投送和接力可能暂时不可用。")
        case .connecting: return String(localized: "正在通过助手暂停 AWDL…")
        case .alreadyDown: return String(localized: "AWDL 原已关闭，断开后保持原状。")
        case .restoring: return String(localized: "正在恢复 AWDL…")
        case .failed(let text): return text
        case .idle:
            guard canRegister else { return String(localized: "无线助手需要使用同一 Apple 开发团队签名的正式构建。") }
            switch status {
            case .enabled: return String(localized: "无线投屏时暂停 AWDL，断开后恢复。期间隔空投送和接力可能不可用。")
            case .requiresApproval: return String(localized: "请在「登录项与扩展」允许映伴在后台运行。")
            default: return String(localized: "首次安装需管理员批准。启用后会在无线投屏时暂停 AWDL，可能影响隔空投送和接力。")
            }
        }
    }

    func install() {
        guard canRegister else { return }
        state = .idle
        do {
            try helper.register()
        } catch {
            if helper.status != .requiresApproval && helper.status != .enabled {
                fail(String(localized: "无线助手注册失败：\(error.localizedDescription)"))
                return
            }
        }
        refresh()
        if status == .requiresApproval { openApproval() }
    }

    func openApproval() {
        SMAppService.openSystemSettingsLoginItems()
        approval?.cancel()
        approval = Task { [weak self] in
            for _ in 0..<180 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                self.refresh()
                if self.status != .requiresApproval { return }
            }
        }
    }

    func remove() {
        guard canRemove else { return }
        approval?.cancel()
        do {
            try helper.unregister()
            state = .idle
            refresh()
        } catch {
            fail(String(localized: "移除无线助手失败：\(error.localizedDescription)"))
        }
    }

    func refresh() {
        let next = helper.status
        if next != status {
            status = next
            log.info("无线助手：注册状态 \(next.rawValue)")
        }
        reconcile()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: "wirelessSmoothMode")
        if case .failed = state { state = .idle }
        refresh()
    }

    func setStreaming(_ active: Bool, for session: AnyObject) {
        let id = ObjectIdentifier(session)
        if active {
            guard streams.insert(id).inserted else { return }
        } else {
            guard streams.remove(id) != nil else { return }
        }
        refresh()
    }

    func endAll() {
        streams.removeAll()
        reconcile()
    }

    private func reconcile() {
        // Serialize acquire/release even during rapid reconnects.
        guard state != .connecting, state != .restoring else { return }
        guard enabled, status == .enabled, !streams.isEmpty else {
            if let connection { send(false, to: connection) }
            else if state == .alreadyDown { state = .idle }
            return
        }
        guard state == .idle, canRegister, let requirement else { return }
        let client = NSXPCConnection(machServiceName: WirelessService.name, options: .privileged)
        client.setCodeSigningRequirement(requirement)
        client.remoteObjectInterface = NSXPCInterface(with: WirelessControl.self)
        client.invalidationHandler = { [weak self, weak client] in
            Task { @MainActor in self?.lost(client) }
        }
        client.interruptionHandler = client.invalidationHandler
        connection = client
        client.activate()
        send(true, to: client)
    }

    private func send(_ active: Bool, to client: NSXPCConnection) {
        state = active ? .connecting : .restoring
        timeout = Task { [weak self, weak client] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.lost(client)
        }
        let proxy = client.remoteObjectProxyWithErrorHandler { [weak self, weak client] error in
            self?.log.info("无线助手：XPC \((error as NSError).code)")
            Task { @MainActor in self?.lost(client) }
        } as! WirelessControl
        proxy.setActive(active) { [weak self, weak client] code in
            Task { @MainActor in
                guard let self, let client, self.connection === client else { return }
                self.timeout?.cancel()
                switch WirelessResult(rawValue: code) {
                case .success:
                    if !active { self.close() }
                    self.state = active ? .active : .idle
                    self.log.info("无线助手：AWDL 已\(active ? "暂停" : "恢复")")
                    self.reconcile()
                case .alreadyDown:
                    self.close()
                    self.state = .alreadyDown
                    self.reconcile()
                case .restoreFailed:
                    self.fail(String(localized: "AWDL 恢复失败，助手正在重试。"))
                default:
                    self.fail(String(localized: "无线助手无法暂停 AWDL，继续普通投屏。"))
                }
            }
        }
    }

    private func lost(_ client: NSXPCConnection?) {
        guard let client, connection === client else { return }
        fail(String(localized: "无线助手连接中断，请检查后台授权后重试。"))
        refresh()
    }

    private func close() {
        timeout?.cancel()
        connection?.invalidate()
        connection = nil
    }

    private func fail(_ text: String) {
        close()
        enabled = false
        UserDefaults.standard.set(false, forKey: "wirelessSmoothMode")
        state = .failed(text)
        log.info("无线助手：\(text)")
    }
}
