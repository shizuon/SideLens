# 映伴使用指南

[返回首页](../README.md)　[开发计划](roadmap.md)

一部 iPhone 同时做 Mac 的扩展屏、摄像头和麦克风。Mac 负责连接和设置，手机负责取景、收音和显示。三路可以独立开关。

映伴和相机管理器支持简体中文和英文，跟随系统为各个 App 选用的语言。

## 安装映伴

映伴需要 macOS 14 或更新版本的 Mac，以及 iOS 17 或更新版本的 iPhone。请在两台设备上都装好映伴。

- **Mac**　解压 `SideLens-Mac.zip`，把映伴拖进「应用程序」。
- **iPhone**　如果手上有为这台手机签名的安装包，可以用 Xcode 安装。只有源码时，按[构建说明](#构建)在 Xcode 中选中自己的 iPhone 运行。

只用副屏，装好两端就可以[开始连接](#日常使用)。开视频会前，先选好[摄像头和麦克风](#选择输出设备)，再在会议软件里选择相应的输入。

## Quick start

1. Open SideLens on both devices. For USB, connect your unlocked iPhone with a data cable, trust the Mac and click **Connect iPhone**. For Wi-Fi, connect your Mac to a trusted local network using Ethernet or Wi-Fi. Join the same network over Wi-Fi on your iPhone. Choose **Wi-Fi** on both devices and enter the code shown on your iPhone if prompted. This mode won’t use your iPhone’s Personal Hotspot over USB.
2. Click the **Display**, **Camera** or **Mic** icon on the left to turn that feature on or off. A colored icon means it’s on. Approve camera and microphone access on your iPhone when prompted.
3. Choose **Output** next to Camera or Mic. Select the same device as the input in your recording or meeting app. To use **iPhone USB Input**, enable the iPhone in Audio MIDI Setup before connecting. Other audio playing on your phone can reach this input.
4. On iPhone, tap **Adjust** to change zoom and exposure. Tap **AE/AF** to lock focus and exposure, **Mirror** to flip the camera image horizontally, or **Reset** to restore the defaults.
5. Use the speaker button to mute without losing your gain setting. **Limiter** is on by default. The highlighted sample rate is the current rate on the Mac. Turn off the mic to switch rates on a device that offers multiple options.

## 日常使用

1. 用数据线把 iPhone 接到 Mac，解锁后按系统提示信任。在手机打开「映伴」，停在 USB 页。
2. 在 Mac 打开「应用程序 → 映伴」，点「连接 iPhone」。首次使用按提示允许录屏。默认是扩展桌面，可以把窗口拖到手机上。点「镜像」可以同步现有显示器。
3. 在 Mac 的「摄像头」和「麦克风」旁分别点「输出」，选择接收手机画面和声音的设备。想让 Mac 直接从 USB 接收 iPhone 麦克风，请先按下方的 [USB 直连收音](#usb-直连收音) 设置。
4. 在 Mac 点左侧的副屏、摄像头或麦克风图标，亮起表示开启，再点一次关闭。首次连接时箭头会指向图标，点任一图标或关闭提示后收起。也可以轻点手机主画面，点底部的「副屏」「相机」或「麦克风」。直连收音时，第三个按钮显示「USB 收音」。首次使用相机和麦克风需授予 iOS 权限。在会议软件或 OBS 里选择对应的输入。
5. 需要使用其他 App 时，先点右上角两个矩形重叠的画中画按钮。收工时点「断开」，映伴会移除扩展屏并停止采集。

### 配对与免确认

首次使用新版时，请同时更新 Mac 和 iPhone。用数据线连接一次，或在 Wi-Fi 下输入一次手机显示的 8 位配对码。两端把配对记录存入本机钥匙串。下次在 Mac 上选中这台手机，点「连接 iPhone」即可。USB 和 Wi-Fi 共用配对记录。可以记住多台设备，一次连接一台。

在手机上轻点画面左上角带锁或盾牌图标的连接状态，进入「已配对的 Mac」。找到标有「已连接」的电脑，打开 **允许直接开启相机和麦克风**。以后这台电脑可以直接控制两路开关。每次连接时两路仍默认关闭。系统首次授权仍需在手机上完成。

未连接时，也可以从手机配对页打开「已配对的 Mac」。关闭开关后，下次从 Mac 开启采集会恢复询问。点「忘记这台 Mac」会删除这台电脑的授权，当前连接也会断开。再次无线配对时在 Mac 点「改用配对码」，或用数据线重新连接。

### 菜单栏和 Dock

点 Mac 菜单栏的映伴图标，取消勾选 **在 Dock 中显示**。关闭主窗口后，已开启的串流继续运行。菜单栏里可以点「打开映伴」调回窗口，也可以切换副屏、摄像头和麦克风，或断开连接。勾回同一选项即可恢复 Dock 图标。映伴会保留这一设置。

### 画面和小窗

- 同时打开摄像头和副屏后，轻点小窗或点顶部的 **⇄** 交换主画面。再点一次即可换回。
- 右上角小窗按钮负责隐藏和恢复。隐藏后仍可用 **⇄** 切换主画面。两路视频和麦克风继续工作。
- 拖动小窗可以吸附到四角。打开「调节」后，竖屏的小窗会避开下方的面板，横屏的面板会移到小窗另一侧。收起面板几秒后，工具栏自动隐藏，轻点主画面可以重新显示。
- 扩展模式默认铺到屏幕边缘。带刘海或灵动岛的 iPhone 可以点右上角的斜箭头，选择「完整显示画面」，让桌面避开屏幕缺口。iPhone SE 单独显示副屏时会用满整块屏幕。镜像模式保持来源比例，宽高比不同时两侧或上下会留黑。
- 打开相机后，点手机底部的「调节」。上面的滑杆控制缩放（1.0× 至 3.0×），下面的滑杆控制曝光补偿（−2 至 +2 EV）。点「对焦曝光」锁定当前焦点和曝光，再点一次解除锁定。点「复位」恢复 1.0×、0 EV 和自动对焦曝光，并关闭镜像。Mac「摄像头」旁的滑杆按钮也能修改这些设置，两端实时同步。
- 「翻转」切换前后摄像头，切换时重置缩放、曝光和锁定状态，保留镜像设置。「调节」里的「镜像」让手机预览和传给 Mac 的画面一起左右翻转。相机占主画面时，铺满模式会裁掉取景边缘，传给 Mac 的画面保留原始比例。

### 在其他 App 上方显示画中画

1. 连接后打开副屏或相机。需要收音时先开启麦克风。按需交换主画面、调整小窗位置，或隐藏次画面。
2. 轻点主画面，点右上角带斜箭头的两个重叠矩形。小窗启动后，映伴会自动退到后台，回到 iPhone 主屏幕。如果系统保留了全屏界面，按提示上滑即可。未开启画中画时直接离开映伴会断开连接。
3. 只看副屏时，系统小窗可以暂停和继续播放。开启相机或麦克风后，小窗会保留主次画面布局，已开启的采集可继续传回 Mac。
4. 轻点系统小窗并选择返回全屏，或从主屏幕重新打开映伴，小窗会收起。在其他 App 中关掉系统小窗会断开映伴。Mac 可以关闭已开启的采集。给当前 Mac 开启免确认并事先授予系统权限后，支持多任务相机的 iPhone 也可以在画中画期间从 Mac 开启采集。需要确认时，请回到映伴。

画中画需要 iPhone 系统支持。请保持小窗可见。锁屏、把小窗收进侧边或其他 App 占用镜头时，iOS 可能暂停相机，恢复后可在映伴重新开启。相机和收音独立处理。Mac 的「画中画提交」统计送入系统显示层的副屏帧数，全屏的「显示」统计 Metal 呈现回调。

### Mac 的副屏设置

点「副屏」旁的滑杆按钮。扩展模式可以放大文字、开启「禁止非 HiDPI 模式」（默认开启，防止系统掉回 1× 低分辨率导致发糊）或打开显示器排列，并会自动记住上次的排列位置，在切换文字大小、换分辨率、旋转和重连时自动还原。镜像模式可以指定来源。小屏 iPhone 使用 HiDPI 桌面，画面按手机屏幕大小传输。iPhone SE 二代和三代横屏时，默认桌面为 1024 × 576 点，放大后为 960 × 540 点。优先用清晰档读字，无线拥堵时可以换到均衡或流畅档。

| 画质 | 编码尺寸相对原画面 | 自动码率（USB） | 自动码率（Wi-Fi） |
| --- | --- | --- | --- |
| 清晰 | 100% | 50 Mbps | 30 Mbps |
| 均衡 | 75% | 25 Mbps | 16 Mbps |
| 流畅 | 50% | 12 Mbps | 8 Mbps |

码率支持在 6–100 Mbps 之间自由调节或选预设，也可一键恢复自动。编码策略支持「画质优先」「均衡」「低延迟」三档；当手机硬件支持 HEVC 4:4:4 解码时，还会显示「色度 4:4:4（高文字锐度）」开关。可选 30、60、120 fps。默认目标 120，按手机屏幕能力限制上限，低电量模式最高 60。回报每 5 秒更新一次。「实收」统计手机收到的视频帧，「显示」统计 Metal 成功呈现的桌面画面。隐藏桌面小窗后，显示数可降到零。收帧间隔 P95 表示 95% 的相邻帧间隔在该值以内。桌面静止时会减少传输，停顿次数适合在连续滚动时查看。

## 选择输出设备

「输出」菜单按名称列出系统当前提供的兼容设备。接入或移除设备时列表会自动更新，也可以点「刷新设备」。映伴分别记住相机和麦克风的选择。所选设备离线时会停止向它发送，保留原来的选择。虚拟设备可以在连接期间切换。切换 USB 直连收音前，先关掉麦克风。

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

### 麦克风增益

在 Mac 上拖动麦克风下方的滑杆，每格 1 dB，范围 −24 到 +36 dB。负数减弱，正数放大，0 dB 保持原电平。旧版的 400% 约为 +12 dB。

- 点当前读数可以选预设。原来调到 400% 仍偏轻时，可以从「人声推荐 +26 dB」开始。先把接收软件的音量调低，按平时的距离说几句话，在最响的几个字上观察右侧峰值。可以先把峰值调到 −12 至 −6 dBFS 附近。频繁接近 0 dBFS 时请调低增益。提高增益也会放大环境声。
- 滑杆左边的扬声器图标单独控制静音。静音时可以调整增益，解除静音后按新值输出。要停止采集，点左侧的麦克风图标。点复位箭头回到 0 dB，保留静音状态。
- **限幅器** 默认开启，盾牌亮起时会压低突发峰值。点盾牌可以随时关闭或开启，增益保持不变。USB 输入由 iPhone 在送出前处理，虚拟麦克风由 Mac 在写入设备前处理。退出后会记住增益、静音和限幅器设置。

### 麦克风采样率

在「麦克风 → 输出」中选择设备。滑杆下方高亮的档位就是 Mac 当前使用的采样率。设备固定在 **44100 Hz** 时只显示这一档。支持 **44100 Hz** 和 **48000 Hz** 时显示两档，更多档位会收进下拉菜单。

要换档，先关闭麦克风，停止其他应用对该设备的占用，再选择档位并重新开启收音。副屏和摄像头可以继续使用。切换输出设备后，映伴重新读取新设备的采样率和可选档位，保留 Mac 的默认输入和输出。

### USB 直连收音

Mac 通过苹果的 [音频 MIDI 设置](https://support.apple.com/zh-cn/guide/audio-midi-setup/ams59f301fda/mac) 接收 iPhone 的 USB 音频。这个模式使用 iPhone 的内置麦克风，无需安装虚拟音频驱动。

1. 插好数据线并解锁 iPhone。Mac 端点「麦克风 → 输出 → 设置 iPhone USB 音频…」，在「音频设备」窗口的 iOS 设备下点 iPhone 旁的「启用」。
2. 启用或停用时 USB 会重新连接，已打开的副屏可能断开。检查 Mac 默认输入是否仍为原来的设备，然后在两端选择 USB，重新连接映伴。
3. 点「麦克风 → 输出 → iPhone USB 输入」。点麦克风图标开启收音，按手机上的提示授权。在接收应用里选择 iPhone 的 USB 音频输入。应用能否列出该输入取决于自身支持情况。
4. 用完先关闭麦克风，再在「音频 MIDI 设置」点「停用」。如果继续使用副屏，请重新连接映伴。

**USB 音频会接收手机的播放声音。** 映伴的增益只作用于自身收音。收音时避免在手机上播放私人语音或其他声音。USB 音频断开时会停止直连收音。Wi-Fi 连接请使用下面的虚拟麦克风方式。

### 虚拟麦克风

- 使用专用设备时，先安装 `SideLensMic.pkg`。保存工作并重启 Mac 后刷新设备，选择 **SideLens Mic 2ch**。安装包本身不会重启任何服务。
- 也可以选具备输入和输出通道的其他虚拟音频设备。第三方驱动的回环方式由各自软件决定。映伴会排除实体扬声器和聚合设备，保留 Mac 的默认音频设置。
- 手机发送 48 kHz 单声道 PCM。映伴会适配目标采样率，把声音送到第一个声道，有第二个声道时也送入相同信号。若声音失真，请调低增益。

## Wi-Fi

Mac 可以插网线或连 Wi-Fi，iPhone 连同一可信局域网的 Wi-Fi。请在两台设备上允许映伴访问本地网络。

先在手机上选「Wi-Fi」，再在 Mac 上选「Wi-Fi」，Mac 插网线时也一样。选中显示「已配对」的手机即可连接。新设备输入手机当次显示的 8 位配对码。配对失效时点「改用配对码」，输入手机新显示的码。

Mac 同时通过网线和 Wi-Fi 找到同一台 iPhone 时，列表里只显示一次，优先走网线。连接后，Mac 右上角会显示「以太网已连接」或「Wi-Fi 已连接」。

**可以把 iPhone 插在 Mac 上充电。** Wi-Fi 模式下，映伴不会使用 iPhone 通过 USB 共享的网络。

要改走数据线，先断开当前连接，在手机和 Mac 上都选 USB，再点「连接 iPhone」。USB 使用已信任设备的 usbmuxd 转发，无需配对码。两种连接均无需 HDMI 转接头。

Mac 的「副屏设置」里有「无线流畅模式」，仅在 Mac 通过 Wi-Fi 传输副屏画面时生效。首次使用需要主动安装并批准映伴的后台助手，之后再打开开关。生效期间，隔空投送和接力可能暂时不可用。关闭开关、停止副屏、断开或退出后，助手会恢复原来的设置。移除前先关闭模式，等恢复完成后选「移除助手」。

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
- 运行 `Microphone/build.sh` 生成驱动和安装包，详见 [麦克风说明](../Microphone/README.md)。
- 用 Xcode 对 SideLens 执行 Test，覆盖发送窗口、帧间隔、配对、音频以及无线助手的状态恢复。SideLensMobile 的配对界面测试可在 iPhone 模拟器运行。
- 在中文界面复测小窗布局时，先连接副屏并让相机显示在小窗里，再单独运行 `PairingTests/testCameraInsetClearsLensControls`。测试会把小窗拖到左下角，检查竖屏和两个横屏方向的镜头调节与连接按钮。
- 画中画复测需要真机。保持映伴连接并开启前摄，单独运行 `PairingTests/testReopenPictureInPictureWithCamera`。测试连续三次开启画中画并从主屏幕返回映伴，检查相机和画中画按钮是否恢复。
- 已允许录屏且没有正在使用的映伴副屏时，运行 `Tools/check-loopback.sh` 验证扩展、旋转、双向视频、PCM 和断开清理。加 `--camera` 会在 SideLens Camera 空闲时用独立进程检查生成的测试图，读取端需允许相机访问。

[开源组件与署名](../THIRD_PARTY.md)  |  [GPL v3](../LICENSE)
