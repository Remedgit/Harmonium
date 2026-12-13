// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct SettingsView: View {
    @Environment(HaritongRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = runtime.settings
        let hostMem = settings.hostMemory

        NavigationStack {
            Form {
                Section {
                    Picker("默认显示模式", selection: $settings.displayPreset) {
                        ForEach(HarmonyDisplayPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }

                    Stepper(
                        "默认内存：\(settings.memoryMiB) MiB",
                        value: $settings.memoryMiB,
                        in: settings.minMemoryMiB...settings.maxMemoryMiB,
                        step: 256
                    )

                    Stepper(
                        "默认处理器核心：\(settings.processorCount) vCPU",
                        value: $settings.processorCount,
                        in: 1...settings.maxProcessorCount
                    )

                    Picker("默认执行引擎", selection: $settings.engineMode) {
                        ForEach(HarmonyEngineMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Toggle("性能浮窗", isOn: $settings.showStatsOverlay)
                    Toggle("局域网 HDC 转发 (5555)", isOn: $settings.hdcForwardEnabled)
                    if settings.hdcForwardEnabled {
                        let ip = HostNetworkInfo.localWiFiIPv4() ?? "未连接 Wi-Fi"
                        LabeledContent("HDC 连接地址", value: ip == "未连接 Wi-Fi" ? ip : "\(ip):5555")
                            .font(.subheadline.monospaced())
                    }
                } header: {
                    Text("默认新建配置")
                } footer: {
                    Text("自适应填充按 1.875×（匹配 300 DPI）铺满屏幕，并随旋转或折叠屏展开/折叠自动热更新分辨率。")
                }

                Section("宿主内存状态") {
                    LabeledContent("设备物理内存", value: hostMem.physicalMemoryText)
                    LabeledContent("应用可用最大内存", value: hostMem.processLimitText)
                    if hostMem.recommendedGuestMaxMiB > 0 {
                        LabeledContent("建议客户机上限", value: "\(hostMem.recommendedGuestMaxMiB) MiB")
                    }
                    LabeledContent("高内存权限", value: hostMem.hasIncreasedMemoryLimit ? "已启用" : "未启用")
                    LabeledContent("扩展虚拟地址", value: hostMem.hasExtendedVirtualAddressing ? "已启用" : "未启用")
                }

                Section("存储目录") {
                    LabeledContent("系统包", value: "Documents/HarmonyOS/packages")
                    LabeledContent("模拟器实例", value: "Documents/HarmonyOS/instances")
                }

                Section("关于") {
                    LabeledContent("内核", value: "Darwin UML Linux 6.18 (OHOS)")
                    LabeledContent("图形栈", value: "Virgl · Zink · KosmicKrisp (Metal 4)")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
