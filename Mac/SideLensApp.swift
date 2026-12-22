import SwiftUI
import AppKit
import ServiceManagement

@main
struct SideLensApp: App {
    @NSApplicationDelegateAdaptor(SideLensAppDelegate.self) private var appDelegate
    @StateObject private var session = MacSession()
    @AppStorage("showInDock") private var showInDock = true

    var body: some Scene {
        Window("映伴", id: "control") {
            MacHome(session: session)
                .preferredColorScheme(.dark)
                .onAppear { appDelegate.session = session }
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("连接") {
                Button("断开 iPhone") { session.disconnect() }.disabled(!session.connected)
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("刷新设备") {
                    session.refreshDevices()
                    session.refreshDiscovery()
                }.keyboardShortcut("r")
                Divider()
                Toggle("在 Dock 中显示", isOn: $showInDock)
            }
        }
        MenuBarExtra {
            MenuControls(session: session, showInDock: $showInDock)
        } label: {
            Label("映伴", systemImage: session.connected ? "rectangle.connected.to.line.below" : "display")
        }
        .onChange(of: showInDock, initial: true) {
            appDelegate.showInDock = showInDock
        }
    }
}

@MainActor
final class SideLensAppDelegate: NSObject, NSApplicationDelegate {
    weak var session: MacSession?
    var showInDock = true { didSet { updateDock() } }

    private func updateDock() {
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        let window = NSApp.windows.first { $0.title == "映伴" && $0.isVisible }
        NSApp.setActivationPolicy(policy)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Launch Services can promote an accessory app when it is opened from Finder.
        DispatchQueue.main.async { self.updateDock() }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        updateDock()
        session?.refreshDevices()
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.wireless.endAll()
    }
}

