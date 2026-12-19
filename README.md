本项目由LLM辅助开发

# Harmonium

基于 **Kernarium**（Darwin UML Linux 6.18 + Virgl / Zink / KosmicKrisp Metal 4）构建的 iOS 端 HarmonyOS 模拟器，无需越狱即可在 iPhone / iPad 上以原生内核 + 离线 AOT / StikDebug JIT + Metal 4 硬件加速运行 HarmonyOS（手机版与 PC 二合一版）。

## 核心特性

- **单包导入与多方式兼容**：支持导入单个 ZIP64 格式的系统镜像包（`haritong-system-package-v2`，含 `ramdisk.img`、`system.patched.img`、`vendor.patched.img`、`sys_prod.patched.img`、`aot.bin` 与 `manifest.json`），流式解压、极低内存占用；支持文件选择器（`asCopy` 绕过非 LiveContainer 书签权限问题）、应用 `Documents` 目录直接扫描导入以及「用 Harmonium 打开」。
- **增量更新系统分区**：支持直接导入新 `.zip` 覆盖更新现有系统包的只读分区，**完全保留所有模拟器实例的 `userdata.img` 与 `cache.img`**，避免更新镜像时丢失应用数据。
- **多机型与多模拟器管理**：支持 HarmonyOS 手机版与 PC（2in1）版系统包；多个模拟器实例共享只读系统包，各自拥有独立的 `userdata.img`、`cache.img`、内存/CPU/显示配置与热启动开关。
- **自定义 `userdata` 容量**：创建或重置模拟器时可选 `8 GB / 16 GB / 32 GB / 64 GB`（采用内置 `SEXT4` 稀疏模板，在 APFS 上按实际写入占用存储空间）。
- **内置签名 AOT（50 库）+ StikDebug JIT**：支持将 50 个开机与运行期核心库（含 `init`、`samgr`、`bms`、`abilityms`、`sqlite`、`openssl`、`ark_jsruntime`、`stub.an`、`ace_compatible`、`render_service`、`skia` 等）静态封装为 `UmlArm64Aot.framework` 随 App 签名，按需 `mmap` 映射、零加载耗时且省出 ~700 MB 匿名内存；冷启动缩短至约 1 分钟，配合 StikDebug JIT 在顶部 HUD 显示 `JIT+AOT`。
- **2 GB ZSTD ZRAM Swap 与关机直接重启**：镜像内置 2 GB ZSTD ZRAM Swap（大幅缓解多开应用被 iOS Jetsam 杀后台），并在运行时补齐 HarmonyOS 关机释放逻辑（模拟器内关机后可直接再次开机，无需重启 App）。
- **外接显示器（DP/USB-C）与键鼠直通（PC 2in1 重点开发中）**：支持外接键盘/鼠标直通进入模拟器，以及连接外接显示器全屏投放运行 HarmonyOS PC（2in1）。
- **工程记录**：详细调优过程与架构决策见 [docs/ENGINEERING_NOTES.md](docs/ENGINEERING_NOTES.md)。
- **RAM 休眠热启动**：支持按模拟器开启关闭/挂起时保存当前 RAM，同进程内再次启动约 1–2 秒热恢复。
- **局域网 HDC 调试（端口 5555）**：默认转发 iPhone 局域网 TCP `5555` 端口至客户机 `hdcd`（`10.0.2.15:5555`），首页与设置页直接显示 `<iPhone-IP>:5555`，Mac 端可执行 `hdc tconn <iPhone-IP>:5555` 无线调试。
- **可隐藏 HUD 与悬浮侧边工具栏**：顶部性能胶囊（引擎/分辨率/FPS/CPU/内存）支持点击或通过侧边栏一键隐藏；侧边悬浮工具栏可收起至屏幕边缘淡色指示条，兼顾全屏体验。
- **串口日志与内存预算提示**：运行中可随时查看客户机串口日志；首页及实例配置页实时提示设备物理内存、应用可用最大内存及宿主 GPU 显存预算。

## 项目结构

```text
Haritong/
├── Config/                         # Info.plist、Entitlements、Bridging Header
├── Haritong/
│   ├── Assets.xcassets/            # 应用图标与主题色
│   ├── Core/                       # 配置模型、多实例存储管理、ZIP64 流式解压
│   ├── Resources/                  # 8/16/32/64 GB userdata 与 cache SEXT4 稀疏模板
│   ├── Runtime/                    # Kernarium 运行时桥接、HDC 端口转发与 StikDebug JIT
│   └── Views/                      # 主页、实例创建/编辑、运行会话、串口日志与设置界面
└── scripts/
    ├── build-ipa.sh                # 一键构建未签名 Release IPA（build/Harmonium.ipa）
    └── pack-system-zip.sh          # 将 HarmonyOS 系统镜像打包为单文件 .zip
```

## 构建与安装

### 1. 构建未签名 IPA（LiveContainer / SideStore / AltStore / 自签）

```bash
./scripts/build-ipa.sh
```

输出产物位于 `build/Harmonium.ipa`，可直接导入 LiveContainer 或通过常见签名工具安装。

### 2. 打包系统镜像 Zip

```bash
./scripts/pack-system-zip.sh <镜像目录> [输出路径.zip] [系统包名称]
```

镜像目录需包含：`ramdisk.img`、`system.patched.img`、`vendor.patched.img`、`sys_prod.patched.img`（可选 `aot.bin` 与 `manifest.json`）。

### 3. 个人免费开发者账号与付费账号权限

- 默认 `Config/Haritong.entitlements` 兼容 Personal Development Team（无需付费能力）。
- 如使用支持高内存能力的付费开发者账号，可参考 `Config/Haritong.paid.entitlements`。
