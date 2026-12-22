# 对应源码

SideLens Mic 的驱动二进制由官方 BlackHole 源码按 GPL-3.0 编译得到，编译时只使用上游支持的宏，并替换工厂 UUID。

- 上游仓库：https://github.com/ExistentialAudio/BlackHole
- 固定版本：v0.7.1
- 固定提交：`e2b22aaaba4e507a097131704bf96dabc004d9cf`
- 许可证：GNU General Public License v3.0，全文见 [LICENSE](LICENSE)

构建脚本会把上述提交检出到 `build/BlackHole`，并生成对应源码包：

- `build/BlackHole-v0.7.1-e2b22aa.tar.gz`

本目录中与该驱动对应的构建材料是：

- `build.sh`：拉取固定提交、传入编译宏、替换工厂 UUID、ad hoc 签名并打包
- `SideLensMic.xcconfig`：部署目标、产品名、Bundle ID 和通用构建
- `SideLensMic_Prefix.h`：通过前缀头传入上游支持的编译宏
- `host_test.c`：在进程内加载驱动并核对名称、UID、声道、采样率和回环

上游 `BlackHole.c` 保持原样。当前 Xcode 不再接受上游的 macOS 10.10 部署目标，构建时改为 12.0。定制宏写在前缀头中：

- `kDriver_Name="SideLensMic"`
- `kPlugIn_BundleID="local.sidelens.mic"`
- `kDevice_Name="SideLens Mic %ich"`
- `kNumber_Of_Channels=2`
- `kManufacturer_Name="SideLens"`
- `kPlugIn_Icon=""`

工厂 UUID 在编出的 `Info.plist` 中替换为 `E61DCE3A-B939-4D64-AFC3-7FFD266FF0B0`。