private struct MenuControls: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var session: MacSession
    @Binding var showInDock: Bool

    var body: some View {
        Button("打开映伴") {
            openWindow(id: "control")
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                if let window = NSApp.windows.first(where: { $0.title == "映伴" }) {
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
        if session.connected {
            Divider()
            Toggle("副屏", isOn: Binding(get: { session.screenOn }, set: { $0 ? session.startScreen() : session.stopScreen() }))
            Toggle("摄像头", isOn: Binding(get: { session.camera }, set: { session.request(.camera, enable: $0) }))
                .disabled(session.requested != nil)
            Toggle("麦克风", isOn: Binding(get: { session.microphone }, set: { session.request(.mic, enable: $0) }))
                .disabled(session.requested != nil)
            Divider()
            Button("断开 iPhone") { session.disconnect() }
        }
        Divider()
        Toggle("在 Dock 中显示", isOn: $showInDock)
        Button("退出映伴") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

private struct MacHome: View {
    @ObservedObject var session: MacSession
    @State private var help = false
    @State private var advanced = false
    @State private var adjustCamera = false
    @FocusState private var codeFocus: Bool

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                Identity()
                Spacer()
                ConnectionBadge(label: session.connected ? "\(session.transport.rawValue) 已连接" : session.busy ? "连接中" : "未连接",
                                active: session.connected)
                Button { help.toggle() } label: {
                    Image(systemName: "questionmark.circle").font(.system(size: 18)).foregroundStyle(Ink.muted)
                }
                .buttonStyle(.plain).help("使用说明与设备检查")
                .popover(isPresented: $help, arrowEdge: .bottom) { guide }
            }
            if session.connected { activeDevice } else { pairing }
            features
            if !session.message.isEmpty { feedback }
        }
        .foregroundStyle(.white)
        .font(.system(size: 14))
        .padding(.horizontal, 24).padding(.top, 13).padding(.bottom, 23)
        .frame(width: 458)
        .background(Ink.background.ignoresSafeArea())
        .tint(Ink.mint)
        .onChange(of: session.selected) {
            codeFocus = session.chosen != nil && session.requiresCode
        }
        .onChange(of: session.enterCode) {
            codeFocus = session.enterCode
        }
        .onChange(of: session.camera) {
            if !session.camera { adjustCamera = false }
        }
    }

    private var pairing: some View {
        VStack(spacing: 16) {
            TransportChoice(value: $session.transport).frame(width: 220).disabled(session.busy)
            if session.chosen == nil {
                PairingDiagram(wireless: session.transport == .wifi).frame(height: 126)
                    .background(RadialGradient(colors: [Ink.mint.opacity(0.085), .clear],
                                              center: .center, startRadius: 0, endRadius: 122))
                VStack(spacing: 7) {
                    Text(session.transport == .usb ? "用数据线连接 iPhone" : "正在寻找 iPhone")
                        .font(.system(size: 20, weight: .semibold))
                    Text(session.transport == .usb ? "解锁并信任这台 Mac，在手机上打开映伴。" : "让两台设备加入同一网络，在手机上选择 Wi-Fi。")
                        .foregroundStyle(Ink.muted).font(.system(size: 13)).multilineTextAlignment(.center)
                }
            } else {
                HStack(spacing: 11) {
                    Image(systemName: "iphone").font(.system(size: 27)).foregroundStyle(Ink.mint)
                    if session.devices.count > 1 {
                        Picker("iPhone", selection: $session.selected) {
                            ForEach(session.devices) { device in Text(device.title).tag(device.id) }
                        }.labelsHidden().disabled(session.busy)
                    } else {
                        Text(session.chosen?.title ?? "iPhone").font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    }
                    Spacer()
                    if session.busy { ProgressView().controlSize(.small) }
                }
                if session.remembered != nil {
                    HStack {
                        Label("已配对", systemImage: "checkmark.shield.fill").foregroundStyle(Ink.mint)
                        Spacer()
                        Button(session.enterCode ? "使用已保存的配对" : "改用配对码") {
                            session.enterCode.toggle()
                            session.code = ""
                        }.buttonStyle(.plain).disabled(session.busy)
                    }.font(.system(size: 13))
                }
                if session.requiresCode {
                    TextField("输入 iPhone 上的 8 位配对码", text: $session.code)
                        .textFieldStyle(.plain).font(.system(size: 16, design: .monospaced))
                        .padding(11).background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 10))
                        .focused($codeFocus).disabled(session.busy)
                        .onChange(of: session.code) { _, value in
                            session.code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(8))
                        }
                        .onSubmit { session.connect() }
                }
                if session.busy {
                    Button("取消连接") { session.disconnect() }.buttonStyle(.plain).foregroundStyle(Ink.muted)
                } else {
                    Button { session.connect() } label: {
                        Text("连接 iPhone").font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity)
                            .frame(height: 40).foregroundStyle(Ink.background)
                            .background(Ink.mint.opacity(session.canConnect ? 1 : 0.35), in: Capsule())
                    }.buttonStyle(.plain).disabled(!session.canConnect).keyboardShortcut(.defaultAction)
                    Text("连接后先开启副屏，摄像头和麦克风按需打开。")
                        .font(.system(size: 12)).foregroundStyle(Ink.muted)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(LinearGradient(colors: [Color(red:0.075,green:0.14,blue:0.16), Ink.panel],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(Ink.rule))
    }

    private var activeDevice: some View {
        VStack(spacing: 14) {
            HStack(spacing: 11) {
                Image(systemName: "iphone").font(.system(size: 23)).foregroundStyle(Ink.mint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.peer).font(.system(size: 16, weight: .medium)).lineLimit(1)
                    Text(session.directAccess ? "相机和麦克风可直接开启" : "开启相机和麦克风需手机确认")
                        .font(.system(size: 12)).foregroundStyle(session.directAccess ? Ink.mint : Ink.muted)
                }.help("点 iPhone 左上角的连接状态，在「已配对的 Mac」中更改授权")
                Spacer()
                Button("断开") { session.disconnect() }.buttonStyle(.plain)
                    .foregroundStyle(Ink.muted).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.white.opacity(0.07), in: Capsule())
            }
            if session.camera {
                VideoPreview(surface: session.preview)
                    .frame(height: 195)
                    .background(.black).clipShape(RoundedRectangle(cornerRadius: 15))
                    .overlay(alignment: .bottomTrailing) {
                        Button { session.flip() } label: {
                            Image(systemName: "camera.rotate").frame(width: 32, height: 32)
                                .background(.black.opacity(0.6), in: Circle())
                        }.buttonStyle(.plain).help("切换前后镜头").padding(10)
                    }
            }
        }
    }

    private var features: some View {
        VStack(spacing: 0) {
            row(icon: "display", color: Ink.mint, label: "副屏",
                detail: session.screenOn ? "\(session.settings.mode.rawValue)  ·  \(session.desktopInfo)" : session.settings.mode == .extend ? "可拖入窗口" : "同步 Mac 屏幕",
                enabled: session.screenOn, action: { $0 ? session.startScreen() : session.stopScreen() }) {
                HStack(spacing: 6) {
                    Picker("显示方式", selection: $session.settings.mode) {
                        ForEach(DesktopMode.allCases) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 112)
                    Button { advanced.toggle() } label: {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 14))
                            .foregroundStyle(Ink.muted).frame(width: 22, height: 25).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("选择显示器、画质与帧率").accessibilityLabel("副屏设置")
                        .popover(isPresented: $advanced) { displaySettings }
                }
            }
            rule
            row(icon: "video", color: Ink.ice, label: "摄像头", detail: cameraDetail, enabled: session.camera,
                action: { session.request(.camera, enable: $0) }) {
                outputMenu(.camera)
                Button { adjustCamera.toggle() } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 14))
                        .foregroundStyle(session.camera ? Ink.ice : Ink.muted)
                        .frame(width: 22, height: 25).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!session.camera)
                    .help("缩放、曝光补偿与对焦锁定").accessibilityLabel("镜头设置")
                    .popover(isPresented: $adjustCamera) { lensSettings }
            }
            rule
            row(icon: "mic", color: Ink.amber, label: "麦克风", detail: micDetail, enabled: session.microphone,
                action: { session.request(.mic, enable: $0) }) {
                if session.microphone {
                    MicrophoneActivity(meter: session.micMeter).frame(width: 48)
                }
                outputMenu(.mic)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    Button { session.muted.toggle() } label: {
                        Image(systemName: session.muted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(session.muted ? Ink.amber : Ink.muted)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain).accessibilityLabel(session.muted ? "取消静音" : "静音")
                    .help(session.muted ? "取消静音，恢复设定的增益" : "静音并保留增益")
                    Slider(value: $session.gainDB, in: Sound.gainDB, step: 1)
                        .tint(Ink.amber).accessibilityLabel("麦克风增益")
                        .accessibilityValue(Sound.gainText(session.gainDB))
                    Menu {
                        Button("人声推荐  +26 dB") { session.gainDB = Sound.voiceDB }
                        Divider()
                        ForEach([-24, -12, -6, 0, 6, 12, 18, 24, 30, 36], id: \.self) { db in
                            Button(Sound.gainText(Float(db))) { session.gainDB = Float(db) }
                        }
                    } label: {
                        Text(Sound.gainText(session.gainDB)).monospacedDigit()
                    }
                    .menuStyle(.borderlessButton).frame(width: 80).accessibilityLabel("增益预设")
                    Button { session.gainDB = 0 } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.plain).help("恢复到 0 dB").accessibilityLabel("复位增益")
                }
                HStack(spacing: 10) {
                    Text("采样率").foregroundStyle(Ink.muted)
                    Picker("采样率", selection: Binding(get: { session.preferredRate }, set: session.chooseRate)) {
                        ForEach(MicrophoneRate.allCases) { rate in
                            Text(rate.label).tag(rate)
                                .disabled(!session.usesUSBMicrophone && !session.supportedRates.contains(rate))
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 192)
                        .disabled(session.actualRate == nil || session.microphone || session.requested == .mic || session.changingRate)
                    Spacer(minLength: 0)
                    if session.microphone {
                        MicrophonePeak(meter: session.micMeter)
                    }
                }
                Text(rateStatus).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12)).padding(.leading, 28).padding(.trailing, 20).padding(.bottom, 15)
        }
        .background(Ink.panel, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Ink.rule))
    }

    private var rateStatus: String {
        guard let actual = session.actualRate else { return "选择在线的输出设备后可设置采样率" }
        if session.changingRate { return "正在切换采样率" }
        let label = MicrophoneRate(rawValue: actual)?.label ?? "\(actual) Hz"
        var status = "实际输出 " + label
        if let phone = session.phoneRate, phone != actual {
            status += " · 手机 \(phone) Hz"
        }
        if !session.supportedRates.contains(.studio) && session.preferredRate == .studio {
            status += " · 48 kHz 请在「输出」选支持的设备"
        } else if session.microphone {
            status += " · 关闭麦克风后可切换采样率"
        } else if session.usesUSBMicrophone {
            status += " · 开启收音时向 iPhone 请求所选采样率"
        }
        return status
    }

    private var lensSettings: some View {
        let lens = Binding(get: { session.lens }, set: session.setLens)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("镜头设置").font(.headline)
                Spacer()
                Button("复位") { session.setLens(LensSettings()) }
            }
            Picker("镜头", selection: Binding(get: { session.front }, set: {
                if $0 != session.front { session.flip() }
            })) {
                Text("前置").tag(true)
                Text("后置").tag(false)
            }.pickerStyle(.segmented)
            HStack {
                Slider(value: lens.zoom, in: 1...3, step: 0.1) { Text("缩放") }
                    .accessibilityLabel("缩放")
                Text("\(session.lens.zoom, specifier: "%.1f")×").frame(width: 44, alignment: .trailing)
            }
            HStack {
                Slider(value: lens.exposure, in: -2...2, step: 0.1) { Text("曝光补偿") }
                    .accessibilityLabel("曝光补偿")
                Text("\(session.lens.exposure, specifier: "%+.1f")").frame(width: 44, alignment: .trailing)
            }
            Toggle("锁定对焦和曝光", isOn: lens.locked).toggleStyle(.switch)
                .accessibilityLabel("锁定对焦和曝光")
        }.monospacedDigit().padding(20).frame(width: 320)
    }

    private func outputMenu(_ sensor: Sensor) -> some View {
        let isVideo = sensor == .camera
        let current = isVideo ? session.cameraID : session.microphoneID
        let title = isVideo ? "摄像头输出" : "麦克风输出"
        return Menu {
            Picker(title, selection: Binding(get: { current }, set: { id in
                if isVideo { session.selectCamera(id) } else { session.selectMicrophone(id) }
            })) {
                if isVideo {
                    if !session.cameras.contains(where: { $0.id == SideLensCamera.uid }) {
                        Text("SideLens Camera · 待启用").tag(SideLensCamera.uid)
                    }
                    if session.cameraDestination == nil && current != SideLensCamera.uid {
                        Text("所选摄像头已离线").tag(current).disabled(true)
                    }
                    ForEach(session.cameras) { device in Text(device.name).tag(device.id) }
                } else {
                    Text(session.usbAudioAvailable ? "iPhone · USB 直连" : "iPhone · USB 直连（待启用）")
                        .tag(MicrophoneOutput.usbRouteID)
                        .disabled(!session.canUseUSBMicrophone && !session.usesUSBMicrophone)
                    if !session.microphones.contains(where: { $0.id == MicrophoneOutput.uid }) {
                        Text("SideLens Mic 2ch · 待载入").tag(MicrophoneOutput.uid)
                    }
                    if session.micDestination == nil && current != MicrophoneOutput.uid && !session.usesUSBMicrophone {
                        Text("所选麦克风已离线").tag(current).disabled(true)
                    }
                    ForEach(session.microphones) { device in
                        let rate = MicrophoneOutput.sampleRate(device.objectID).flatMap(MicrophoneRate.init(rawValue:))
                        Text(device.name + (rate.map { " · " + $0.label } ?? "")).tag(device.id)
                    }
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("刷新设备") { session.refreshDevices() }
            if isVideo {
                Button("管理映伴相机…") { session.openCameraManager() }
            } else {
                Button("设置 iPhone USB 音频…") { session.openAudioSetup() }
            }
        } label: {
            HStack(spacing: 5) {
                Text("输出")
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.white.opacity(0.07), in: Capsule())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(title).accessibilityLabel(title)
    }

    private var cameraDetail: String {
        if session.requested == .camera { return session.directAccess || session.camera ? "正在切换" : "等待 iPhone 确认" }
        if session.cameraLive { return "\(session.cameraName) · 已输出" }
        if session.cameraDestination == nil {
            return session.camera ? "仅预览 · 请选可用设备" : "\(session.cameraName) · 未启用"
        }
        if session.camera { return "仅预览 · 尚未输出" }
        return session.cameraName
    }

    private var micDetail: String {
        if session.requested == .mic { return session.directAccess || session.microphone ? "正在切换" : "等待 iPhone 确认" }
        if session.microphone && session.muted { return "已静音 · " + session.microphoneName }
        if session.usesUSBMicrophone {
            if session.micLive { return "iPhone · USB 直连中" }
            return session.canUseUSBMicrophone ? session.microphoneName : session.usbAudioHelp
        }
        if session.micLive { return "\(session.microphoneName) · 已输出" }
        if session.microphone { return "手机收音中 · 尚未输出" }
        return session.micDestination == nil ? "\(session.microphoneName) · 未载入" : session.microphoneName
    }

    private var rule: some View { Rectangle().fill(Ink.rule).frame(height: 1).padding(.leading, 65) }

    private func row<Content: View>(icon: String, color: Color, label: String, detail: String, enabled: Bool,
                                    action: @escaping (Bool) -> Void,
                                    @ViewBuilder extra: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium))
                .foregroundStyle(color).frame(width: 37, height: 37)
                .background(color.opacity(0.105), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 15, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(Ink.muted)
                    .lineLimit(2).minimumScaleFactor(0.9).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            extra()
            Toggle(label, isOn: Binding(get: { enabled }, set: action)).labelsHidden()
                .toggleStyle(.switch).controlSize(.small)
                .disabled(!session.connected || (icon != "display" && session.requested != nil))
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private var displaySettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("副屏设置").font(.headline)
            if session.settings.mode == .mirror {
                Picker("镜像来源", selection: $session.settings.source) {
                    ForEach(session.displays, id: \.id) { item in Text(item.name).tag(item.id) }
                }
            } else {
                Toggle("放大桌面文字", isOn: $session.settings.largeText)
                Button("排列显示器…") { session.openDisplays() }
            }
            Picker("目标帧率", selection: $session.settings.fps) {
                ForEach([30, 60, 120], id: \.self) { Text("\($0)").tag($0) }
            }.pickerStyle(.segmented)
            Picker("画质", selection: $session.settings.quality) {
                ForEach(StreamQuality.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if session.screenOn {
                let options = session.settings.constrained(to: session.capabilities)
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(session.codec) · 目标 \(options.fps) fps · \(options.quality.bitrate / 1_000_000) Mbps")
                    PlaybackActivity(meter: session.playback)
                    Text("每 5 秒更新。桌面静止时按需发送，收帧间隔会变长。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.font(.caption).monospacedDigit()
            }
            if session.transport == .wifi {
                Divider()
                WirelessSettings(mode: session.wireless)
            }
        }
        .padding(20).frame(width: 320)
    }

    private var feedback: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "info.circle").foregroundStyle(Ink.amber)
            Text(session.message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 5)
            if session.connected && !session.permission {
                Button("打开设置") { session.openPrivacy() }.buttonStyle(.link)
            }
            Button { session.message = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
        }.foregroundStyle(Ink.muted)
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("如何使用映伴").font(.headline)
            Text("USB 或 Wi-Fi 配对一次即可。轻点手机左上角的连接状态，可允许这台 Mac 直接开启相机和麦克风。")
            Text("副屏可在系统设置里排列。轻点主画面显示控制栏。轻点小窗交换画面，拖动小窗可移到四角。隐藏小窗后两路仍会传输。")
            Text("点「输出」选择设备。在会议软件或 OBS 中选择对应的输入。")
            Text("USB 直连收音需先在「音频 MIDI 设置」启用 iPhone，再连接映伴。手机播放的其他声音也可能传给 Mac。启用或停用后请核对默认输入。")
            Divider()
            Label(session.cameraName, systemImage: session.cameraDestination != nil ? "checkmark.circle.fill" : "exclamationmark.circle")
            if session.cameraID == CameraSink.obsUID {
                Text("使用 OBS Virtual Camera 时请关闭 OBS 自己的虚拟摄像头输出。两边同时使用时，映伴请选 SideLens Camera。").foregroundStyle(Ink.amber)
            } else if session.cameraID == SideLensCamera.uid && session.cameraDestination == nil {
                Button("启用映伴相机…") { session.openCameraManager() }
            }
            Label(session.microphoneName, systemImage: (session.usesUSBMicrophone ? session.canUseUSBMicrophone : session.micDestination != nil) ? "checkmark.circle.fill" : "exclamationmark.circle")
            if session.microphoneID == MicrophoneOutput.uid && session.micDestination == nil {
                Text("安装专用麦克风驱动，待下次重启 Mac 后刷新设备，或选择其他虚拟音频设备。").foregroundStyle(Ink.amber)
            }
            HStack {
                Button("刷新设备") { session.refreshDevices() }
                Button("录屏权限…") { session.openPrivacy() }
            }
        }
        .font(.system(size: 13)).lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(22).frame(width: 318).onAppear { session.refreshDevices() }
    }
}

