// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import GuestHostCore
import MetalKit
import Observation

enum HarmonyRunPhase: Equatable {
    case idle
    case preparing
    case booting
    case running
    case suspending
    case suspended
    case stopping
    case failed(String)

    var isActive: Bool {
        switch self {
        case .preparing, .booting, .running, .suspending, .stopping: true
        case .idle, .suspended, .failed: false
        }
    }
}

struct HarmonyStats: Equatable, Sendable {
    var fps: Int = 0
    var cpuPercent: Int = 0
    var memoryHeldMiB: Int = 0
    var memoryTotalMiB: Int = 0
    var presentedFrames: UInt64 = 0
    var engineLabel: String = "Gadgets"
}

enum HarmonyHardwareKey: UInt16 {
    case power = 116        // KEY_POWER
    case volumeUp = 115     // KEY_VOLUMEUP
    case volumeDown = 114   // KEY_VOLUMEDOWN
    case home = 102         // KEY_HOME
    case back = 158         // KEY_BACK
    case fold = 191         // KEY_F21 -> vendor fold_watcher (-p)
    case unfold = 192       // KEY_F22 -> vendor fold_watcher (-yy)
}

@MainActor
@Observable
final class HaritongRuntime {
    let settings: HarmonySettings
    let storage: HarmonyStorage
    let hardwareInputController = HarmonyHardwareInputController()
    let externalDisplay = ExternalDisplayManager.shared

    private(set) var activeInstance: HarmonyInstance?
    private(set) var phase: HarmonyRunPhase = .idle
    private(set) var stats = HarmonyStats()
    private(set) var consoleText: String = ""
    private(set) var runtimeSelected = false
    private(set) var jitAvailable = false
    private(set) var aotLoaded = false
    private(set) var jitState: StikDebugJitState = .idle
    private(set) var stikDebugInstalled = false
    private(set) var activeResolution: (width: Int, height: Int) = (720, 1560)
    private(set) var isFoldableFolded = false
    private(set) var isProjectingToExternalDisplay = false

    private weak var activeMetalView: GuestMetalView?
    private var bootStartedForSession = false
    private var lastAppliedGuestSize: (width: Int, height: Int) = (0, 0)
    private var lastSentFoldState: Bool?
    private var foldableResizeTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var stikDebugTask: Task<Void, Never>?
    private var lastSampleTimestampNs: UInt64 = 0
    private var lastSampleCpuNs: UInt64 = 0
    private var lastSampleFrames: UInt64 = 0
    private let lifecycleQueue = DispatchQueue(label: "tejat.Haritong.lifecycle", qos: .userInitiated)
    private let consoleInputQueue = DispatchQueue(label: "tejat.Haritong.consoleInput", qos: .userInitiated)

    private static let maxConsoleCharacters = 80_000

    init(settings: HarmonySettings, storage: HarmonyStorage) {
        self.settings = settings
        self.storage = storage
        self.stikDebugInstalled = StikDebugLauncher.isInstalled
    }

    private var defaultJitTarget: (memoryMiB: Int, cpuCount: Int) {
        if let inst = activeInstance ?? storage.instances.first {
            return (inst.memoryMiB, inst.processorCount)
        }
        return (settings.memoryMiB, settings.processorCount)
    }

    /// Checks whether a debugger (e.g. StikDebug) is already attached and prepares JIT memory if appropriate.
    func refreshJitStatus(memoryMiB: Int? = nil, cpuCount: Int? = nil) {
        stikDebugInstalled = StikDebugLauncher.isInstalled
        let target = defaultJitTarget
        let memMiB = memoryMiB ?? target.memoryMiB
        let cpus = cpuCount ?? target.cpuCount
        if kernarium_runtime_loader_jit_matches_prepared(UInt32(memMiB), UInt32(cpus)) != 0 {
            jitAvailable = true
            jitState = .ready(memoryMiB: memMiB, cpuCount: cpus)
            return
        }
        #if DEBUG
        let autoServe = ProcessInfo.processInfo.environment["HARITONG_JIT_DEBUGGER"] == "1"
        #else
        let autoServe = ProcessInfo.processInfo.environment["HARITONG_JIT_DEBUGGER"] != "0"
        #endif
        if autoServe && kernarium_runtime_loader_debugger_attached() != 0 && !jitState.isBusy {
            prepareJitMemoryFromAttachedDebugger(memoryMiB: memMiB, cpuCount: cpus)
        }
    }

