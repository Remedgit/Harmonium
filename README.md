# 鸿易通 (Haritong)

基于 Kernarium（Darwin UML Linux 6.18 + Virgl / Zink / KosmicKrisp Metal 4）构建的 iOS 端 HarmonyOS 模拟器。

## 核心特性

- **单包导入**：支持导入单个 ZIP64 格式的系统镜像包（包含 `ramdisk.img`、`system.patched.img`、`vendor.patched.img`、`sys_prod.patched.img` 与 `manifest.json`），流式解压、低内存占用。
- **多模拟器管理**：多个模拟器实例共享只读系统包，各自拥有独立的 `userdata.img`、`cache.img` 与硬件/显示配置，互不干扰。
- **自定义 `userdata` 容量**：创建或重置模拟器时可选 `8 GB / 16 GB / 32 GB / 64 GB`（采用内置 `SEXT4` 稀疏模板，在 APFS 上按实际写入占用空间）。
- **动态分辨率适配**：默认「自适应填充」模式以 `1.875×`（匹配 HarmonyOS 300 DPI）铺满 iPhone 屏幕，并支持横竖屏旋转及可折叠屏展开/折叠时的 Virtio-GPU 动态分辨率热更新。
- **StikDebug JIT 加速**：一键跳转 `stikdebug://` 请求附加调试器并准备 JIT 可执行内存，未启用时自动回退 Gadgets 引擎。
- **内置 Root Shell**：运行模拟器时可通过侧边栏「Shell」按钮直接连接客户机 `ttyS0` 串口 `/system/bin/sh`（`uid=0 root`），支持命令历史、Ctrl+C、常用快捷命令与输出复制。
- **宿主内存提示**：实时显示设备物理内存、应用可用最大内存及建议客户机上限。

## 项目结构

```text
Haritong/
├── Config/                         # Info.plist、Entitlements、Bridging Header
├── Haritong/
│   ├── Assets.xcassets/            # 应用图标与主题色
│   ├── Core/                       # 配置模型、多实例存储管理、ZIP64 流式解压
│   ├── Resources/                  # 8/16/32/64 GB userdata 与 cache SEXT4 稀疏模板
│   ├── Runtime/                    # Kernarium 运行时桥接与 StikDebug JIT 请求
│   └── Views/                      # 主页、模拟器创建/编辑、运行会话与设置界面
└── scripts/
    ├── build-ipa.sh                # 一键构建未签名 Release IPA（供 LiveContainer 安装）
    └── pack-system-zip.sh          # 将 HarmonyOS 系统镜像打包为单文件 .zip
```

## 构建与安装

### 1. 构建未签名 IPA（LiveContainer / 自签）

```bash
./scripts/build-ipa.sh
```

输出产物位于 `build/Haritong.ipa`，可直接导入 LiveContainer 安装。

### 2. 打包系统镜像 Zip

```bash
./scripts/pack-system-zip.sh <镜像目录> [输出路径.zip] [系统包名称]
```

镜像目录需包含：`ramdisk.img`、`system.patched.img`、`vendor.patched.img`、`sys_prod.patched.img`。

### 3. 个人免费开发者账号与付费账号权限

- 默认 `Config/Haritong.entitlements` 兼容 Personal Development Team（无需付费能力）。
- 如使用支持高内存能力的付费开发者账号，可参考 `Config/Haritong.paid.entitlements`。
