# Harmonium 工程演进与调优记录

本文档记录 Harmonium（基于 Kernarium / Darwin UML Linux 6.18 的 iOS 端 HarmonyOS 7.0 模拟器）的关键技术突破、踩坑经验与架构决策。

---

## 1. 架构概览

| 层级 | 组件 | 说明 |
| :--- | :--- | :--- |
| **宿主内核层** | Darwin UML Linux 6.18 (`vmlinux.runtime`) | `CONFIG_PREEMPT_VOLUNTARY=y` + `CONFIG_HZ=250`；修复 `drivers/android/binder.c` 中 `TF_ONE_WAY` 异步事务未填充 `sender_pid` 导致三方 HAP 卡启动页的问题 |
| **CPU 执行引擎** | 内置签名 `UmlArm64Aot.framework` + StikDebug JIT | 50 个鸿蒙开机与运行期核心库（738 MiB）编译为签名 Mach-O `__TEXT` 按需缺页映射，零加载耗时且不占用匿名 JIT 脏内存；冷启动耗时从 2–3 分钟压缩至 ~1 分钟 |
| **GPU 渲染链** | Virtio-GPU → Virgl → Zink → KosmicKrisp → Metal 4 | 桌面 OpenGL 4.1 + 零拷贝 Metal 纹理直出 |
| **系统镜像层** | `system` / `vendor` / `sys_prod` / `ramdisk` | 全部使用 `e2fsdroid -T 0` 重打包以保持 `/system/app/*.hap` 时间戳不变，避免增量更新触发 OTA 全量重装风暴 |

---

## 2. 已落地关键优化

### 2.1 内置签名 AOT（v6，50 库）
- **工具链增强**：为 `tools/aot/elf64.py` 增加 `.symtab` 回退解析，成功将 ArkCompiler 运行时桩文件 `/system/lib64/module/arkcompiler/stub.an`（1870 函数，99.94% 内联）编入 AOT。
- **选库优化**：移除占 ~130 MiB 却大部分为未使用软件光栅化代码的 `kms_swrast_dri.so`，替换为 22 个开机关键库（`init`、`appspawn`、`samgr`、`sa_main`、`libbms.z.so`、`libabilityms.z.so`、`libappms.z.so`、`libsqlite.z.so`、`libcrypto_openssl.z.so`、`libhmicuuc/i18n`、`libxml2`、`libappexecfwk_*`、`libabilitykit_native`、`libappkit_native` 等），与 28 个图形/ArkUI/ArkTS 核心库合并为 50 库。
- **静态签名封装**：通过 `UML_AOT_DYNAMIC_BLOB=OFF` + `UML_AOT_BLOB_DIR` 生成 `UmlArm64Aot.framework`（压缩进 IPA 约 235 MB），相比动态加载 `aot.bin` 省出 ~700 MB 物理内存并消除冷启动全量读盘开销。

### 2.2 2 GB ZSTD ZRAM Swap（缓解 iOS Jetsam 杀后台）
- 在 `vendor` 分区新增 `/vendor/etc/init/zram_swap.cfg`（`post-fs-data` 阶段自动启用 2 GiB ZSTD ZRAM，`vm.swappiness=100`）。
- macOS 实测开机后即生效（`/dev/block/zram0`，`[zstd]`，开机自动压缩换出 ~220 MB 冷页），显著降低多开鸿蒙应用时触碰 iOS Jetsam 内存上限的概率。

### 2.3 运行时与 iOS 端修复
- **模拟器内关机后再开机报 `-3`**：在 `KernariumRuntime.mm` 的 `KERNARIUM_RUNTIME_HARMONY_GUEST` 退出路径补齐 `uml_emulator_release_guest()` 调用，关机后无需重启 App 即可直接再次开机。
- **非 LiveContainer 导入 `.zip` 报 `Cocoa 257`**：改用 `UIDocumentPickerViewController(..., asCopy: true)`、`LSSupportsOpeningDocumentsInPlace = false`，并补充 `Documents/` 目录扫描与 `CFBundleDocumentTypes` 关联打开。
- **内置 Root `su`**：使用 DevEco `aarch64-linux-ohos` clang 编译 `/system/bin/su`（`0:0 6755`），支持 `su -c id` 提权调试。
- **局域网 HDC 5555 转发**：通过 `KERNARIUM_HOST_FORWARD=tcp:0.0.0.0:5555-10.0.2.15:5555` 支持 Mac 无线 `hdc tconn <iPhone-IP>:5555`。

---

## 3. 已验证但不采用的技术路线（踩坑记录）

1. **Google ANGLE (Metal) 替代 Zink/KosmicKrisp**：
   - 实测在 `VIRGL_RENDERER_USE_GLES`（OpenGL ES 3.0）下，Skia 字体图集（`A8_UNORM`）渲染异常导致界面无文字，且 ANGLE 无法导出零拷贝 Metal 纹理，每帧回退 CPU `glReadPixels`。结论：保留 **Zink/KosmicKrisp 零拷贝 Metal**。
2. **单屏折叠热插拔 / 三折叠 `6,1,0,0` 注入**：
   - 直接修补 `libdisplay_composer_vendor.z.so` 强制处理 `HOTPLUG=1` 会在出帧期间同步调用阻塞式 `drmModeAtomicCommit(ALLOW_MODESET)` 引发 `composer_host` 死锁。
   - 注入 `const.window.foldscreen.type=6,1,0,0` 虽可切换 DMS 逻辑 `Bounds`，但缺少 Mate XT `SuperFold` ActiveRect 握手导致渲染全黑。
   - 结论：后续若需原生折叠屏切换，需在 `virtio-gpu` 层暴露双 DRM 连接器并直接匹配华为官方 `PHEMU-FD07 (7,2,0,0)` 配置。

---

## 4. 下一步重心：HarmonyOS PC（2in1）+ iPhone 外接 DP 显示器与键鼠直通

1. **外接键盘与鼠标直通**：接入 `GuestHardwareSink` + `GCKeyboard` / `GCMouse`，将外接 USB-C / 蓝牙键盘与鼠标（含绝对/相对指针、左右键、滚轮、快捷键）直接注入 HarmonyOS `virtio-input`。
2. **外接显示器（DP / USB-C）全屏投放**：通过 iOS `UIWindowScene` 外部显示场景（`UIWindowSceneSessionRoleExternalDisplayNonInteractive`）在检测到外接显示器时将模拟器画面全屏独立输出到显示器原生分辨率，iPhone 本机切换为控制/触控板界面。
3. **HarmonyOS PC（2in1）系统包优化**：为 `pc_all_arm` 同步加入 2 GB ZSTD ZRAM Swap 与 `su`，适配大屏桌面模式与键鼠交互。
