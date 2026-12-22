import AppKit
import SwiftUI
import SystemExtensions

@main
struct CameraApp: App {
    @StateObject private var manager = CameraManager()

    var body: some Scene {
        Window("映伴相机", id: "camera") {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 13) {
                    Image("Mark").resizable().frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SideLens Camera").font(.system(size: 20, weight: .semibold))
                        Text("映伴独立虚拟摄像头 1080p 60 fps")
                            .foregroundStyle(.secondary)
                    }
                }
                Text("在映伴和会议软件中选择 SideLens Camera。OBS 可以同时采集它，再用自己的虚拟摄像头输出合成画面。")
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: manager.active ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(manager.active ? Color.mint : Color.secondary)
                    Text(manager.message).fixedSize(horizontal: false, vertical: true)
                }
                .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                HStack {
                    Button("刷新") { manager.inspect() }.disabled(manager.busy)
                    Spacer()
                    if manager.active {
                        Button("移除扩展", role: .destructive) { manager.setInstalled(false) }.disabled(manager.busy)
                    }
                    if manager.needsApproval {
                        Button("打开系统设置") { manager.settings() }.buttonStyle(.borderedProminent)
                    } else if !manager.active || manager.upgrade {
                        Button(manager.upgrade ? String(localized: "更新扩展") : String(localized: "启用相机")) { manager.setInstalled(true) }
                            .buttonStyle(.borderedProminent).disabled(manager.busy)
                    }
                }
            }
            .padding(25).frame(width: 415)
            .onAppear { manager.inspect() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                manager.inspect()
            }
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

final class CameraManager: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    private let identifier = "local.sidelens.camera.extension"
    private var request: OSSystemExtensionRequest?
    private var installing = false
    @Published private(set) var active = false
    @Published private(set) var busy = false
    @Published private(set) var needsApproval = false
    @Published private(set) var upgrade = false
    @Published private(set) var message = String(localized: "正在检查相机扩展…")

    func inspect() {
        guard !busy else { return }
        submit(.propertiesRequest(forExtensionWithIdentifier: identifier, queue: .main))
    }

    func setInstalled(_ enabled: Bool) {
        guard !busy else { return }
        installing = enabled
        message = enabled ? String(localized: "正在启用相机…") : String(localized: "正在移除相机扩展…")
        submit(enabled ? .activationRequest(forExtensionWithIdentifier: identifier, queue: .main)
                       : .deactivationRequest(forExtensionWithIdentifier: identifier, queue: .main))
    }

    private func submit(_ operation: OSSystemExtensionRequest) {
        busy = true
        request = operation
        operation.delegate = self
        OSSystemExtensionManager.shared.submitRequest(operation)
    }

    private func done() {
        busy = false
        request = nil
    }

    func settings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let current = properties.first { $0.isEnabled && !$0.isUninstalling }
        active = current != nil
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String
        upgrade = current.map { $0.bundleVersion.compare(version, options: .numeric) == .orderedAscending } ?? false
        needsApproval = properties.contains { $0.isAwaitingUserApproval }
        if needsApproval { message = approvalText }
        else if upgrade { message = String(localized: "相机扩展有新版本可用。") }
        else if active { message = String(localized: "扩展已启用，可以关闭这个窗口。") }
        else if properties.contains(where: { $0.isUninstalling }) { message = String(localized: "扩展将在下次重启 Mac 后移除。") }
        else { message = String(localized: "首次启用需要在系统设置中允许相机扩展。") }
        done()
    }

    private var approvalText: String {
        String(localized: "请在「系统设置 → 通用 → 登录项与扩展 → 相机扩展」中允许 SideLens Camera。")
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        needsApproval = true
        message = approvalText
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        replacement.bundleVersion.compare(existing.bundleVersion, options: .numeric) == .orderedAscending ? .cancel : .replace
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        needsApproval = false
        upgrade = false
        if result == .completed {
            active = installing
            message = active ? String(localized: "扩展已启用，可以关闭这个窗口。") : String(localized: "已移除相机扩展。")
        } else {
            message = String(localized: "更改将在下次重启 Mac 后生效。")
        }
        done()
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        needsApproval = false
        let format = String(localized: "相机扩展操作失败 %lld\n%@")
        message = String(format: format, locale: Locale.current, Int64((error as NSError).code), error.localizedDescription)
        done()
    }
}
