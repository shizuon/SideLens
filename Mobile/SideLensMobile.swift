import SwiftUI

@main
struct SideLensMobile: App {
    @StateObject private var phone = PhoneSession()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneHome(phone: phone)
                .preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                    phone.powerChanged()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                    phone.disconnect()
                }
                .onChange(of: phase, initial: true) { _, current in
                    if current == .active { phone.activate() }
                    if current == .background { phone.suspend() }
                }
        }
    }
}

private struct PhoneHome: View {
    @ObservedObject var phone: PhoneSession
    @Environment(\.displayScale) private var scale
    @State private var showControls = true
    @State private var showLens = false
    @State private var showPairings = false
    @State private var hide: Task<Void, Never>?
    @State private var showInset = true
    @State private var cameraPrimary = false
    @GestureState private var drag = CGSize.zero
    @AppStorage("edgeToEdge") private var fillScreen = true
    @State private var top = true
    @State private var trailing = true

    private var floatingLayout: FloatingLayout {
        FloatingLayout(cameraPrimary: cameraPrimary, showInset: showInset, top: top, trailing: trailing, fillCamera: fillScreen)
    }

    private var confirmTitle: LocalizedStringKey {
        switch phone.confirm {
        case .some(.camera): "允许 Mac 使用摄像头？"
        case .some(.mic): "允许 Mac 使用麦克风？"
        case .none: "允许 Mac 使用设备？"
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            let screen = CGSize(width: (proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing) * scale,
                                height: (proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom) * scale)
            ZStack {
                Ink.background.ignoresSafeArea()
                if phone.connected {
                    stage(wide: wide, content: proxy.size, insets: proxy.safeAreaInsets)
                } else {
                    pairing(wide: wide)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onChange(of: screen, initial: true) { _, pixels in phone.updateSize(pixels) }
        }
        .statusBarHidden(phone.connected)
        .persistentSystemOverlays(phone.connected && !showControls ? .hidden : .automatic)
        .foregroundStyle(.white)
        .tint(Ink.mint)
        .sheet(isPresented: $showPairings, onDismiss: scheduleHide) {
            PairedMacs(phone: phone)
                .preferredColorScheme(.dark)
                .presentationDetents([.medium, .large])
        }
        .onChange(of: floatingLayout) { _, value in phone.changeLayout(value) }
        .onChange(of: phone.connected) {
            showControls = true
            showLens = false
            showInset = true
            cameraPrimary = false
            scheduleHide()
        }
        .onChange(of: phone.hasDesktop) {
            if !phone.hasDesktop { cameraPrimary = false; showInset = true }
            scheduleHide()
        }
        .onChange(of: phone.camera) {
            if !phone.camera { showLens = false }
            showInset = true
            cameraPrimary = false
            scheduleHide()
        }
        .onChange(of: phone.error) {
            if !phone.error.isEmpty { showControls = true }
        }
        .alert(confirmTitle, isPresented:
            Binding(get: { phone.confirm != nil }, set: { if !$0 { phone.confirm = nil } }),
            presenting: phone.confirm) { sensor in
                Button("暂不开启", role: .cancel) { phone.decline() }
                Button("允许") { phone.toggle(sensor) }
            } message: { sensor in
                if sensor == .mic && phone.micRoute == .usb {
                    Text("iPhone 麦克风将通过 USB 直接送入 Mac。其他播放声音也可能传出。画中画期间会继续收音。")
                } else if sensor == .mic {
                    Text("这次连接会把声音传给 Mac。画中画期间会继续传输，可随时关闭。")
                } else {
                    Text("这次连接会把相机画面传给 Mac。画中画期间会继续传输，可随时关闭。")
                }
            }
    }

    @ViewBuilder private func pairing(wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 24))
        VStack(spacing: wide ? 12 : 24) {
            HStack {
                Identity(size: wide ? 30 : 36)
                Spacer()
                if !phone.pairings.devices.isEmpty {
                    Button("已配对的 Mac") { showPairings = true }
                        .font(.system(size: 13, weight: .medium))
                }
                ConnectionBadge(label: phone.waiting ? String(localized: "等待 Mac") : String(localized: "准备中"), active: phone.waiting)
            }
            Spacer(minLength: 0)
            layout {
                PairingDiagram(wireless: phone.transport == .wifi)
                    .frame(maxWidth: wide ? 266 : 310, maxHeight: wide ? 148 : 182)
                    .background(RadialGradient(colors: [Ink.mint.opacity(0.095), .clear],
                                               center: .center, startRadius: 4, endRadius: 155))
                VStack(spacing: wide ? 12 : 18) {
                    TransportChoice(value: $phone.transport).frame(maxWidth: 246)
                    if phone.transport == .usb {
                        VStack(spacing: 9) {
                            Text("用数据线连接 Mac").font(.system(size: wide ? 21 : 25, weight: .semibold))
                            Text("解锁并信任这台 Mac，\n在 Mac 的映伴中点「连接 iPhone」。")
                                .multilineTextAlignment(.center).lineSpacing(4).font(.system(size: 15)).foregroundStyle(Ink.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        VStack(spacing: 7) {
                            Text("在 Mac 上输入配对码").foregroundStyle(Ink.muted).font(.system(size: 15))
                            let code = phone.code
                            Text(String(code.prefix(4)) + " " + String(code.suffix(4)))
                                .font(.system(size: 33, weight: .medium, design: .monospaced))
                                .foregroundStyle(Ink.mint).privacySensitive()
                            Text(phone.pairings.devices.isEmpty ? LocalizedStringKey("请连接同一局域网") : LocalizedStringKey("已配对的 Mac 可直接连接")).font(.footnote).foregroundStyle(Ink.muted)
                        }
                    }
                }
                .frame(maxWidth: 366)
            }
            Spacer(minLength: 0)
            if !phone.error.isEmpty {
                notice
            } else {
                Label("摄像头和麦克风默认关闭", systemImage: "lock")
                    .font(.system(size: 13)).foregroundStyle(Ink.muted).padding(.bottom, wide ? 0 : 12)
            }
        }
        .frame(maxWidth: wide ? 750 : 460)
        .padding(.horizontal, wide ? 24 : 25).padding(.vertical, wide ? 10 : 22)
    }

    private func stage(wide: Bool, content: CGSize, insets: EdgeInsets) -> some View {
        let width = content.width + (fillScreen ? insets.leading + insets.trailing : 0)
        let height = content.height + (fillScreen ? insets.top + insets.bottom : 0)
        let offsetX = fillScreen ? (insets.trailing - insets.leading) / 2 : 0
        let offsetY = fillScreen ? (insets.bottom - insets.top) / 2 : 0
        return ZStack {
            Color.black.ignoresSafeArea()
            let both = phone.hasDesktop && phone.camera
            let mainCamera = phone.camera && (!phone.hasDesktop || cameraPrimary)
            if phone.hasDesktop && (!mainCamera || showInset) {
                layer(camera: false, inset: mainCamera, wide: wide, content: content,
                      size: CGSize(width: width, height: height), offset: CGSize(width: offsetX, height: offsetY))
            }
            if phone.camera && (mainCamera || showInset) {
                layer(camera: true, inset: !mainCamera, wide: wide, content: content,
                      size: CGSize(width: width, height: height), offset: CGSize(width: offsetX, height: offsetY))
            }
            if !phone.hasDesktop && !phone.camera {
                VStack(spacing: 14) {
                    Image(systemName: phone.mic ? "waveform" : "display")
                        .font(.system(size: 42, weight: .light)).foregroundStyle(Ink.mint)
                    Text(phone.mic ? LocalizedStringKey("正在收音") : (phone.screenOn ? LocalizedStringKey("等待 Mac 画面") : LocalizedStringKey("副屏已关闭")))
                        .font(.headline)
                    if phone.mic { LevelBar(value: phone.level).frame(width: 155) }
                    else { Text("轻点下方按钮选择功能").font(.subheadline).foregroundStyle(Ink.muted) }
                }
            }
            if both && showInset {
                let isCamera = !mainCamera
                let size = insetSize(camera: isCamera, wide: wide)
                Color.clear.frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { exchange() }
                    .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .named("stage"))
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { gesture in
                            withAnimation(.snappy) {
                                trailing = gesture.location.x >= content.width / 2
                                top = gesture.location.y < content.height / 2
                            }
                            scheduleHide()
                        })
                    .position(insetCenter(size: size, content: content))
                    .accessibilityElement()
                    .accessibilityLabel(isCamera ? LocalizedStringKey("相机小窗") : LocalizedStringKey("桌面小窗"))
                    .accessibilityHint("轻点与主画面交换，拖动可移到四角")
                    .accessibilityAddTraits(.isButton)
                    .zIndex(2)
            }
            if showControls || showLens || !phone.error.isEmpty {
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Button {
                            hide?.cancel()
                            showPairings = true
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: phone.directAccess ? "checkmark.shield.fill" : "lock.fill")
                                    .foregroundStyle(Ink.mint)
                                Text(phone.title.isEmpty ? phone.transport.rawValue : phone.transport.rawValue + " " + phone.title)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 12).frame(height: 40).background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain).accessibilityLabel("已配对的 Mac")
                        Spacer()
                        if phone.hasDesktop && phone.camera {
                            quick("arrow.left.arrow.right", "交换主画面与小窗") { exchange() }
                            quick(showInset ? "rectangle.inset.bottomright.filled" : "rectangle.dashed",
                                  showInset ? LocalizedStringKey("隐藏小窗") : LocalizedStringKey("显示小窗")) {
                                showInset.toggle()
                            }
                        }
                        if phone.hasDesktop || phone.camera {
                            if StreamPicture.supported {
                                quick(phone.pictureActive ? "pip.exit" : "pip.enter",
                                      phone.pictureActive ? LocalizedStringKey("退出画中画") : LocalizedStringKey("开启画中画")) {
                                    phone.togglePicture(floatingLayout)
                                }
                                .disabled(phone.picturePreparing || phone.pending != nil)
                            }
                            quick(fillScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                  fillScreen ? LocalizedStringKey("避开灵动岛") : LocalizedStringKey("铺满可用屏幕")) { fillScreen.toggle() }
                        }
                        quick("xmark", "结束连接") { phone.disconnect() }
                    }
                    Spacer(minLength: 0)
                    if !phone.error.isEmpty { notice }
                    if showLens && phone.camera { lens }
                    controls(wide: wide)
                }
                .padding(.horizontal, 14).padding(.top, wide ? 10 : 7).padding(.bottom, 10)
                .transition(.opacity)
                .zIndex(3)
            }
        }
        .frame(width: content.width, height: content.height)
        .coordinateSpace(name: "stage")
    }

    private func insetSize(camera: Bool, wide: Bool) -> CGSize {
        let buffer = camera ? phone.preview.image : phone.monitor.image
        let aspect = buffer.map { CGFloat(CVPixelBufferGetWidth($0)) / CGFloat(CVPixelBufferGetHeight($0)) }
            ?? (wide ? CGFloat(16) / 9 : CGFloat(9) / 16)
        let length: CGFloat = wide ? 160 : 168
        return CGSize(width: length * min(1, aspect), height: length / max(1, aspect))
    }

    private func insetCenter(size: CGSize, content: CGSize) -> CGPoint {
        let x = 12 + size.width / 2
        let y = size.height / 2
        let upper = (showControls ? 60 : 12) + y
        let lower = content.height - (showControls ? 92 : 12) - y
        return CGPoint(x: min(content.width - x, max(x, (trailing ? content.width - x : x) + drag.width)),
                       y: min(max(upper, lower), max(upper, (top ? upper : lower) + drag.height)))
    }

    // A surface keeps one Metal view while it moves between the two positions.
    private func layer(camera: Bool, inset: Bool, wide: Bool, content: CGSize, size: CGSize, offset: CGSize) -> some View {
        let frame = inset ? insetSize(camera: camera, wide: wide) : size
        let center = inset ? insetCenter(size: frame, content: content) :
            CGPoint(x: content.width / 2 + offset.width, y: content.height / 2 + offset.height)
        return VideoPreview(surface: camera ? phone.preview : phone.monitor, fill: camera && !inset && fillScreen)
            .frame(width: frame.width, height: frame.height)
            .clipShape(RoundedRectangle(cornerRadius: inset ? 13 : 0))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(inset ? 0.3 : 0)))
            .shadow(color: .black.opacity(inset ? 0.35 : 0), radius: 10)
            .contentShape(Rectangle())
            .onTapGesture {
                showLens = false
                withAnimation(.easeOut(duration: 0.18)) { showControls.toggle() }
                scheduleHide()
            }
            .position(center)
            .zIndex(inset ? 1 : 0)
    }

    private func exchange() {
        cameraPrimary.toggle()
        scheduleHide()
    }

    private func quick(_ icon: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button { action(); scheduleHide() } label: {
            Image(systemName: icon).font(.system(size: 16, weight: .medium))
                .frame(width: 42, height: 42).background(.ultraThinMaterial, in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(title)
    }

    private var notice: some View {
        HStack(spacing: 12) {
            Text(phone.error).font(.system(size: 13)).foregroundStyle(Ink.amber)
            Spacer(minLength: 4)
            Button(phone.connected || phone.waiting ? LocalizedStringKey("知道了") : LocalizedStringKey("重试")) {
                if !phone.connected && !phone.waiting { phone.listen() }
                phone.error = ""
                scheduleHide()
            }.font(.system(size: 14, weight: .medium))
        }.padding(14).background(Ink.panel, in: RoundedRectangle(cornerRadius: 15))
    }

    private func controls(wide: Bool) -> some View {
        HStack(spacing: wide ? 12 : 5) {
            channel("display", "副屏", phone.screenOn, Ink.mint) { phone.requestDisplay() }
            channel(phone.camera ? "video.fill" : "video.slash", "相机", phone.camera, Ink.ice) { phone.toggle(.camera) }
                .disabled(phone.pending != nil)
            channel(phone.mic ? "mic.fill" : "mic.slash",
                    phone.micRoute == .usb ? LocalizedStringKey("USB 收音") : LocalizedStringKey("麦克风"),
                    phone.mic, Ink.amber) { phone.toggle(.mic) }
                .disabled(phone.pending != nil)
                .overlay(alignment: .bottom) {
                    if phone.mic { LevelBar(value: phone.level).frame(width: 38).padding(.bottom, 4) }
                }
            if phone.camera {
                Divider().frame(height: 24)
                channel("camera.rotate", "翻转", false, .white) { phone.flip() }
                channel("slider.horizontal.3", "调节", showLens, Ink.ice) { showLens.toggle() }
            }
        }
        .padding(7).background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Ink.rule))
    }

    private func channel(_ icon: String, _ title: LocalizedStringKey, _ enabled: Bool, _ color: Color,
                         _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(height: 21)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(enabled ? color : .white.opacity(0.82))
            .frame(minWidth: 45, maxWidth: 63, minHeight: 55)
            .background(enabled ? color.opacity(0.16) : .clear, in: Capsule())
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(enabled ? LocalizedStringKey("开启") : LocalizedStringKey("关闭"))
    }

    private var lens: some View {
        let settings = Binding(get: { phone.lens }, set: phone.setLens)
        return VStack(spacing: 10) {
            HStack {
                Text("镜头").font(.headline)
                Spacer()
                Button(phone.lens.locked ? LocalizedStringKey("解除锁定") : LocalizedStringKey("锁定对焦和曝光")) { settings.locked.wrappedValue.toggle() }
                Button("复位") { phone.resetLens() }.padding(.leading, 9)
            }.font(.system(size: 14))
            HStack {
                Image(systemName: "plus.magnifyingglass").frame(width: 22)
                Slider(value: settings.zoom, in: 1...3, step: 0.1).accessibilityLabel("缩放")
                Text("\(phone.lens.zoom, specifier: "%.1f")×").frame(width: 48)
            }
            HStack {
                Image(systemName: "sun.max").frame(width: 22)
                Slider(value: settings.exposure, in: -2...2, step: 0.1).accessibilityLabel("曝光补偿")
                Text("\(phone.lens.exposure, specifier: "%+.1f")").frame(width: 48)
            }
            Toggle("镜像翻转", isOn: settings.mirrored)
                .font(.system(size: 14))
                .tint(Ink.ice)
        }
        .monospacedDigit().font(.system(size: 13)).padding(16).frame(maxWidth: 360)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private func scheduleHide() {
        hide?.cancel()
        guard phone.hasDesktop || phone.camera else { showControls = true; return }
        guard showControls, !showLens, !showPairings else { return }
        hide = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, phone.error.isEmpty else { return }
            withAnimation(.easeOut(duration: 0.2)) { showControls = false }
        }
    }
}