    /// Opens StikDebug (`stikdebug://enable-jit?bundle-id=...&pid=...&script-name=universal.js`)
    /// and polls until StikDebug attaches and prepares JIT executable memory.
    func requestJitFromStikDebug(memoryMiB: Int? = nil, cpuCount: Int? = nil) {
        guard !phase.isActive, !jitState.isBusy else { return }
        guard selectRuntimeIfNeeded() else { return }

        let target = defaultJitTarget
        let memMiB = memoryMiB ?? target.memoryMiB
        let cpus = cpuCount ?? target.cpuCount

        // Check attached debugger first (e.g. launched via LiveContainer JIT or StikDebug).
        if kernarium_runtime_loader_debugger_attached() != 0 {
            prepareJitMemoryFromAttachedDebugger(memoryMiB: memMiB, cpuCount: cpus)
            return
        }

        // Do not gate on `canOpenURL` because inside LiveContainer `LSApplicationQueriesSchemes`
        // is evaluated against the host container's Info.plist; `UIApplication.open` still works.
        stikDebugInstalled = StikDebugLauncher.isInstalled
        stikDebugTask?.cancel()
        jitState = .waitingForAttach

        stikDebugTask = Task { [weak self] in
            let opened = await StikDebugLauncher.openStikDebug()
            guard let self, !Task.isCancelled else { return }
            if !opened {
                self.jitState = .failed("无法拉起 StikDebug，请确认已安装 StikDebug 并完成设备配对。")
                return
            }

            let deadline = Date().addingTimeInterval(StikDebugRequest.waitLimit)
            while !Task.isCancelled && Date() < deadline {
                if kernarium_runtime_loader_debugger_attached() != 0 {
                    self.prepareJitMemoryFromAttachedDebugger(memoryMiB: memMiB, cpuCount: cpus)
                    return
                }
                try? await Task.sleep(for: StikDebugRequest.pollInterval)
            }
            if !Task.isCancelled {
                self.jitState = .failed("等待 StikDebug 附加超时（90 秒），请确认已在 StikDebug 中完成设备配对。")
            }
        }
    }

    func cancelStikDebugRequest() {
        stikDebugTask?.cancel()
        stikDebugTask = nil
        if jitState.isBusy {
            jitState = .idle
        }
    }

    private func prepareJitMemoryFromAttachedDebugger(memoryMiB: Int, cpuCount: Int) {
        guard selectRuntimeIfNeeded() else { return }
        jitState = .preparingMemory

        Task { [weak self] in
            let answer = await Task.detached(priority: .userInitiated) {
                kernarium_runtime_loader_prepare_jit(1, UInt32(memoryMiB), UInt32(cpuCount))
            }.value
            guard let self else { return }
            switch answer {
            case Int32(KERNARIUM_RUNTIME_JIT_READY):
                self.jitAvailable = true
                self.jitState = .ready(memoryMiB: memoryMiB, cpuCount: cpuCount)
            case Int32(KERNARIUM_RUNTIME_JIT_UNSUPPORTED):
                self.jitAvailable = false
                self.jitState = .failed("当前构建不支持 JIT 内存准备。")
            case Int32(KERNARIUM_RUNTIME_JIT_NO_DEBUGGER):
                self.jitAvailable = false
                self.jitState = .failed("未检测到调试器附加。")
            case Int32(KERNARIUM_RUNTIME_JIT_OTHER_SETTINGS):
                self.jitAvailable = false
                self.jitState = .failed("已为其他内存或核心配置准备了 JIT，请重启应用后重新获取。")
            default:
                self.jitAvailable = false
                self.jitState = .failed("StikDebug 准备可执行内存失败（错误码 \(answer)）。")
            }
        }
    }

