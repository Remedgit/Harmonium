// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct HomeView: View {
    @Environment(HaritongRuntime.self) private var runtime
    @Environment(\.scenePhase) private var scenePhase

    @State private var showZipImporter = false
    @State private var showLocalZipPicker = false
    @State private var localZipFiles: [URL] = []
    @State private var showSettings = false
    @State private var showCreateSheet = false
    @State private var createPreselectedPackage: HarmonyPackage?
    @State private var editingInstance: HarmonyInstance?
    @State private var instanceToReset: HarmonyInstance?
    @State private var instanceToDelete: HarmonyInstance?
    @State private var packageToDelete: HarmonyPackage?
    @State private var packageToUpdate: HarmonyPackage?
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if runtime.storage.isWorking {
                        workingBanner
                    }

                    if case .failed(let message) = runtime.phase {
                        errorBanner(message)
                    }

                    jitCard
                    instancesSection
                    packagesSection
                    hostMemoryCard
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Harmonium")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            packageToUpdate = nil
                            showZipImporter = true
                        } label: {
                            Label("导入系统包 (.zip)", systemImage: "doc.zipper")
                        }
                        Button {
                            packageToUpdate = nil
                            openLocalZipPicker()
                        } label: {
                            Label("从应用文档目录导入 (.zip)", systemImage: "folder")
                        }
                        Button {
                            createPreselectedPackage = runtime.storage.packages.first
                            showCreateSheet = true
                        } label: {
                            Label("新建模拟器", systemImage: "plus.rectangle.on.rectangle")
                        }
                        .disabled(runtime.storage.packages.isEmpty)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(runtime.storage.isWorking)
                    .accessibilityLabel("添加")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showCreateSheet) {
                InstanceEditorSheet(preselectedPackage: createPreselectedPackage)
            }
            .sheet(item: $editingInstance) { instance in
                InstanceEditorSheet(editingInstance: instance)
            }
            .sheet(isPresented: $showZipImporter) {
                ZipDocumentPicker { url in
                    handlePickedZipURL(url)
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showLocalZipPicker) {
                localZipPickerSheet
            }
            .onOpenURL { url in
                guard url.pathExtension.lowercased() == "zip" else { return }
                handlePickedZipURL(url)
            }
            .confirmationDialog(
                "重置数据分区",
                isPresented: Binding(
                    get: { instanceToReset != nil },
                    set: { if !$0 { instanceToReset = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let inst = instanceToReset {
                    ForEach(HarmonyUserdataSize.allCases) { size in
                        Button("重置为 \(size.title)", role: .destructive) {
                            resetInstance(inst, size: size)
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清空该模拟器内的所有用户数据并重建指定容量的 userdata 分区，系统包不受影响。")
            }
            .confirmationDialog(
                "删除模拟器",
                isPresented: Binding(
                    get: { instanceToDelete != nil },
                    set: { if !$0 { instanceToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let inst = instanceToDelete {
                    Button("删除「\(inst.name)」", role: .destructive) {
                        runtime.storage.deleteInstance(inst)
                        instanceToDelete = nil
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除该模拟器的配置与用户数据分区，已导入的系统包保留。")
            }
            .confirmationDialog(
                "删除系统包",
                isPresented: Binding(
                    get: { packageToDelete != nil },
                    set: { if !$0 { packageToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let pkg = packageToDelete {
                    Button("删除「\(pkg.name)」", role: .destructive) {
                        runtime.storage.deletePackage(pkg)
                        packageToDelete = nil
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除系统包将同时移除依赖该系统包的所有模拟器实例。")
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .onAppear {
                runtime.storage.refresh()
                runtime.refreshJitStatus()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    runtime.refreshJitStatus()
                }
            }
        }
    }

    private var workingBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                Text(runtime.storage.statusMessage ?? "正在处理")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if runtime.storage.workProgress > 0 {
                    Text("\(Int((runtime.storage.workProgress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if runtime.storage.workProgress > 0 {
                ProgressView(value: runtime.storage.workProgress)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                runtime.clearError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var jitCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("JIT 加速 (StikDebug)", systemImage: "bolt.fill")
                    .font(.headline)
                    .foregroundStyle(runtime.jitState.isReady ? .green : .primary)
                Spacer()
                Text(runtime.jitState.badgeText)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        (runtime.jitState.isReady ? Color.green : Color.secondary).opacity(0.15),
                        in: Capsule()
                    )
                    .foregroundStyle(runtime.jitState.isReady ? .green : .secondary)
            }

            if case .failed(let message) = runtime.jitState {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if runtime.jitState.isReady {
                Text("已就绪，启动时将使用 JIT 执行引擎。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("未启用时使用 Gadgets 引擎；通过 StikDebug 启用 JIT 可提升运行性能。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                if runtime.jitState.isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(runtime.jitState.badgeText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取消", role: .cancel) {
                        runtime.cancelStikDebugRequest()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        runtime.requestJitFromStikDebug()
                    } label: {
                        Label(
                            runtime.jitState.isReady ? "JIT 已启用" : "请求 StikDebug JIT",
                            systemImage: runtime.jitState.isReady ? "checkmark.seal.fill" : "bolt.circle.fill"
                        )
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(runtime.jitState.isReady ? .green : .blue)
                    .disabled(runtime.jitState.isReady || runtime.phase.isActive)
                }
            }
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var instancesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("模拟器")
                    .font(.headline)
                Spacer()
                if !runtime.storage.packages.isEmpty {
                    Button {
                        createPreselectedPackage = runtime.storage.packages.first
                        showCreateSheet = true
                    } label: {
                        Label("新建", systemImage: "plus")
                            .font(.footnote.weight(.medium))
                    }
                    .disabled(runtime.storage.isWorking)
                }
            }

            if runtime.storage.instances.isEmpty {
                emptyInstancesCard
            } else {
                ForEach(runtime.storage.instances) { instance in
                    instanceCard(instance)
                }
            }
        }
    }

    private var emptyInstancesCard: some View {
        VStack(spacing: 14) {
            Image(systemName: runtime.storage.packages.isEmpty ? "doc.zipper" : "iphone.gen3")
                .font(.system(size: 36))
                .foregroundStyle(.blue)

            Text(runtime.storage.packages.isEmpty ? "尚未导入系统包" : "尚未创建模拟器")
                .font(.headline)

            Text(
                runtime.storage.packages.isEmpty
                    ? "请导入打包好的 HarmonyOS 系统包 (.zip)，随后可自定义 userdata 分区大小并创建多个模拟器。"
                    : "已检测到可用系统包，点击下方按钮创建您的第一个模拟器实例。"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            if runtime.storage.packages.isEmpty {
                Button {
                    packageToUpdate = nil
                    showZipImporter = true
                } label: {
                    Label("导入系统包 (.zip)", systemImage: "doc.zipper")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .disabled(runtime.storage.isWorking)
            } else {
                Button {
                    createPreselectedPackage = runtime.storage.packages.first
                    showCreateSheet = true
                } label: {
                    Label("新建模拟器", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .disabled(runtime.storage.isWorking)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func instanceCard(_ instance: HarmonyInstance) -> some View {
        let pkg = runtime.storage.package(for: instance)
        let ready = pkg.map { runtime.storage.isPackageValid($0) } ?? false
        let usedBytes = runtime.storage.userdataAllocatedBytes(for: instance)
        let isSuspended = runtime.phase == .suspended && runtime.activeInstance?.id == instance.id

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.blue, Color.cyan.opacity(0.85)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 48, height: 48)
                    Image(systemName: pkg?.resolvedDeviceType.systemImage ?? "iphone.gen3")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(instance.name)
                        .font(.headline)
                    Text(pkg?.name ?? "缺少系统包")
                        .font(.caption)
                        .foregroundStyle(ready ? Color.secondary : Color.orange)
                }

                Spacer()

                Menu {
                    if isSuspended {
                        Button(role: .destructive) {
                            runtime.requestStop()
                        } label: {
                            Label("彻底关机（清除挂起 RAM）", systemImage: "stop.circle")
                        }
                        Divider()
                    }
                    Button {
                        editingInstance = instance
                    } label: {
                        Label("编辑配置", systemImage: "slider.horizontal.3")
                    }
                    if let pkg {
                        Button {
                            packageToUpdate = pkg
                            showZipImporter = true
                        } label: {
                            Label("增量更新系统分区 (.zip)", systemImage: "arrow.down.doc")
                        }
                    }
                    Button {
                        instanceToReset = instance
                    } label: {
                        Label("重置数据分区", systemImage: "arrow.counterclockwise")
                    }
                    Divider()
                    Button(role: .destructive) {
                        instanceToDelete = instance
                    } label: {
                        Label("删除模拟器", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .disabled(runtime.storage.isWorking || runtime.phase.isActive)
            }

            HStack(spacing: 8) {
                specBadge("\(instance.memoryMiB) MiB")
                specBadge("\(instance.processorCount) vCPU")
                specBadge("数据 \(instance.userdataSize.title)")
                if usedBytes > 0 {
                    specBadge("已用 \(ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file))")
                }
            }

            HStack(spacing: 10) {
                if isSuspended {
                    Text("已保存 RAM · 可热启动")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                } else {
                    Text(instance.displayPreset.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    runtime.clearError()
                    runtime.requestStart(instance: instance)
                } label: {
                    Label(isSuspended ? "热启动" : "启动", systemImage: isSuspended ? "bolt.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(isSuspended ? .green : .blue)
                .disabled(!ready || runtime.storage.isWorking || runtime.phase.isActive)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func specBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
            .foregroundStyle(.secondary)
    }

    private var packagesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("系统包")
                    .font(.headline)
                Spacer()
                Button {
                    packageToUpdate = nil
                    showZipImporter = true
                } label: {
                    Label("导入 (.zip)", systemImage: "doc.zipper")
                        .font(.footnote.weight(.medium))
                }
                .disabled(runtime.storage.isWorking)
            }

            VStack(alignment: .leading, spacing: 12) {
                if runtime.storage.packages.isEmpty {
                    Text("暂无已导入的系统包。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(runtime.storage.packages) { pkg in
                        let valid = runtime.storage.isPackageValid(pkg)
                        let hasAot = runtime.storage.hasAotBlob(for: pkg)
                        let refCount = runtime.storage.instances.filter { $0.packageId == pkg.id }.count
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: pkg.resolvedDeviceType.systemImage)
                                .font(.title3)
                                .foregroundStyle(valid ? Color.blue : Color.orange)
                                .frame(width: 26)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(pkg.name)
                                        .font(.subheadline.weight(.medium))
                                    Text(pkg.resolvedDeviceType.title)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.blue.opacity(0.12), in: Capsule())
                                        .foregroundStyle(.blue)
                                }
                                if let ver = pkg.harmonyVersion {
                                    let apiStr = pkg.apiLevel.map { " · API \($0)" } ?? ""
                                    let modelStr = pkg.deviceModel.map { " · \($0)" } ?? ""
                                    Text("HarmonyOS \(ver)\(apiStr)\(modelStr)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let rom = pkg.romInfo, !rom.isEmpty {
                                    Text(rom)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                let aotText = hasAot
                                    ? (pkg.aotLibraries.map { "含 AOT (\($0) 库)" } ?? "含 AOT 加速")
                                    : "无 AOT"
                                Text(valid ? "已关联 \(refCount) 个模拟器 · \(aotText)" : "缺少镜像文件")
                                    .font(.caption)
                                    .foregroundStyle(valid ? Color.secondary : Color.orange)
                            }
                            Spacer()
                            HStack(spacing: 14) {
                                Button {
                                    packageToUpdate = pkg
                                    showZipImporter = true
                                } label: {
                                    Image(systemName: "arrow.down.doc")
                                        .font(.subheadline)
                                }
                                .accessibilityLabel("增量更新系统包")
                                .disabled(runtime.storage.isWorking || runtime.phase.isActive)

                                Button(role: .destructive) {
                                    packageToDelete = pkg
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.subheadline)
                                }
                                .accessibilityLabel("删除系统包")
                                .disabled(runtime.storage.isWorking || runtime.phase.isActive)
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var hostMemoryCard: some View {
        let hostMem = runtime.settings.hostMemory
        return VStack(alignment: .leading, spacing: 10) {
            Text("宿主内存")
                .font(.headline)
            LabeledContent("应用可用最大内存", value: hostMem.processLimitText)
            if hostMem.recommendedGuestMaxMiB > 0 {
                LabeledContent("建议客户机上限", value: "\(hostMem.recommendedGuestMaxMiB) MiB")
            }
            LabeledContent("设备物理内存", value: hostMem.physicalMemoryText)
            if runtime.settings.hdcForwardEnabled {
                let ip = HostNetworkInfo.localWiFiIPv4()
                LabeledContent("局域网 HDC", value: ip.map { "\($0):5555" } ?? "未连接 Wi-Fi")
            }
        }
        .font(.subheadline)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func openLocalZipPicker() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        var found: [URL] = []
        if let docs {
            let candidates = (try? FileManager.default.contentsOfDirectory(
                at: docs,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            found.append(contentsOf: candidates.filter { $0.pathExtension.lowercased() == "zip" })
            let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)
            let inboxItems = (try? FileManager.default.contentsOfDirectory(
                at: inbox,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            found.append(contentsOf: inboxItems.filter { $0.pathExtension.lowercased() == "zip" })
        }
        localZipFiles = found.sorted { $0.lastPathComponent < $1.lastPathComponent }
        showLocalZipPicker = true
    }

    private var localZipPickerSheet: some View {
        NavigationStack {
            List {
                if localZipFiles.isEmpty {
                    Section {
                        Text("未在应用文档目录中找到 .zip 文件。")
                            .foregroundStyle(.secondary)
                    } footer: {
                        Text("请打开 iOS「文件」App →「我的 iPhone」→「Harmonium」，将系统包 .zip 拷贝或移动到该目录后重试。")
                    }
                } else {
                    Section {
                        ForEach(localZipFiles, id: \.path) { url in
                            Button {
                                showLocalZipPicker = false
                                handlePickedZipURL(url)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(url.lastPathComponent)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } footer: {
                        Text("从应用文档目录导入不依赖系统 FileProvider 书签授权，适用于所有签名与安装方式。")
                    }
                }
            }
            .navigationTitle("文档目录中的系统包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { showLocalZipPicker = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新") { openLocalZipPicker() }
                }
            }
        }
    }

    private func handlePickedZipURL(_ url: URL) {
        let targetUpdatePkg = packageToUpdate
        packageToUpdate = nil

        let tmpPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let inboxPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
        let stdPath = url.standardizedFileURL.path
        let shouldCleanupTempCopy = stdPath.hasPrefix(tmpPath) || (inboxPath.map { stdPath.hasPrefix($0) } ?? false)

        if let targetUpdatePkg {
            if runtime.phase == .suspended && runtime.activeInstance?.packageId == targetUpdatePkg.id {
                runtime.requestStop()
            }
            Task {
                defer {
                    if shouldCleanupTempCopy {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                do {
                    let (updated, files) = try await runtime.storage.updateSystemPackageZip(targetUpdatePkg, from: url)
                    let fileList = files.sorted().joined(separator: "、")
                    alertMessage = "已增量更新系统包「\(updated.name)」：\n\(fileList)\n\n已保留所有模拟器的 userdata 与 cache 分区。"
                } catch {
                    alertMessage = "增量更新失败：\(error.localizedDescription)"
                }
            }
        } else {
            Task {
                defer {
                    if shouldCleanupTempCopy {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                do {
                    let pkg = try await runtime.storage.importSystemPackageZip(from: url)
                    createPreselectedPackage = pkg
                    showCreateSheet = true
                } catch {
                    alertMessage = "导入系统包失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func resetInstance(_ instance: HarmonyInstance, size: HarmonyUserdataSize) {
        instanceToReset = nil
        Task {
            do {
                try await runtime.storage.ensureInstanceDisks(for: instance, reset: true, overrideSize: size)
                alertMessage = "已重置「\(instance.name)」的数据分区为 \(size.title)。"
            } catch {
                alertMessage = "重置失败：\(error.localizedDescription)"
            }
        }
    }
}

/// Uses `UIDocumentPickerViewController(..., asCopy: true)` instead of SwiftUI `.fileImporter`
/// (which forces `asCopy: false` and fails with `NSCocoaErrorDomain Code=257` bookmark resolution
/// errors on non-LiveContainer / sideloaded iOS installs). On APFS ("On My iPhone"), `asCopy: true`
/// uses copy-on-write cloning and delivers a directly readable URL in the app sandbox.
private struct ZipDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.zip, .archive], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }
    }
}
