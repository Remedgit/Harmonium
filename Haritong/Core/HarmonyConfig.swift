// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation
import GuestHostCore
import Observation

enum HostNetworkInfo {
    /// Returns the device's current Wi-Fi (`en0`) IPv4 address for `hdc tconn <ip>:5555`.
    static func localWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                               &hostname, socklen_t(hostname.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: current.pointee.ifa_name)
                    if name == "en0" {
                        return ip
                    }
                    if fallback == nil {
                        fallback = ip
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return fallback
    }
}

enum HarmonyEngineMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case gadgets = "gadgets"
    case jit = "jit"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "自动"
        case .gadgets: "Gadgets"
        case .jit: "JIT"
        }
    }

    var runtimeValue: UInt32 {
        switch self {
        case .auto: UInt32(KERNARIUM_RUNTIME_ENGINE_UNSTATED)
        case .gadgets: UInt32(KERNARIUM_RUNTIME_ENGINE_GADGETS)
        case .jit: UInt32(KERNARIUM_RUNTIME_ENGINE_JIT)
        }
    }
}

enum HarmonyDisplayPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Fills the host screen at 1.875 px/pt (matching HarmonyOS 300 DPI) and
    /// dynamically resizes via Virtio-GPU hotplug on fold/unfold or rotation.
    case adaptiveFill = "adaptiveFill"
    /// Native HarmonyOS foldable mode (1776x1254 unfolded <-> 872x1254 folded)
    /// for foldable iPhone Duo without DRM hotplug deadlocks.
    case foldableDuo = "foldableDuo"
    /// Lighter 1.35 px/pt dynamic fill for higher frame rates on iPhone.
    case performanceFill = "performanceFill"
    /// Fills the host screen at native device pixel scale with dynamic resize.
    case nativeScreen = "native"
    /// Fixed 720x1560 portrait framebuffer without dynamic host resize.
    case fixed720x1560 = "720x1560"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .adaptiveFill: "自适应填充 (动态分辨率)"
        case .foldableDuo: "折叠屏原生适配 (iPhone Duo)"
        case .performanceFill: "性能优先 (1.35× 动态分辨率)"
        case .nativeScreen: "原生像素 (动态分辨率)"
        case .fixed720x1560: "固定 720 × 1560"
        }
    }

    var fixedSize: (width: UInt32, height: UInt32, dpi: UInt32)? {
        switch self {
        case .foldableDuo: (1776, 1254, 300)
        case .fixed720x1560: (720, 1560, 300)
        case .adaptiveFill, .performanceFill, .nativeScreen: nil
        }
    }

    var isFoldableDuo: Bool {
        self == .foldableDuo
    }

    var autoResizeGuest: Bool {
        fixedSize == nil
    }

    var displayScale: GuestDisplayScale {
        switch self {
        case .adaptiveFill, .foldableDuo: .factor(1.875)
        case .performanceFill: .factor(1.35)
        case .nativeScreen: .native
        case .fixed720x1560: .factor(2)
        }
    }
}

enum HarmonyUserdataSize: Int, CaseIterable, Identifiable, Codable, Sendable {
    case gb8 = 8
    case gb16 = 16
    case gb32 = 32
    case gb64 = 64

    var id: Int { rawValue }

    var title: String { "\(rawValue) GB" }

    var templateResourceName: String { "userdata-\(rawValue)g.sext4" }
}

enum HarmonyDeviceType: String, CaseIterable, Identifiable, Codable, Sendable {
    case phone = "phone"
    case twoInOne = "2in1"
    case tablet = "tablet"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .phone: "手机"
        case .twoInOne: "PC (二合一)"
        case .tablet: "平板"
        }
    }

    var systemImage: String {
        switch self {
        case .phone: "iphone.gen3"
        case .twoInOne: "laptopcomputer"
        case .tablet: "ipad"
        }
    }
}

struct HarmonyDefaultResolution: Codable, Equatable, Sendable {
    var width: Int
    var height: Int
    var dpi: Int
}

struct HarmonyPackageManifest: Codable, Sendable {
    var format: String?
    var name: String?
    var harmonyVersion: String?
    var apiLevel: Int?
    var deviceType: String?
    var deviceModel: String?
    var romInfo: String?
    var arch: String?
    var defaultResolution: HarmonyDefaultResolution?
    var hasAot: Bool?
    var aotLibraries: Int?
    var files: [String]?
}

/// An imported read-only HarmonyOS system image bundle (shared across multiple instances).
struct HarmonyPackage: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var folderName: String
    var createdAt: Date
    var harmonyVersion: String?
    var apiLevel: Int?
    var deviceType: HarmonyDeviceType?
    var deviceModel: String?
    var romInfo: String?
    var hasAot: Bool?
    var aotLibraries: Int?
    var defaultResolution: HarmonyDefaultResolution?

    var resolvedDeviceType: HarmonyDeviceType {
        deviceType ?? .phone
    }
}

/// An independent HarmonyOS emulator instance with its own `userdata.img`, `cache.img`, and settings.
struct HarmonyInstance: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var packageId: UUID
    var userdataSize: HarmonyUserdataSize
    var memoryMiB: Int
    var processorCount: Int
    var displayPreset: HarmonyDisplayPreset
    var engineMode: HarmonyEngineMode
    var warmResumeEnabled: Bool?
    var createdAt: Date

    var isWarmResumeEnabled: Bool {
        warmResumeEnabled ?? true
    }
}

