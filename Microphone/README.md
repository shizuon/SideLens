# 映伴 SideLens Mic

这是映伴（SideLens）可选安装的 macOS 回环驱动。Mac 端把 48 kHz 音频写到该设备后，同一设备的输入端可以读回。驱动由官方 BlackHole v0.7.1 源码编译，使用独立的产品身份，可与已安装的标准 BlackHole 同时存在。

- 设备名：`SideLens Mic 2ch`
- Bundle ID：`local.sidelens.mic`
- Device UID：`SideLensMic2ch_UID`
- 工厂 UUID：`E61DCE3A-B939-4D64-AFC3-7FFD266FF0B0`
- 格式：2 声道，支持 48 kHz，输出回送到输入

## 构建

需要已安装 Xcode 命令行工具。在本目录执行：

```bash
./build.sh
```

脚本会检出固定的 BlackHole 提交，编出驱动和安装包，并做进程内核对。产物在 `build/`：

- `build/SideLensMic.driver`
- `build/SideLensMic.pkg`
- `build/BlackHole-v0.7.1-e2b22aa.tar.gz`

构建只做 ad hoc 签名。脚本不会安装驱动，不会改系统设置，也不会结束音频进程。

## 安装

构建脚本不会安装。需要时由使用者自行执行：

```bash
sudo installer -pkg build/SideLensMic.pkg -target /
```

安装位置是 `/Library/Audio/Plug-Ins/HAL/SideLensMic.driver`。安装包没有 postinstall 脚本，不会重启电脑，也不会结束 `coreaudiod` 或其他音频应用。装好后重启 Mac，系统才会加载该驱动。之后可在「音频 MIDI 设置」中看到 `SideLens Mic 2ch`。

映伴把输出选为该设备并发送 48 kHz 音频；需要采集时，把输入也选为同一设备。

## 卸载

```bash
sudo rm -R /Library/Audio/Plug-Ins/HAL/SideLensMic.driver
```

然后重启 Mac。这只移除 SideLens Mic，标准 BlackHole 驱动保持原样。

## 许可证与源码

驱动源码来自 BlackHole，按 GPL-3.0 提供。许可证全文见 [LICENSE](LICENSE)，对应源码与固定提交见 [SOURCE.md](SOURCE.md)。