    /// Selects the bundled `KRuntime_Harmony_6_18_4K.framework` once per process.
    func selectRuntimeIfNeeded() -> Bool {
        if runtimeSelected { return true }
        let rc = kernarium_runtime_loader_select(UInt32(KERNARIUM_RUNTIME_GUEST_HARMONYOS))
        if rc == 0 {
            runtimeSelected = true
            kernarium_runtime_loader_set_console_output_handler { [weak self] data in
                guard let self, let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    self.appendConsole(text)
                }
            }
            return true
        }
        phase = .failed("无法加载 KRuntime_Harmony_6_18_4K.framework（错误码 \(rc)）")
        return false
    }

    func requestStart(instance: HarmonyInstance) {
        guard !phase.isActive else { return }

        // Instant warm resume if this exact instance is hibernated in RAM-on-disk.
        if phase == .suspended && activeInstance?.id == instance.id {
            activeInstance = instance
            phase = .running
            lifecycleQueue.async {
                kernarium_runtime_loader_resume()
            }
            return
        }

        // If another instance is suspended, shut it down cleanly before booting the new one.
        if phase == .suspended {
            forceStopSuspendedThenStart(instance: instance)
            return
        }

        startFresh(instance: instance)
    }

    private func forceStopSuspendedThenStart(instance: HarmonyInstance) {
        phase = .stopping
        lifecycleQueue.async { [weak self] in
            kernarium_runtime_loader_resume()
            var settle = kernarium_runtime_settle()
            settle.struct_size = UInt32(MemoryLayout<kernarium_runtime_settle>.size)
            _ = kernarium_runtime_loader_sync(&settle)
            kernarium_runtime_loader_request_stop()
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Wait briefly for the previous guest thread to return to idle.
                for _ in 0..<40 {
                    if self.phase == .idle { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if self.phase == .idle {
                    self.startFresh(instance: instance)
                }
            }
        }
    }

    private static var hasBundledStaticAot: Bool {
        guard let fwPath = Bundle.main.privateFrameworksPath else { return false }
        return FileManager.default.fileExists(atPath: (fwPath as NSString).appendingPathComponent("UmlArm64Aot.framework/UmlArm64Aot"))
    }

    private func startFresh(instance: HarmonyInstance) {
        guard let pkg = storage.package(for: instance) else {
            phase = .failed("未找到该模拟器关联的系统包，请重新导入。")
            return
        }
        guard storage.isPackageValid(pkg) else {
            phase = .failed("系统包「\(pkg.name)」缺少镜像文件，请重新导入。")
            return
        }
        guard selectRuntimeIfNeeded() else { return }

        activeInstance = instance
        consoleText = ""
        lastSentFoldState = nil
        aotLoaded = Self.hasBundledStaticAot
        stats = HarmonyStats(engineLabel: aotLoaded ? (instance.engineMode == .jit ? "JIT+AOT" : "AOT") : (instance.engineMode == .jit ? "JIT" : "Gadgets"))
        bootStartedForSession = false
        phase = .preparing

        Task {
            do {
                try await storage.ensureInstanceDisks(for: instance, reset: false)
                if phase == .preparing {
                    phase = .booting
                }
            } catch {
                phase = .failed("准备用户数据分区失败：\(error.localizedDescription)")
            }
        }
    }

    /// Called by `GuestDisplayView` on initial layout and on every resize
    /// (rotation, foldable cover/inner screen transition, or iPad/Mac window resize).
    func attachDisplayView(_ view: GuestMetalView, geometry: GuestDisplayGeometry) {
        activeMetalView = view
        let preset = activeInstance?.displayPreset ?? settings.displayPreset
        let evenW = max(360, Int(geometry.pixelSize.width) & ~1)
        let evenH = max(640, Int(geometry.pixelSize.height) & ~1)
        if preset.autoResizeGuest {
            activeResolution = (evenW, evenH)
        } else if let fixed = preset.fixedSize {
            activeResolution = (Int(fixed.width), Int(fixed.height))
        }
        guard phase == .booting, !bootStartedForSession, let instance = activeInstance else { return }
        bootStartedForSession = true
        launchGuest(instance: instance, on: view, geometry: geometry)
    }

    private func launchGuest(instance: HarmonyInstance, on view: GuestMetalView, geometry: GuestDisplayGeometry) {
        guard let pkg = storage.package(for: instance) else {
            phase = .failed("未找到关联的系统包。")
            return
        }

        let preset = instance.displayPreset
        let useExternal = externalDisplay.isConnected && externalDisplay.externalMetalView != nil
        let targetView: GuestMetalView = useExternal ? (externalDisplay.externalMetalView ?? view) : view
        isProjectingToExternalDisplay = useExternal
        hardwareInputController.externalDisplayActive = useExternal

        let fixed = preset.fixedSize
        let width: UInt32
        let height: UInt32
        let dpi: UInt32
        let autoResize: UInt32
        if useExternal {
            let ext = externalDisplay.recommendedGuestResolution
            width = ext.width
            height = ext.height
            dpi = ext.dpi
            autoResize = 0
        } else {
            width = fixed?.width ?? UInt32(max(360, Int(geometry.pixelSize.width) & ~1))
            height = fixed?.height ?? UInt32(max(640, Int(geometry.pixelSize.height) & ~1))
            dpi = fixed?.dpi ?? (
                preset == .adaptiveFill
                    ? UInt32(pkg.defaultResolution?.dpi ?? 300)
                    : (preset == .performanceFill ? UInt32(max(160, (pkg.defaultResolution?.dpi ?? 300) * 72 / 100)) : UInt32(geometry.dotsPerInch))
            )
            autoResize = preset.autoResizeGuest ? 1 : 0
        }
        let memMiB = UInt32(instance.memoryMiB)
        let cpuCount = UInt32(instance.processorCount)
        activeResolution = (Int(width), Int(height))
        lastAppliedGuestSize = (Int(width), Int(height))

        let imagesPath = storage.packageDirectory(for: pkg).path
        let instancePath = storage.instanceDirectory(for: instance).path

        var engineValue = instance.engineMode.runtimeValue
        let jitAlreadyPrepared = kernarium_runtime_loader_jit_matches_prepared(memMiB, cpuCount) != 0
        #if DEBUG
        let canAskAttachedDebugger = ProcessInfo.processInfo.environment["HARITONG_JIT_DEBUGGER"] == "1"
        #else
        let canAskAttachedDebugger = ProcessInfo.processInfo.environment["HARITONG_JIT_DEBUGGER"] != "0"
        #endif
        let wantsJitCheck = instance.engineMode != .gadgets &&
            !jitAlreadyPrepared &&
            canAskAttachedDebugger &&
            kernarium_runtime_loader_debugger_attached() != 0
        let isAutoEngine = instance.engineMode == .auto
        if jitAlreadyPrepared && instance.engineMode != .gadgets {
            engineValue = UInt32(KERNARIUM_RUNTIME_ENGINE_JIT)
            jitAvailable = true
            stats.engineLabel = aotLoaded ? "JIT+AOT" : "JIT"
        } else if instance.engineMode == .gadgets {
            engineValue = UInt32(KERNARIUM_RUNTIME_ENGINE_GADGETS)
            stats.engineLabel = aotLoaded ? "AOT" : "Gadgets"
        } else {
            stats.engineLabel = wantsJitCheck ? (aotLoaded ? "JIT+AOT" : "JIT") : (aotLoaded ? "AOT" : "Gadgets")
            if !wantsJitCheck && isAutoEngine {
                engineValue = UInt32(KERNARIUM_RUNTIME_ENGINE_GADGETS)
            }
        }

        if settings.hdcForwardEnabled {
            setenv("KERNARIUM_HOST_FORWARD", "tcp:0.0.0.0:5555-10.0.2.15:5555", 1)
            let ip = HostNetworkInfo.localWiFiIPv4() ?? "<iPhone-IP>"
            appendConsole("[Haritong] HDC LAN forward enabled: hdc tconn \(ip):5555\n")
        } else {
            unsetenv("KERNARIUM_HOST_FORWARD")
        }

        if useExternal {
            appendConsole("[Haritong] External DP display active: full-screen \(width)x\(height) @ \(dpi) DPI\n")
        }
        appendConsole("[Haritong] Booting \(instance.name) (\(width)x\(height) @ \(dpi) DPI, \(memMiB) MiB, \(cpuCount) vCPU, userdata \(instance.userdataSize.title))...\n")
        hardwareInputController.startSession()
        startStatsPolling()

        nonisolated(unsafe) let metalView: MTKView = targetView
        let thread = Thread { [weak self] in
            if wantsJitCheck {
                let jitState = kernarium_runtime_loader_prepare_jit(1, memMiB, cpuCount)
                if jitState == Int32(KERNARIUM_RUNTIME_JIT_READY) {
                    engineValue = UInt32(KERNARIUM_RUNTIME_ENGINE_JIT)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.jitAvailable = true
                        self.stats.engineLabel = self.aotLoaded ? "JIT+AOT" : "JIT"
                    }
                } else {
                    if isAutoEngine {
                        engineValue = UInt32(KERNARIUM_RUNTIME_ENGINE_GADGETS)
                    }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.jitAvailable = false
                        self.stats.engineLabel = self.aotLoaded ? "AOT" : "Gadgets"
                    }
                }
            }
            let exitCode: Int32 = imagesPath.withCString { imagesPtr in
                instancePath.withCString { instancePtr in
                    var boot = kernarium_runtime_boot()
                    boot.struct_size = UInt32(MemoryLayout<kernarium_runtime_boot>.size)
                    boot.width = width
                    boot.height = height
                    boot.dots_per_inch = dpi
                    boot.guest_memory_mib = memMiB
                    boot.guest_processor_count = cpuCount
                    boot.auto_resize_guest = autoResize
                    let launchMem = kernarium_runtime_loader_launch_memory_set()
                    boot.gpu_budget_application_mib = launchMem.application_mib
                    boot.gpu_budget_engine_mib = launchMem.engine_mib
                    boot.gpu_budget_headroom_mib = launchMem.headroom_mib
                    boot.rootfs_path = imagesPtr
                    boot.overlay_path = instancePtr
                    boot.use_jit = engineValue
                    return kernarium_runtime_loader_run(metalView, &boot)
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stopStatsPolling()
                self.hardwareInputController.stopSession()
                self.isProjectingToExternalDisplay = false
                self.foldableResizeTask?.cancel()
                self.foldableResizeTask = nil
                self.lastAppliedGuestSize = (0, 0)
                self.bootStartedForSession = false
                self.appendConsole("\n[Haritong] Guest exited with code \(exitCode)\n")
                if self.phase == .stopping || exitCode == 0 {
                    self.phase = .idle
                } else {
                    self.phase = .failed("模拟器异常退出（错误码 \(exitCode)）")
                }
                self.storage.refresh()
            }
        }
        thread.name = "HaritongGuestRun"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Closes the emulator view: if `warmResumeEnabled` is on for this instance,
    /// hibernates RAM to disk (`quiesce`) so reopening resumes in ~1–2 seconds;
    /// otherwise performs a full shutdown.
    func requestCloseOrSuspend() {
        if activeInstance?.isWarmResumeEnabled == true && phase == .running {
            phase = .suspending
            lifecycleQueue.async { [weak self] in
                var settle = kernarium_runtime_settle()
                settle.struct_size = UInt32(MemoryLayout<kernarium_runtime_settle>.size)
                _ = kernarium_runtime_loader_quiesce(&settle)
                Task { @MainActor [weak self] in
                    guard let self, self.phase == .suspending else { return }
                    self.phase = .suspended
                }
            }
            return
        }
        requestStop()
    }

    func requestStop() {
        if phase == .suspended {
            phase = .stopping
            lifecycleQueue.async {
                kernarium_runtime_loader_resume()
                var settle = kernarium_runtime_settle()
                settle.struct_size = UInt32(MemoryLayout<kernarium_runtime_settle>.size)
                _ = kernarium_runtime_loader_sync(&settle)
                kernarium_runtime_loader_request_stop()
            }
            return
        }
        guard phase == .booting || phase == .running else {
            if phase == .preparing { phase = .idle }
            return
        }
        phase = .stopping
        lifecycleQueue.async {
            var settle = kernarium_runtime_settle()
            settle.struct_size = UInt32(MemoryLayout<kernarium_runtime_settle>.size)
            _ = kernarium_runtime_loader_sync(&settle)
            kernarium_runtime_loader_request_stop()
        }
    }

    func handleBackgroundTransition(isBackground: Bool) {
        guard phase == .booting || phase == .running else { return }
        let hibernateOnBackground = activeInstance?.isWarmResumeEnabled ?? true
        lifecycleQueue.async {
            if isBackground {
                var settle = kernarium_runtime_settle()
                settle.struct_size = UInt32(MemoryLayout<kernarium_runtime_settle>.size)
                if hibernateOnBackground {
                    _ = kernarium_runtime_loader_quiesce(&settle)
                } else {
                    _ = kernarium_runtime_loader_quiesce_resident(&settle)
                }
            } else {
                kernarium_runtime_loader_resume()
            }
        }
    }

    /// Tracks host container aspect ratio for `foldableDuo` mode and sends native
    /// HarmonyOS fold/unfold trigger keys (`KEY_F21` / `KEY_F22`) to `fold_watcher`.
    func updateFoldableContainerSize(_ size: CGSize) {
        let preset = activeInstance?.displayPreset ?? settings.displayPreset
        guard preset.isFoldableDuo, size.width > 0, size.height > 0 else { return }
        let folded = size.width < size.height
        isFoldableFolded = folded
        activeResolution = folded ? (872, 1254) : (1776, 1254)
        guard phase == .running else { return }
        if lastSentFoldState != folded {
            lastSentFoldState = folded
            pressKey(folded ? .fold : .unfold)
        }
    }

    func toggleFoldableStateManually() {
        let preset = activeInstance?.displayPreset ?? settings.displayPreset
        guard preset.isFoldableDuo, phase == .running else { return }
        let nextFolded = !isFoldableFolded
        isFoldableFolded = nextFolded
        activeResolution = nextFolded ? (872, 1254) : (1776, 1254)
        lastSentFoldState = nextFolded
        pressKey(nextFolded ? .fold : .unfold)
    }

    private func scheduleInitialFoldSyncIfNeeded() {
        let preset = activeInstance?.displayPreset ?? settings.displayPreset
        guard preset.isFoldableDuo else { return }
        foldableResizeTask?.cancel()
        foldableResizeTask = Task { [weak self] in
            // Wait briefly for sceneboard + DMS to finish cold boot before syncing fold mode.
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, self.phase == .running else { return }
            let folded = self.isFoldableFolded
            self.lastSentFoldState = folded
            self.pressKey(folded ? .fold : .unfold)
        }
    }

    func pressKey(_ key: HarmonyHardwareKey, holdMilliseconds: UInt64 = 80) {
        guard phase == .booting || phase == .running else { return }
        kernarium_runtime_loader_send_key(key.rawValue, 1)
        Task {
            try? await Task.sleep(for: .milliseconds(holdMilliseconds))
            kernarium_runtime_loader_send_key(key.rawValue, 0)
        }
    }

    func clearConsole() {
        consoleText = ""
    }

    func clearError() {
        if case .failed = phase {
            phase = .idle
        }
    }

    private func appendConsole(_ chunk: String) {
        let cleaned = Self.sanitizeConsoleChunk(chunk)
        guard !cleaned.isEmpty else { return }
        if cleaned.contains("[Haritong-AOT] LOADED") {
            aotLoaded = true
            stats.engineLabel = jitAvailable ? "JIT+AOT" : "AOT"
        } else if cleaned.contains("[Haritong-AOT] FAILED") || cleaned.contains("[Haritong-AOT] NONE") {
            aotLoaded = false
        }
        consoleText.append(cleaned)
        if consoleText.count > Self.maxConsoleCharacters {
            consoleText.removeFirst(consoleText.count - Self.maxConsoleCharacters)
        }
    }

    /// Strips ANSI CSI/OSC escape sequences and normalizes CRLF for clean terminal display.
    private static func sanitizeConsoleChunk(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        let scalars = Array(raw.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value == 0x1B { // ESC
                i += 1
                if i < scalars.count {
                    let next = scalars[i].value
                    if next == 0x5B { // CSI: ESC [ ... final byte 0x40..0x7E
                        i += 1
                        while i < scalars.count {
                            let c = scalars[i].value
                            i += 1
                            if c >= 0x40 && c <= 0x7E { break }
                        }
                        continue
                    } else if next == 0x5D { // OSC: ESC ] ... BEL or ST
                        i += 1
                        while i < scalars.count {
                            let c = scalars[i].value
                            i += 1
                            if c == 0x07 { break }
                            if c == 0x1B && i < scalars.count && scalars[i].value == 0x5C {
                                i += 1
                                break
                            }
                        }
                        continue
                    }
                }
                continue
            } else if s.value == 0x0D { // CR
                i += 1
                continue
            } else if s.value == 0x00 || s.value == 0x07 {
                i += 1
                continue
            }
            result.unicodeScalars.append(s)
            i += 1
        }
        return result
    }

    private func startStatsPolling() {
        stopStatsPolling()
        lastSampleTimestampNs = 0
        lastSampleCpuNs = 0
        lastSampleFrames = 0

        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                var raw = kernarium_runtime_statistics()
                raw.struct_size = UInt32(MemoryLayout<kernarium_runtime_statistics>.size)
                let rc = kernarium_runtime_loader_read_statistics(&raw)
                guard rc == 0 else { continue }

                var fps = 0
                var cpuPct = 0
                if self.lastSampleTimestampNs > 0 && raw.timestamp_ns > self.lastSampleTimestampNs {
                    let dtNs = raw.timestamp_ns - self.lastSampleTimestampNs
                    let dtSec = Double(dtNs) / 1_000_000_000.0
                    if raw.presented_frames >= self.lastSampleFrames {
                        fps = Int((Double(raw.presented_frames - self.lastSampleFrames) / dtSec).rounded())
                    }
                    if raw.processor_time_ns >= self.lastSampleCpuNs && raw.processor_count > 0 {
                        let dCpu = Double(raw.processor_time_ns - self.lastSampleCpuNs)
                        cpuPct = Int(((dCpu / (Double(dtNs) * Double(raw.processor_count))) * 100.0).rounded())
                    }
                }
                self.lastSampleTimestampNs = raw.timestamp_ns
                self.lastSampleCpuNs = raw.processor_time_ns
                self.lastSampleFrames = raw.presented_frames

                self.stats.fps = fps
                self.stats.cpuPercent = min(100, max(0, cpuPct))
                self.stats.memoryHeldMiB = Int(raw.memory_held_bytes / (1024 * 1024))
                self.stats.memoryTotalMiB = Int(raw.memory_bytes / (1024 * 1024))
                self.stats.presentedFrames = raw.presented_frames

                if self.phase == .booting && raw.presented_frames > 0 {
                    self.phase = .running
                    self.scheduleInitialFoldSyncIfNeeded()
                }
            }
        }
    }

    private func stopStatsPolling() {
        statsTask?.cancel()
        statsTask = nil
    }
}
