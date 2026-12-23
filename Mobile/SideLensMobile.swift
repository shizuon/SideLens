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
    @State private var insetArea = CGRect.zero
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
            Binding(get: { phone.confirm != nil }, set: { if !$0 && phone.confirm != nil { phone.confirm = nil } }),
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
        let safe = CGRect(origin: .zero, size: content)
        let full = CGRect(x: -insets.leading, y: -insets.top,
                          width: content.width + insets.leading + insets.trailing,
                          height: content.height + insets.top + insets.bottom)
        let main = fillScreen ? full : safe
        let both = phone.hasDesktop && phone.camera
        let mainCamera = phone.camera && (!phone.hasDesktop || cameraPrimary)
        let visible = showControls || showLens || !phone.error.isEmpty
        let area = visible ? insetArea : safe.insetBy(dx: 12, dy: 12)
        let inset = insetFrame(camera: !mainCamera, wide: wide, area: area)
        return ZStack {
            Color.black.ignoresSafeArea()
            if phone.hasDesktop && (!mainCamera || showInset) {
                layer(camera: false, inset: mainCamera, frame: mainCamera ? inset : main)
            }
            if phone.camera && (mainCamera || showInset) {
                layer(camera: true, inset: !mainCamera, frame: mainCamera ? main : inset)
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
                Color.clear.frame(width: inset.width, height: inset.height)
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
                    .position(x: inset.midX, y: inset.midY)
                    .accessibilityElement()
                    .accessibilityLabel(isCamera ? LocalizedStringKey("相机小窗") : LocalizedStringKey("桌面小窗"))
                    .accessibilityHint("轻点与主画面交换，拖动可移到四角")
                    .accessibilityAddTraits(.isButton)
                    .zIndex(2)
            }
            if visible {
                let adjusting = showLens && phone.camera
                let sidePanel = wide && adjusting
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            hide?.cancel()
                            showPairings = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: phone.directAccess ? "checkmark.shield.fill" : "lock.fill")
                                    .foregroundStyle(Ink.mint)
                                Text(phone.title.isEmpty ? phone.transport.rawValue : phone.transport.rawValue + " " + phone.title)
                                    .lineLimit(1).minimumScaleFactor(0.85)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10).frame(height: 44)
                            .background(topBar).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("已配对的 Mac")
                        Spacer(minLength: 0)
                        if phone.hasDesktop || phone.camera {
                            HStack(spacing: 0) {
                                if both {
                                    quick("arrow.left.arrow.right", "交换主画面与小窗") { exchange() }
                                    quick(showInset ? "rectangle.inset.bottomright.filled" : "rectangle.dashed",
                                          showInset ? LocalizedStringKey("隐藏小窗") : LocalizedStringKey("显示小窗")) {
                                        showInset.toggle()
                                    }
                                }
                                if StreamPicture.supported {
                                    quick(phone.pictureActive ? "pip.exit" : "pip.enter",
                                          phone.pictureActive ? LocalizedStringKey("退出画中画") : LocalizedStringKey("开启画中画")) {
                                        phone.togglePicture(floatingLayout)
                                    }
                                    .disabled(phone.picturePreparing || phone.pending != nil)
                                }
                                if phone.camera || full != safe {
                                    quick(fillScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                          fillScreen ? LocalizedStringKey("完整显示画面") : LocalizedStringKey("铺满可用屏幕")) { fillScreen.toggle() }
                                }
                            }
                            .background(topBar)
                        }
                        quick("xmark", "结束连接") { phone.disconnect() }
                            .background(topBar.frame(width: 34))
                            .padding(.trailing, -5)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        if sidePanel && trailing { lens }
                        VStack(spacing: 10) {
                            Color.clear
                                .allowsHitTesting(false)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("stage")) } action: { insetArea = $0 }
                            if !phone.error.isEmpty { notice }
                        }
                        if sidePanel && !trailing { lens }
                    }
                    if adjusting && !sidePanel { lens }
                    controls
                }
                .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 8)
                .transition(.opacity)
                .zIndex(3)
            }
        }
        .frame(width: content.width, height: content.height)
        .coordinateSpace(name: "stage")
    }

    // Video and touch target share the free space between the actual controls.
    private func insetFrame(camera: Bool, wide: Bool, area: CGRect) -> CGRect {
        let buffer = camera ? phone.preview.image : phone.monitor.image
        let aspect = buffer.map { CGFloat(CVPixelBufferGetWidth($0)) / CGFloat(CVPixelBufferGetHeight($0)) }
            ?? (wide ? CGFloat(16) / 9 : CGFloat(9) / 16)
        let length: CGFloat = wide ? 136 : 144
        let height = min(length / max(1, aspect), area.height, area.width / aspect)
        let width = height * aspect
        let x = trailing ? area.maxX - width : area.minX
        let y = top ? area.minY : area.maxY - height
        return CGRect(x: min(area.maxX - width, max(area.minX, x + drag.width)),
                      y: min(area.maxY - height, max(area.minY, y + drag.height)),
                      width: width, height: height)
    }

    // A surface keeps one Metal view while it moves between the two positions.
    private func layer(camera: Bool, inset: Bool, frame: CGRect) -> some View {
        VideoPreview(surface: camera ? phone.preview : phone.monitor, fill: camera && !inset && fillScreen)
            .frame(width: frame.width, height: frame.height)
            .clipShape(RoundedRectangle(cornerRadius: inset ? 11 : 0))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(inset ? 0.3 : 0)))
            .shadow(color: .black.opacity(inset ? 0.35 : 0), radius: 10)
            .contentShape(Rectangle())
            .onTapGesture {
                showLens = false
                withAnimation(.easeOut(duration: 0.18)) { showControls.toggle() }
                scheduleHide()
            }
            .position(x: frame.midX, y: frame.midY)
            .zIndex(inset ? 1 : 0)
    }

    private func exchange() {
        cameraPrimary.toggle()
        scheduleHide()
    }

    private func controlBackground(_ shape: some Shape) -> some View {
        shape.fill(.ultraThinMaterial)
            .overlay(shape.fill(Ink.background.opacity(0.76)))
            .overlay(shape.stroke(Ink.rule))
    }

    private var topBar: some View {
        controlBackground(Capsule()).frame(height: 34)
    }

    private func quick(_ icon: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button { action(); scheduleHide() } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
    }

    private var notice: some View {
        HStack(spacing: 12) {
            Text(phone.error).font(.system(size: 13)).foregroundStyle(Ink.amber)
            Spacer(minLength: 4)
            Button {
                if !phone.connected && !phone.waiting { phone.listen() }
                phone.error = ""
                scheduleHide()
            } label: {
                Text(phone.connected || phone.waiting ? LocalizedStringKey("知道了") : LocalizedStringKey("重试"))
                    .font(.system(size: 14, weight: .medium)).fixedSize()
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Ink.panel, in: RoundedRectangle(cornerRadius: 15))
    }

    private var controls: some View {
        HStack(spacing: 2) {
            channel("display", "副屏", phone.screenOn, Ink.mint) { phone.requestDisplay() }
            channel(phone.camera ? "video.fill" : "video.slash", "相机", phone.camera, Ink.ice) { phone.toggle(.camera) }
                .disabled(phone.pending != nil)
            channel(phone.mic ? "mic.fill" : "mic.slash",
                    phone.micRoute == .usb ? LocalizedStringKey("USB 收音") : LocalizedStringKey("麦克风"),
                    phone.mic, Ink.amber) { phone.toggle(.mic) }
                .disabled(phone.pending != nil)
                .overlay(alignment: .bottom) {
                    if phone.mic {
                        LevelBar(value: phone.level).frame(width: 28)
                            .scaleEffect(x: 1, y: 0.65).allowsHitTesting(false)
                    }
                }
            if phone.camera {
                Divider().frame(height: 22).padding(.horizontal, 2)
                channel("camera.rotate", "翻转", false, .white) { phone.flip() }
                channel("slider.horizontal.3", "调节", showLens, Ink.ice) { showLens.toggle() }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(controlBackground(Capsule()))
    }

    private func channel(_ icon: String, _ title: LocalizedStringKey, _ enabled: Bool, _ color: Color,
                         _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 16, weight: .medium)).frame(height: 18)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
            }
            .foregroundStyle(enabled ? color : .white.opacity(0.85))
            .frame(minWidth: 44, maxWidth: 54, minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(enabled ? LocalizedStringKey("开启") : LocalizedStringKey("关闭"))
    }

    private var lens: some View {
        let settings = Binding(get: { phone.lens }, set: phone.setLens)
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "plus.magnifyingglass").frame(width: 18)
                    Slider(value: settings.zoom, in: 1...3, step: 0.1).accessibilityLabel("缩放")
                    Text("\(phone.lens.zoom, specifier: "%.1f")×").frame(width: 35, alignment: .trailing)
                }.frame(height: 44)
                HStack {
                    Image(systemName: "sun.max").frame(width: 18)
                    Slider(value: settings.exposure, in: -2...2, step: 0.1).accessibilityLabel("曝光补偿")
                    Text("\(phone.lens.exposure, specifier: "%+.1f")").frame(width: 35, alignment: .trailing)
                }.frame(height: 44)
            }
            .controlSize(.small)
            .monospacedDigit().padding(.horizontal, 13).padding(.top, 4)
            Divider().padding(.horizontal, 12)
            HStack(spacing: 3) {
                lensAction(phone.lens.locked ? "lock.fill" : "lock.open", "对焦曝光", active: phone.lens.locked) {
                    settings.locked.wrappedValue.toggle()
                }
                .accessibilityLabel(phone.lens.locked ? LocalizedStringKey("解除锁定") : LocalizedStringKey("锁定对焦和曝光"))
                lensAction("arrow.left.and.right.righttriangle.left.righttriangle.right", "镜像", active: phone.lens.mirrored) {
                    settings.mirrored.wrappedValue.toggle()
                }
                .accessibilityLabel("镜像翻转")
                lensAction("arrow.counterclockwise", "复位") { phone.resetLens() }
            }
            .padding(.horizontal, 4)
        }
        .font(.system(size: 12, weight: .medium)).frame(width: 252)
        .background(controlBackground(RoundedRectangle(cornerRadius: 16)))
        .accessibilityElement(children: .contain).accessibilityLabel("镜头")
    }

    private func lensAction(_ icon: String, _ title: LocalizedStringKey, active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title)
            }
            .foregroundStyle(active ? Ink.ice : .white)
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(active ? Ink.ice.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .frame(height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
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
