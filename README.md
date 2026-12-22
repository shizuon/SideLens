# 映伴 · SideLens

一部 iPhone 同时做 Mac 的扩展屏、摄像头和麦克风。Mac 负责连接和设置，手机负责取景、收音和显示。三路可以独立开关。

## 日常使用

1. 用能传数据的 Lightning 线把 iPhone 14 Pro Max 接到 Mac，解锁后按系统提示信任。在手机打开「映伴」，停在 USB 页。
2. 在 Mac 打开「应用程序 → 映伴」，点「连接 iPhone」。首次使用按提示允许录屏。默认是扩展桌面，可以把窗口拖到手机上。点「镜像」可以同步现有显示器。
3. 在 Mac 的「摄像头」和「麦克风」旁分别点「输出」，选择接收手机画面和声音的设备。想让 Mac 直接从 USB 接收 iPhone 麦克风，请先按下方的 [USB 直连收音](#usb-直连收音) 设置。
4. 轻点手机主画面叫出控制栏，点「相机」或「麦克风」即可开启。第一次需要授予 iOS 相应权限。从 Mac 请求开启时，手机会先请你确认。在会议软件或 OBS 里选择对应的输入。
5. 需要使用其他 App 时，先点右上角的「开启画中画」。收工时点「断开」，映伴会移除扩展屏并停止采集。

### 画面和小窗

- 同时打开摄像头和副屏后，轻点小窗或点顶部的 **⇄** 交换主画面。再点一次即可换回。
- 右上角小窗按钮负责隐藏和恢复。隐藏后仍可用 **⇄** 切换主画面。两路视频和麦克风继续工作。
- 拖动小窗可以吸附到四角。工具栏在几秒后收起，轻点主画面可以重新显示。
- 扩展模式默认铺到屏幕边缘。右上角的斜箭头可切换到避开灵动岛的显示范围。镜像模式保持来源比例，宽高比不同时两侧或上下会留黑。
- 相机的「翻转」用来切换前后镜头。「调节」可以变焦、补偿曝光、锁定对焦和曝光。前摄在手机上提供镜像预览。相机占主画面时，铺满模式会裁掉取景边缘，传给 Mac 的画面保留原始比例。

### 在其他 App 上方显示画中画

1. 连接后打开副屏或相机。需要收音时先开启麦克风。按需交换主画面、调整小窗位置，或隐藏次画面。
2. 轻点主画面，点右上角的「开启画中画」。小窗启动后，映伴会自动退到后台，回到 iPhone 主屏幕。如果系统保留了全屏界面，按提示上滑即可。未开启画中画时直接离开映伴会断开连接。
3. 只看副屏时，系统小窗可以暂停和继续播放。开启相机或麦克风后，小窗会保留主次画面布局，已开启的采集可继续传回 Mac。前摄镜像只用于本机预览。
4. 轻点系统小窗并选择返回全屏，或从主屏幕重新打开映伴，小窗会收起。回到全屏后可以控制镜头和布局。在其他 App 中关掉系统小窗会断开映伴。Mac 可以关闭正在使用的采集。要新开相机或麦克风，先回到映伴确认。

画中画需要 iPhone 系统支持。请保持小窗可见。锁屏、把小窗收进侧边或其他 App 占用镜头时，iOS 可能暂停相机，恢复后可在映伴重新开启。相机和收音独立处理。Mac 的「画中画提交」统计送入系统显示层的副屏帧数，全屏的「显示」统计 Metal 呈现回调。

### Mac 的副屏设置

点「副屏」旁的滑杆按钮。扩展模式可以放大文字或打开显示器排列，镜像模式可以指定来源。优先用清晰档读字，无线拥堵时可以换到均衡或流畅档。

| 画质 | 编码尺寸相对原画面 | 目标码率 |
| --- | --- | --- |
| 清晰 | 100% | 18 Mbps |
| 均衡 | 75% | 10 Mbps |
| 流畅 | 50% | 6 Mbps |

可选 30、60、120 fps。默认目标 120，按手机屏幕能力限制上限，低电量模式最高 60。回报每 5 秒更新一次。「实收」统计手机收到的视频帧，「显示」统计 Metal 成功呈现的桌面画面。隐藏桌面小窗后，显示数可降到零。收帧间隔 P95 表示 95% 的相邻帧间隔在该值以内。桌面静止时会减少传输，停顿次数适合在连续滚动时查看。

## 选择输出设备

映伴会分别记住两个菜单的选择。设备列表会自动更新，菜单里也有「刷新设备」。所选设备离线时，映伴会停止向它发送，保留原来的选择。虚拟设备可以在连接期间切换。切换 USB 直连收音前，先关掉麦克风。

### 独立摄像头

1. 解压 `SideLens-Camera.zip`，把 `SideLens Camera.app` 放入「应用程序」。在映伴中点「摄像头 → 输出 → 管理映伴相机…」，选择「启用相机」。
2. 按系统提示允许相机扩展。新版 macOS 的入口在「系统设置 → 通用 → 登录项与扩展 → 相机扩展」。启用后可以关闭管理窗口，保留应用。升级或移除扩展也在这个窗口操作。
3. 在映伴中选择 **SideLens Camera**，开启手机摄像头。独立相机提供 1920 × 1080、60 fps 的视频格式，竖屏取景保留完整画面。切走或断开时，仍在读取的应用会收到黑画面。

| 使用方式 | 映伴的摄像头输出 | 接收端设置 |
| --- | --- | --- |
| 直接开会 | SideLens Camera | 会议软件里选 SideLens Camera |
| 让 OBS 加字幕、叠图或切场景 | SideLens Camera | OBS 添加「视频采集设备」并选 SideLens Camera。启动 OBS 虚拟摄像头，会议软件里选 OBS Virtual Camera |
| 复用已安装的 OBS 扩展 | OBS Virtual Camera | 先停止 OBS 自己的虚拟摄像头输出，再在会议软件里选 OBS Virtual Camera |

摄像头菜单列出同时提供视频读取通道和兼容写入通道的虚拟相机。只有采集能力的相机无法接收映伴画面。

### USB 直连收音

Mac 通过苹果的 [音频 MIDI 设置](https://support.apple.com/zh-cn/guide/audio-midi-setup/ams59f301fda/mac) 接收 iPhone 的 USB 音频。这个模式使用 iPhone 的内置麦克风，无需安装虚拟音频驱动。

1. 插好数据线并解锁 iPhone。Mac 端点「麦克风 → 输出 → 设置 iPhone USB 音频…」，在「音频设备」窗口的 iOS 设备下点 iPhone 旁的「启用」。
2. 启用或停用时 USB 会重新连接，已打开的副屏可能断开。检查 Mac 默认输入是否仍为原来的设备，然后在两端选择 USB，重新连接映伴。
3. 点「麦克风 → 输出 → iPhone · USB 直连」。在映伴中开启麦克风，并在手机上允许。Mac 显示「USB 直连中」后，在接收应用选择 iPhone 的 USB 音频输入。应用能否列出该输入取决于自身支持情况。
4. 用完先关闭麦克风，再在「音频 MIDI 设置」点「停用」。如果继续使用副屏，请重新连接映伴。

**USB 音频会接收手机的播放声音。** 收音时避免在手机上播放私人语音或其他声音。直连模式下，声音由 iPhone 送入 Mac 的 USB 输入，增益请在接收软件中调节。USB 音频断开时会停止直连收音。Wi-Fi 连接请使用下面的虚拟麦克风方式。

### 虚拟麦克风

- 使用专用设备时，先安装 `SideLensMic.pkg`。保存工作并重启 Mac 后刷新设备，选择 **SideLens Mic 2ch**。安装包本身不会重启任何服务。
- 也可以选具备输入和输出通道的其他虚拟音频设备。第三方驱动的回环方式由各自软件决定。映伴会排除实体扬声器和聚合设备，保留 Mac 的默认音频设置。
- 手机发送 48 kHz 单声道 PCM。映伴会适配目标采样率，把声音送到第一个声道，有第二个声道时也送入相同信号。增益默认 100%。若声音破裂，调低增益。

## Wi-Fi

两台设备连接同一可信 Wi-Fi 并允许本地网络访问。先在手机选择 Wi-Fi，再在 Mac 选择 Wi-Fi，选中手机并输入当次 8 位配对码。配对失败后用手机新显示的码。

**可以把 iPhone 插在 Mac 上充电。** Wi-Fi 模式下，Mac 通过无线网卡发现手机、完成 TLS 配对并传输画面和声音。即使系统同时识别出 iPhone 的 USB 网卡，映伴也不会切过去。Mac 仅接网线时，请先连上 Wi-Fi，或在两端选择 USB。

要改走数据线，先断开当前连接，在手机和 Mac 上都选 USB，再点「连接 iPhone」。USB 使用已信任设备的 usbmuxd 转发，无需配对码。两种连接均无需 HDMI 转接头。

Mac 的「副屏设置」在 Wi-Fi 模式提供可选的「无线流畅模式」。首次使用需要主动安装并批准映伴的后台助手，之后再打开开关。它在无线副屏传输期间暂停 AWDL，隔空投送和接力可能暂时不可用。关闭开关、停止副屏、断开或退出后，助手会恢复本次暂停的接口。原先已关闭的接口保持原样。移除前先关闭模式，等恢复完成后选「移除助手」。

## 构建

工程面向 macOS 14 及以上、iOS 17 及以上的 iPhone。Xcode 打开 SideLens.xcodeproj，Mac 选择 SideLens 方案，iPhone 选择 SideLensMobile 并在签名设置选自己的开发团队。工程已生成，更新 project.yml 后再用 XcodeGen 生成。

### iPhone 签名

应用名称统一为「映伴」。升级已有安装时，沿用其开发团队和应用标识。工程默认标识为 `local.sidelens.mobile`，已有 `local.sidelens.mobile.team` 安装可在构建时将 `PRODUCT_BUNDLE_IDENTIFIER` 设为对应值。

系统画中画采用 [AVKit](https://developer.apple.com/documentation/avkit/adopting-picture-in-picture-for-video-calls)。实时音视频会话使用 `audio` 和 `voip` 后台模式，在启动相机之前检查 [多任务相机能力](https://developer.apple.com/documentation/avfoundation/avcapturesession/ismultitaskingcameraaccesssupported)。仅播放桌面时使用视频样本显示层。相机的后台可用性取决于系统版本与设备状态。

当前开发签名版在 AVKit 确认画中画启动后，通过 UIKit 的非公开方法 `UIApplication.suspend` 返回主屏幕。此方法可能随 iOS 版本变化，面向 App Store 发布前需移除。画中画启动失败时，映伴保留全屏界面并显示原因。

### 免费开发者账号可以使用哪些功能

- **iPhone** 在 Xcode 选择个人团队即可构建副屏、摄像头、画中画、后台音视频和 USB 直连收音。个人团队的描述文件有效期为 7 天，到期后需重新签名安装。详见苹果的[开发者账号说明](https://developer.apple.com/help/account/basics/about-your-developer-account/)和 [iOS 权限表](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)。
- **Mac 主程序和无线助手** 可以用免费团队的同一 Apple Development 身份签名。使用无线助手时请选择 Release 构建。
- **独立摄像头** 自行构建并安装 SideLens Camera 需要付费开发团队的[系统扩展权限](https://developer.apple.com/help/account/reference/supported-capabilities-macos/)。仅使用 Mac 上已安装的兼容虚拟摄像头时，无需重新签名。

### 打包和验证

- 运行 `Tools/Package.sh mac` 生成通用 Mac 应用与 ZIP。默认本地临时签名。要使用无线助手，设定 `SIGN_IDENTITY` 为有效的 Apple 开发签名身份，让应用和助手使用相同团队的 Release 签名。
- 独立相机使用 `SideLensCamera` 方案，包含管理应用和 `SideLensCameraExtension` 系统扩展。在 Xcode 登录有系统扩展和 App Groups 权限的 Apple 开发团队，登记开发用 Mac，把 `DEVELOPMENT_TEAM` 环境变量设为团队 ID，运行 `Tools/Package.sh camera` 生成开发签名的 `dist/SideLens-Camera.zip`。管理应用与扩展需使用同一团队，更新时同步递增两者的构建号。
- 运行 `Tools/Package.sh phone` 生成待签名 IPA。真机运行需要有效签名和适配该设备的描述文件。个人团队安装到期后需要用 Xcode 重新签名安装。
- 运行 `Microphone/build.sh` 生成驱动和安装包，详见 [麦克风说明](Microphone/README.md)。
- 用 Xcode 对 SideLens 执行 Test，覆盖发送窗口、帧间隔、配对、音频以及无线助手的状态恢复。SideLensMobile 的配对界面测试可在 iPhone 模拟器运行。
- 画中画复测需要真机。保持映伴连接并开启前摄，单独运行 `PairingTests/testReopenPictureInPictureWithCamera`。测试连续三次开启画中画并从主屏幕返回映伴，检查相机和画中画按钮是否恢复。
- 已允许录屏且没有正在使用的映伴副屏时，运行 `Tools/check-loopback.sh` 验证扩展、旋转、双向视频、PCM 和断开清理。加 `--camera` 会在 SideLens Camera 空闲时用独立进程检查生成的测试图，读取端需允许相机访问。

[开源组件与署名](THIRD_PARTY.md) · [GPL v3](LICENSE)
