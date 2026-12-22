# 开源组件

映伴按 GNU GPL v3 提供，许可原文见 [LICENSE](LICENSE)。

## OpenDisplay

[OpenDisplay](https://github.com/peetzweg/opendisplay/tree/02f97e36b86bb57b6781fb3590a0c6553e275a0f) 由 peetzweg 和 OpenDisplay 贡献者开发，采用 GPL v3。映伴在 2026 年 12 月 22 日基于原项目及本地 OpenDisplay LAN 1.37.1 构建 7 做了以下适配。

- `Mac/USB.swift` 和 `Mac/VirtualDisplay.h` 沿用 USB 转发与虚拟屏幕接口声明。设备发现只保留名称和当次连接句柄。
- `Shared/LANTransport.swift`、`Shared/PanelRateHold.swift`、`Shared/VideoFlow.swift` 和 `Mac/Display.swift` 适配了局域网接口选择、ProMotion 刷新、采集节奏与发送窗口。
- `AWDLHelper/` 和 `Mac/WirelessSmoothMode.swift` 使用映伴自己的标识、签名检查和注册入口。
- `Tests/StreamingTests.swift` 与 `Tests/WirelessSmoothModeTests.swift` 包含相应的回归测试。

## 麦克风与相机

SideLens Mic 基于 [BlackHole v0.7.1](https://github.com/ExistentialAudio/BlackHole/tree/e2b22aaaba4e507a097131704bf96dabc004d9cf)，采用 GPL v3。构建参数和上游源码包见 [Microphone/SOURCE.md](Microphone/SOURCE.md)。

SideLens Camera 是映伴自带的 macOS 相机扩展，源码在 `Camera/`。设计参考了 Apple 的 [Core Media I/O 相机扩展文档](https://developer.apple.com/documentation/coremediaio/creating-a-camera-extension-with-core-media-i-o) 和 [WWDC22 相机扩展讲解](https://developer.apple.com/videos/play/wwdc2022/10022/)，并调研了开源项目 [cameraextension](https://github.com/ldenoue/cameraextension) 和 [VirtualCamera4Mac](https://github.com/m96-chan/VirtualCamera4Mac)。扩展通过独立的写入流和读取流传递视频。

映伴也可以向已安装的 [OBS Virtual Camera](https://github.com/obsproject/obs-studio/tree/master/plugins/mac-virtualcam) 输出视频。OBS Studio 为可选软件，单独安装。