struct HostMemoryInfo: Equatable, Sendable {
    let physicalMemoryBytes: UInt64
    let processLimitBytes: UInt64
    let recommendedGuestMaxMiB: Int
    let hostCeilingMiB: Int
    let hasIncreasedMemoryLimit: Bool
    let hasExtendedVirtualAddressing: Bool

    static func readCurrent(processorCount: Int) -> HostMemoryInfo {
        let ent = kernarium_runtime_loader_memory_entitlements()
        let maxSet = kernarium_runtime_loader_maximum_memory_set()
        let maxGuest = Int(kernarium_runtime_loader_maximum_guest_memory_mib(UInt32(max(1, processorCount)), maxSet))
        let ceiling = Int(kernarium_runtime_loader_guest_memory_ceiling_mib())
        return HostMemoryInfo(
            physicalMemoryBytes: ent.physical_memory_bytes,
            processLimitBytes: ent.memory_limit_bytes,
            recommendedGuestMaxMiB: maxGuest,
            hostCeilingMiB: ceiling,
            hasIncreasedMemoryLimit: ent.increased_memory_limit != 0,
            hasExtendedVirtualAddressing: ent.extended_virtual_addressing != 0
        )
    }

    var processLimitText: String {
        if processLimitBytes > 0 {
            return ByteCountFormatter.string(fromByteCount: Int64(processLimitBytes), countStyle: .memory)
        }
        return "无系统上限"
    }

    var physicalMemoryText: String {
        ByteCountFormatter.string(fromByteCount: Int64(physicalMemoryBytes), countStyle: .memory)
    }
}

@MainActor
@Observable
final class HarmonySettings {
    private let defaults = UserDefaults.standard

    var memoryMiB: Int {
        didSet { defaults.set(memoryMiB, forKey: Keys.memoryMiB) }
    }
    var processorCount: Int {
        didSet { defaults.set(processorCount, forKey: Keys.processorCount) }
    }
    var displayPreset: HarmonyDisplayPreset {
        didSet { defaults.set(displayPreset.rawValue, forKey: Keys.displayPreset) }
    }
    var engineMode: HarmonyEngineMode {
        didSet { defaults.set(engineMode.rawValue, forKey: Keys.engineMode) }
    }
    var showStatsOverlay: Bool {
        didSet { defaults.set(showStatsOverlay, forKey: Keys.showStatsOverlay) }
    }
    var hdcForwardEnabled: Bool {
        didSet { defaults.set(hdcForwardEnabled, forKey: Keys.hdcForwardEnabled) }
    }

    let hostMemory: HostMemoryInfo
    let maxMemoryMiB: Int
    let minMemoryMiB: Int = 1536
    let maxProcessorCount: Int

    private enum Keys {
        static let memoryMiB = "haritong.memoryMiB"
        static let processorCount = "haritong.processorCount"
        static let displayPreset = "haritong.displayPreset"
        static let engineMode = "haritong.engineMode"
        static let showStatsOverlay = "haritong.showStatsOverlay"
        static let hdcForwardEnabled = "haritong.hdcForwardEnabled"
    }

    init() {
        let maxCpu = max(2, GuestProcessorLimit.vCPUs(physicalProcessorCount: ProcessInfo.processInfo.processorCount))
        self.maxProcessorCount = maxCpu

        let memInfo = HostMemoryInfo.readCurrent(processorCount: min(4, maxCpu))
        self.hostMemory = memInfo

        let recommended = memInfo.recommendedGuestMaxMiB
        let hostCeilingAligned = (memInfo.hostCeilingMiB / 256) * 256
        let ceiling: Int
        if hostCeilingAligned >= 1536 {
            ceiling = min(6144, max((recommended / 256) * 256, hostCeilingAligned))
        } else if recommended >= 1536 {
            ceiling = min(6144, (recommended / 256) * 256)
        } else {
            let physMiB = Int(memInfo.physicalMemoryBytes / (1024 * 1024))
            ceiling = max(2048, min(6144, physMiB >= 8000 ? 6144 : (physMiB >= 6000 ? 4096 : 3072)))
        }
        self.maxMemoryMiB = max(1536, ceiling)

        let savedMem = defaults.integer(forKey: Keys.memoryMiB)
        let defaultMem = min(4096, maxMemoryMiB)
        self.memoryMiB = savedMem >= 1536 ? min(savedMem, maxMemoryMiB) : defaultMem

        let savedCpu = defaults.integer(forKey: Keys.processorCount)
        self.processorCount = savedCpu >= 1 ? min(savedCpu, maxCpu) : min(4, maxCpu)

        if let rawPreset = defaults.string(forKey: Keys.displayPreset),
           let preset = HarmonyDisplayPreset(rawValue: rawPreset) {
            self.displayPreset = preset
        } else {
            self.displayPreset = .adaptiveFill
        }

        if let rawEngine = defaults.string(forKey: Keys.engineMode),
           let engine = HarmonyEngineMode(rawValue: rawEngine) {
            self.engineMode = engine
        } else {
            self.engineMode = .auto
        }

        if defaults.object(forKey: Keys.showStatsOverlay) != nil {
            self.showStatsOverlay = defaults.bool(forKey: Keys.showStatsOverlay)
        } else {
            self.showStatsOverlay = true
        }

        if defaults.object(forKey: Keys.hdcForwardEnabled) != nil {
            self.hdcForwardEnabled = defaults.bool(forKey: Keys.hdcForwardEnabled)
        } else {
            self.hdcForwardEnabled = true
        }
    }
}