private struct WirelessSettings: View {
    @ObservedObject var mode: WirelessSmoothMode

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("无线流畅模式", isOn: Binding(get: { mode.enabled }, set: mode.setEnabled))
                .disabled(mode.status != .enabled && !mode.enabled)
            Text(mode.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if mode.status == .requiresApproval {
                    Button("前往批准") { mode.openApproval() }
                }
                if mode.status == .enabled || mode.status == .requiresApproval {
                    Button("移除助手") { mode.remove() }.disabled(!mode.canRemove)
                } else {
                    Button("安装无线助手") { mode.install() }.disabled(!mode.canRegister)
                }
            }.controlSize(.small)
        }.onAppear { mode.refresh() }
    }
}

private struct MicrophonePeak: View {
    @ObservedObject var meter: MicrophoneMeter
    var body: some View {
        let db = 40 * log10(meter.level)
        return Text(db < -90 ? "−∞ dBFS" : String(format: "%.0f dBFS", db))
            .monospacedDigit().foregroundStyle(db > -3 ? Ink.amber : Ink.muted)
            .help("麦克风输出峰值，接近 0 dBFS 时请降低增益")
    }
}

private struct MicrophoneActivity: View {
    @ObservedObject var meter: MicrophoneMeter
    var body: some View { LevelBar(value: meter.level) }
}

private struct PlaybackActivity: View {
    @ObservedObject var meter: PlaybackMeter
    var body: some View {
        if let stats = meter.latest {
            if let submitted = stats.pipFrames {
                Text(String(format: "手机实收 %.1f · 画中画提交 %.1f fps", stats.received, Double(submitted) / stats.elapsed))
            } else {
                Text(String(format: "手机实收 %.1f · 显示 %.1f fps", stats.received, stats.displayed))
            }
            Text(String(format: "收帧间隔 P95 %.1f ms · 超过 50 ms 共 %d 次", stats.p95, stats.stalls))
        }
    }
}
