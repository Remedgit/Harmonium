// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct InstanceEditorSheet: View {
    @Environment(HaritongRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss

    let editingInstance: HarmonyInstance?
    let preselectedPackage: HarmonyPackage?

    @State private var name: String = ""
    @State private var selectedPackageId: UUID?
    @State private var userdataSize: HarmonyUserdataSize = .gb16
    @State private var memoryMiB: Int = 4096
    @State private var processorCount: Int = 4
    @State private var displayPreset: HarmonyDisplayPreset = .adaptiveFill
    @State private var engineMode: HarmonyEngineMode = .auto
    @State private var warmResumeEnabled: Bool = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(editingInstance: HarmonyInstance? = nil, preselectedPackage: HarmonyPackage? = nil) {
        self.editingInstance = editingInstance
        self.preselectedPackage = preselectedPackage
    }

    private var isEditing: Bool { editingInstance != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("模拟器名称", text: $name)
                        .textInputAutocapitalization(.never)

                    if isEditing {
                        if let pkgId = selectedPackageId,
                           let pkg = runtime.storage.packages.first(where: { $0.id == pkgId }) {
                            LabeledContent("系统包", value: pkg.name)
                        }
                    } else {
                        Picker("系统包", selection: $selectedPackageId) {
                            ForEach(runtime.storage.packages) { pkg in
                                Text(pkg.name).tag(Optional(pkg.id))
                            }
                        }
                    }
                }

                Section {
                    Picker("用户数据分区 (userdata)", selection: $userdataSize) {
                        ForEach(HarmonyUserdataSize.allCases) { size in
                            Text(size.title).tag(size)
                        }
                    }
                    .disabled(isEditing)
                } header: {
                    Text("存储分区")
                } footer: {
                    if isEditing {
                        Text("创建后分区大小固定，如需调整可在主页菜单中重置数据分区，或新建模拟器。")
                    } else {
                        Text("采用 APFS 稀疏格式，仅按实际写入数据占用设备存储空间。")
                    }
                }

                Section {
                    Stepper(
                        "分配内存：\(memoryMiB) MiB",
                        value: $memoryMiB,
                        in: runtime.settings.minMemoryMiB...runtime.settings.maxMemoryMiB,
                        step: 256
                    )

                    Stepper(
                        "处理器核心：\(processorCount) vCPU",
                        value: $processorCount,
                        in: 1...runtime.settings.maxProcessorCount
                    )

                    Picker("显示模式", selection: $displayPreset) {
                        ForEach(HarmonyDisplayPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }

                    Picker("执行引擎", selection: $engineMode) {
                        ForEach(HarmonyEngineMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Toggle("关闭时保存 RAM（热启动）", isOn: $warmResumeEnabled)
                } header: {
                    Text("硬件与显示")
                } footer: {
                    let hostMem = runtime.settings.hostMemory
                    let launchSet = kernarium_runtime_loader_launch_memory_set()
                    let gpuBudgetMiB = Int(kernarium_runtime_loader_gpu_budget_mib(
                        UInt32(memoryMiB),
                        UInt32(processorCount),
                        launchSet
                    ))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("应用可用最大内存：\(hostMem.processLimitText)；预计宿主 GPU 显存预算：\(gpuBudgetMiB) MiB。")
                        Text("开启热启动后，关闭模拟器或切后台时会将当前 RAM 压缩保存至磁盘，下次启动约 1–2 秒恢复（应用被彻底划掉后需重新冷启动）。")
                        if gpuBudgetMiB > 0 && gpuBudgetMiB < 768 {
                            Text("提示：当前 GPU 显存预算偏低（< 768 MiB），PC 二合一或高分辨率下容易触发显存不足（0x1201）导致闪烁或黑屏，建议调低客户机内存至 3072–3584 MiB。")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle(isEditing ? "编辑模拟器" : "新建模拟器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "保存" : "创建") {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || (!isEditing && selectedPackageId == nil))
                }
            }
            .onAppear {
                populateInitialValues()
            }
        }
    }

    private func populateInitialValues() {
        if let inst = editingInstance {
            name = inst.name
            selectedPackageId = inst.packageId
            userdataSize = inst.userdataSize
            memoryMiB = min(max(inst.memoryMiB, runtime.settings.minMemoryMiB), runtime.settings.maxMemoryMiB)
            processorCount = min(max(inst.processorCount, 1), runtime.settings.maxProcessorCount)
            displayPreset = inst.displayPreset
            engineMode = inst.engineMode
            warmResumeEnabled = inst.isWarmResumeEnabled
        } else {
            let nextIndex = runtime.storage.instances.count + 1
            let chosenPkg = preselectedPackage ?? runtime.storage.packages.first
            let typeLabel = chosenPkg?.resolvedDeviceType == .twoInOne ? "HarmonyOS PC" : "HarmonyOS"
            name = "\(typeLabel) \(nextIndex)"
            selectedPackageId = chosenPkg?.id
            userdataSize = .gb16
            memoryMiB = runtime.settings.memoryMiB
            processorCount = runtime.settings.processorCount
            displayPreset = runtime.settings.displayPreset
            engineMode = runtime.settings.engineMode
            warmResumeEnabled = true
        }
    }

    private func save() {
        errorMessage = nil
        if var existing = editingInstance {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.name = trimmed.isEmpty ? existing.name : trimmed
            existing.memoryMiB = memoryMiB
            existing.processorCount = processorCount
            existing.displayPreset = displayPreset
            existing.engineMode = engineMode
            existing.warmResumeEnabled = warmResumeEnabled
            runtime.storage.updateInstance(existing)
            dismiss()
            return
        }

        guard let pkgId = selectedPackageId,
              let pkg = runtime.storage.packages.first(where: { $0.id == pkgId }) else {
            errorMessage = "请选择一个已导入的系统包。"
            return
        }

        isSaving = true
        Task {
            do {
                _ = try await runtime.storage.createInstance(
                    name: name,
                    package: pkg,
                    userdataSize: userdataSize,
                    memoryMiB: memoryMiB,
                    processorCount: processorCount,
                    displayPreset: displayPreset,
                    engineMode: engineMode,
                    warmResumeEnabled: warmResumeEnabled
                )
                dismiss()
            } catch {
                errorMessage = "创建失败：\(error.localizedDescription)"
                isSaving = false
            }
        }
    }
}
