# 映伴开发计划（Roadmap）

[返回首页](../README.md)　[使用指南](guide.md)

## 当前状态（已支持）

- **桌面端**：macOS 14+（Apple Silicon / Intel）
- **移动端**：iOS 17+（iPhone 全面屏及 SE 小屏适配）
- **核心能力**：USB / Wi-Fi 加密配对、扩展/镜像副屏（默认禁止非 HiDPI、记住显示器排列、6–100 Mbps 自由码率与三档编码策略、支持硬件 HEVC 4:4:4）、独立虚拟摄像头与双向镜头控制/镜像、USB 直连与虚拟麦克风（dB 增益 / 静音 / 限幅 / 采样率）、系统画中画。

---

## 跨平台通杀计划（Mac / Windows × iPhone / Android）

四端共用同一套底层通信协议（TCP 帧协议 + JSON 控制 + H.264/HEVC + 48 kHz PCM），任意桌面端与任意手机端两两互通。

| 桌面端 \ 手机端 | iPhone (iOS) | Android |
| --- | :---: | :---: |
| **Mac (macOS)** | ✅ 已完成 | 🗓️ 阶段一 |
| **Windows** | 🗓️ 阶段二 | 🗓️ 阶段二 |

### 阶段一：Android 客户端 + Mac 端 Android 有线支持

- [ ] **跨平台 Wi-Fi 加密兼容**：保留现有 v3 TLS-PSK 兼容老版，同时规划兼容标准 TLS 1.3 的配对握手，消除 Windows / Android 平台的 TLS-PSK 依赖差异。
- [ ] **Android 客户端（APK，无需重签）**
  - [ ] **副屏显示**：`MediaCodec` 硬件解码直出 `SurfaceView`（零拷贝、120/144 Hz 高刷点对点、自动探测 HEVC 4:4:4 能力）。
  - [ ] **摄像头**：`Camera2` + `MediaCodec` 硬件编码，支持前后翻转、变焦、曝光补偿、对焦曝光锁定、镜像翻转。
  - [ ] **麦克风**：`AudioRecord` / `AAudio` 采集 48 kHz 单声道 PCM，走现有 TCP 链路回传桌面端。
  - [ ] **画中画与后台**：原生 `enterPictureInPictureMode` + `camera | microphone` 前台服务，切出聊天软件时三路不中断。
- [ ] **Mac 端接入 Android USB**：支持通过 ADB 端口转发自动发现并有线直连 Android 手机（同时支持 USB 共享网络免调试直连）。

### 阶段二：Windows 桌面端（同时支持 iPhone 与 Android）

- [ ] **连接与发现**
  - [ ] **USB 直连**：iPhone 走 Apple Mobile Device Service（`127.0.0.1:27015` usbmux 协议）；Android 走 ADB 端口转发。
  - [ ] **Wi-Fi 配对**：mDNS 自动发现 + 加密配对（与现有 iPhone / 未来 Android 端直接互通）。
- [ ] **副屏采集与编码**
  - [ ] 镜像模式：`DXGI Desktop Duplication` / `Windows.Graphics.Capture` + NVENC / Intel QSV / AMD AMF 硬件编码，无需驱动。
  - [ ] 扩展模式：接入已正规签名的开源虚拟显示器驱动（如 `Virtual-Display-Driver` / `Parsec VDD`，免开测试签名模式），支持 HiDPI 保护、自定义码率/帧率/策略及排列位置记忆。
- [ ] **虚拟摄像头**：Win11 采用官方 `MFCreateVirtualCamera` API（无需内核驱动），同时兼容输出到 OBS Virtual Camera。
- [ ] **虚拟麦克风**：接收 48 kHz TCP PCM 流，支持增益/静音/限幅并输出至已签名虚拟音频设备（如 VB-Cable）。

---

## 后续想法（待评估）

- [ ] 手机副屏触控反控桌面（点击、拖动、滚轮）
- [ ] 跨设备剪贴板同步