private struct PairedMacs: View {
    @ObservedObject var phone: PhoneSession
    @Environment(\.dismiss) private var dismiss
    @State private var removing: Pairing?

    var body: some View {
        NavigationStack {
            List {
                if !phone.error.isEmpty {
                    Text(phone.error).foregroundStyle(Ink.amber)
                }
                ForEach(phone.pairings.devices) { mac in
                    Section {
                        HStack {
                            Label(mac.name, systemImage: "desktopcomputer")
                            Spacer()
                            if phone.currentMac == mac.id {
                                Text("已连接").font(.caption).foregroundStyle(Ink.mint)
                            }
                        }
                        Toggle("允许直接开启相机和麦克风", isOn: Binding(
                            get: { mac.directAccess },
                            set: { phone.setDirectAccess($0, for: mac.id) }
                        ))
                        Button("忘记这台 Mac", role: .destructive) { removing = mac }
                    } footer: {
                        Text("这台 Mac 可免输配对码。开启后，连接期间它可以直接打开相机和麦克风，包括画中画期间。关闭后，下次开启需要在手机上确认。")
                    }
                }
            }
            .navigationTitle("已配对的 Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .confirmationDialog("忘记这台 Mac？", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { mac in
                Button("忘记配对", role: .destructive) {
                    phone.forget(mac.id)
                    if phone.pairings.devices.isEmpty { dismiss() }
                }
            } message: { mac in
                Text("将移除对“\(mac.name)”的授权并断开它的连接，下次使用 Wi-Fi 需要重新配对。")
            }
        }
    }
}
