// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Observation

private struct HarmonyRegistryFile: Codable {
    var packages: [HarmonyPackage]
    var instances: [HarmonyInstance]
}

@MainActor
@Observable
final class HarmonyStorage {
    nonisolated static let requiredImageNames: [String] = [
        "ramdisk.img",
        "system.patched.img",
        "vendor.patched.img",
        "sys_prod.patched.img",
    ]

    let rootDirectory: URL
    let packagesDirectory: URL
    let instancesDirectory: URL
    private let registryURL: URL

    private(set) var packages: [HarmonyPackage] = []
    private(set) var instances: [HarmonyInstance] = []
    private(set) var isWorking = false
    private(set) var workProgress: Double = 0
    private(set) var statusMessage: String?

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.rootDirectory = docs.appendingPathComponent("HarmonyOS", isDirectory: true)
        self.packagesDirectory = rootDirectory.appendingPathComponent("packages", isDirectory: true)
        self.instancesDirectory = rootDirectory.appendingPathComponent("instances", isDirectory: true)
        self.registryURL = rootDirectory.appendingPathComponent("registry.json")

        let fm = FileManager.default
        try? fm.createDirectory(at: packagesDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: instancesDirectory, withIntermediateDirectories: true)
        loadRegistry()
        migrateLegacyImagesIfPresent()
    }

    func packageDirectory(for package: HarmonyPackage) -> URL {
        packagesDirectory.appendingPathComponent(package.folderName, isDirectory: true)
    }

    func instanceDirectory(for instance: HarmonyInstance) -> URL {
        instancesDirectory.appendingPathComponent(instance.id.uuidString, isDirectory: true)
    }

    func package(for instance: HarmonyInstance) -> HarmonyPackage? {
        packages.first { $0.id == instance.packageId }
    }

    func isPackageValid(_ package: HarmonyPackage) -> Bool {
        let dir = packageDirectory(for: package)
        let fm = FileManager.default
        return Self.requiredImageNames.allSatisfy { name in
            let path = dir.appendingPathComponent(name).path
            let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            return fm.fileExists(atPath: path) && size > 0
        }
    }

    func hasAotBlob(for package: HarmonyPackage) -> Bool {
        let path = packageDirectory(for: package).appendingPathComponent("aot.bin").path
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        return FileManager.default.fileExists(atPath: path) && size > 0
    }

    func userdataAllocatedBytes(for instance: HarmonyInstance) -> Int64 {
        let ud = instanceDirectory(for: instance).appendingPathComponent("userdata.img")
        guard let vals = try? ud.resourceValues(forKeys: [.fileAllocatedSizeKey, .totalFileAllocatedSizeKey]) else {
            return 0
        }
        return Int64(vals.totalFileAllocatedSize ?? vals.fileAllocatedSize ?? 0)
    }

    func refresh() {
        loadRegistry()
        migrateLegacyImagesIfPresent()
    }

    /// Imports a single HarmonyOS system package `.zip` archive into `packages/<id>/`.
    func importSystemPackageZip(from url: URL, customName: String? = nil) async throws -> HarmonyPackage {
        isWorking = true
        workProgress = 0
        statusMessage = "正在解压系统包"
        defer {
            isWorking = false
            workProgress = 0
            statusMessage = nil
        }

        let pkgId = UUID()
        let folderName = pkgId.uuidString
        let targetDir = packagesDirectory.appendingPathComponent(folderName, isDirectory: true)
        let allowed = Set(Self.requiredImageNames + ["manifest.json", "aot.bin"])

        let extracted: [String] = try await Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            return try ZipExtractor.extractMatchingFiles(
                from: url,
                to: targetDir,
                allowedFileNames: allowed
            ) { pct, file in
                Task { @MainActor [weak self] in
                    self?.workProgress = pct
                    self?.statusMessage = "正在解压 \(file)"
                }
            }
        }.value

        let extractedSet = Set(extracted)
        let missing = Self.requiredImageNames.filter { !extractedSet.contains($0) }
        if !missing.isEmpty {
            try? FileManager.default.removeItem(at: targetDir)
            throw NSError(
                domain: "HaritongStorage",
                code: 20,
                userInfo: [NSLocalizedDescriptionKey: "系统包缺少镜像：\(missing.joined(separator: ", "))"]
            )
        }

        var manifest: HarmonyPackageManifest?
        let manifestURL = targetDir.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL) {
            manifest = try? JSONDecoder().decode(HarmonyPackageManifest.self, from: data)
        }

        var resolvedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if resolvedName.isEmpty {
            if let mName = manifest?.name, !mName.isEmpty {
                resolvedName = mName
            } else {
                resolvedName = url.deletingPathExtension().lastPathComponent
            }
        }

        let aotPresent = extractedSet.contains("aot.bin")
        let resolvedDeviceType = manifest?.deviceType.flatMap { HarmonyDeviceType(rawValue: $0) } ?? .phone

        let pkg = HarmonyPackage(
            id: pkgId,
            name: resolvedName,
            folderName: folderName,
            createdAt: Date(),
            harmonyVersion: manifest?.harmonyVersion,
            apiLevel: manifest?.apiLevel,
            deviceType: resolvedDeviceType,
            deviceModel: manifest?.deviceModel,
            romInfo: manifest?.romInfo,
            hasAot: aotPresent,
            aotLibraries: aotPresent ? manifest?.aotLibraries : nil,
            defaultResolution: manifest?.defaultResolution
        )
        packages.append(pkg)
        saveRegistry()
        return pkg
    }

    /// Incrementally updates an existing system package from a `.zip` archive (full or partial).
    /// Replaces only the system files contained in the archive (`system.patched.img`, `sys_prod.patched.img`,
    /// `vendor.patched.img`, `ramdisk.img`, `aot.bin`, `manifest.json`) without touching any instance's
    /// `userdata.img` or `cache.img`.
    func updateSystemPackageZip(_ pkg: HarmonyPackage, from url: URL) async throws -> (HarmonyPackage, [String]) {
        isWorking = true
        workProgress = 0
        statusMessage = "正在增量更新系统包"
        defer {
            isWorking = false
            workProgress = 0
            statusMessage = nil
        }

        let targetDir = packageDirectory(for: pkg)
        let stagingDir = targetDir.appendingPathComponent(".update_staging_\(UUID().uuidString)", isDirectory: true)
        let allowed = Set(Self.requiredImageNames + ["manifest.json", "aot.bin"])

        let extracted: [String] = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stagingDir) }

            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let files = try ZipExtractor.extractMatchingFiles(
                from: url,
                to: stagingDir,
                allowedFileNames: allowed
            ) { pct, file in
                Task { @MainActor [weak self] in
                    self?.workProgress = pct
                    self?.statusMessage = "正在更新 \(file)"
                }
            }

            if files.isEmpty {
                throw NSError(
                    domain: "HaritongStorage",
                    code: 21,
                    userInfo: [NSLocalizedDescriptionKey: "压缩包中未包含可更新的系统分区文件（如 system.patched.img、sys_prod.patched.img、vendor.patched.img、ramdisk.img、aot.bin）。"]
                )
            }

            for fileName in files {
                let src = stagingDir.appendingPathComponent(fileName)
                let dst = targetDir.appendingPathComponent(fileName)
                if fm.fileExists(atPath: dst.path) {
                    try fm.removeItem(at: dst)
                }
                try fm.moveItem(at: src, to: dst)
            }
            return files
        }.value

        var manifest: HarmonyPackageManifest?
        let manifestURL = targetDir.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL) {
            manifest = try? JSONDecoder().decode(HarmonyPackageManifest.self, from: data)
        }

        let aotPresent = FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("aot.bin").path)
        var updated = pkg
        if let mName = manifest?.name, !mName.isEmpty {
            updated.name = mName
        }
        if let ver = manifest?.harmonyVersion { updated.harmonyVersion = ver }
        if let api = manifest?.apiLevel { updated.apiLevel = api }
        if let dt = manifest?.deviceType.flatMap({ HarmonyDeviceType(rawValue: $0) }) { updated.deviceType = dt }
        if let model = manifest?.deviceModel { updated.deviceModel = model }
        if let rom = manifest?.romInfo { updated.romInfo = rom }
        if let res = manifest?.defaultResolution { updated.defaultResolution = res }
        updated.hasAot = aotPresent
        updated.aotLibraries = aotPresent ? (manifest?.aotLibraries ?? pkg.aotLibraries) : nil

        if let idx = packages.firstIndex(where: { $0.id == pkg.id }) {
            packages[idx] = updated
            saveRegistry()
        }
        return (updated, extracted)
    }

    /// Creates a new independent emulator instance with its own sparse ext4 `userdata.img` and `cache.img`.
    func createInstance(
        name: String,
        package: HarmonyPackage,
        userdataSize: HarmonyUserdataSize,
        memoryMiB: Int,
        processorCount: Int,
        displayPreset: HarmonyDisplayPreset,
        engineMode: HarmonyEngineMode,
        warmResumeEnabled: Bool = true
    ) async throws -> HarmonyInstance {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "HarmonyOS \(instances.count + 1)" : trimmed
        let instance = HarmonyInstance(
            id: UUID(),
            name: finalName,
            packageId: package.id,
            userdataSize: userdataSize,
            memoryMiB: memoryMiB,
            processorCount: processorCount,
            displayPreset: displayPreset,
            engineMode: engineMode,
            warmResumeEnabled: warmResumeEnabled,
            createdAt: Date()
        )
        try await ensureInstanceDisks(for: instance, reset: true)
        instances.append(instance)
        saveRegistry()
        return instance
    }

    func updateInstance(_ updated: HarmonyInstance) {
        guard let idx = instances.firstIndex(where: { $0.id == updated.id }) else { return }
        instances[idx] = updated
        saveRegistry()
    }

    func deleteInstance(_ instance: HarmonyInstance) {
        try? FileManager.default.removeItem(at: instanceDirectory(for: instance))
        instances.removeAll { $0.id == instance.id }
        saveRegistry()
    }

    func deletePackage(_ pkg: HarmonyPackage) {
        // Also remove instances bound to this package.
        let bound = instances.filter { $0.packageId == pkg.id }
        for inst in bound {
            try? FileManager.default.removeItem(at: instanceDirectory(for: inst))
        }
        instances.removeAll { $0.packageId == pkg.id }
        try? FileManager.default.removeItem(at: packageDirectory(for: pkg))
        packages.removeAll { $0.id == pkg.id }
        saveRegistry()
    }

    func ensureInstanceDisks(
        for instance: HarmonyInstance,
        reset: Bool = false,
        overrideSize: HarmonyUserdataSize? = nil
    ) async throws {
        isWorking = true
        statusMessage = reset ? "正在初始化数据分区" : "正在检查数据分区"
        defer {
            isWorking = false
            statusMessage = nil
        }

        let targetSize = overrideSize ?? instance.userdataSize
        let dir = instanceDirectory(for: instance)
        let udTemplate = Bundle.main.url(forResource: targetSize.templateResourceName, withExtension: "gz")
        let cacheTemplate = Bundle.main.url(forResource: "cache-66m.sext4", withExtension: "gz")

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)

            let userdataURL = dir.appendingPathComponent("userdata.img")
            if reset || !fm.fileExists(atPath: userdataURL.path) {
                guard let tmpl = udTemplate else {
                    throw NSError(
                        domain: "HaritongStorage",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "缺少内置模板 \(targetSize.templateResourceName).gz"]
                    )
                }
                try Self.expandSparseExt4(from: tmpl, to: userdataURL)
            }

            let cacheURL = dir.appendingPathComponent("cache.img")
            if reset || !fm.fileExists(atPath: cacheURL.path) {
                guard let tmpl = cacheTemplate else {
                    throw NSError(
                        domain: "HaritongStorage",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "缺少内置模板 cache-66m.sext4.gz"]
                    )
                }
                try Self.expandSparseExt4(from: tmpl, to: cacheURL)
            }
        }.value

        if let overrideSize, overrideSize != instance.userdataSize {
            var updated = instance
            updated.userdataSize = overrideSize
            updateInstance(updated)
        }
    }

    private func loadRegistry() {
        guard let data = try? Data(contentsOf: registryURL),
              let decoded = try? JSONDecoder().decode(HarmonyRegistryFile.self, from: data) else {
            return
        }
        packages = decoded.packages
        instances = decoded.instances
    }

    private func saveRegistry() {
        let payload = HarmonyRegistryFile(packages: packages, instances: instances)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: registryURL, options: .atomic)
        }
    }

    /// Migrates legacy `Documents/HarmonyOS/images/` directory into a registered package automatically.
    private func migrateLegacyImagesIfPresent() {
        let legacyDir = rootDirectory.appendingPathComponent("images", isDirectory: true)
        let fm = FileManager.default
        let hasAll = Self.requiredImageNames.allSatisfy {
            fm.fileExists(atPath: legacyDir.appendingPathComponent($0).path)
        }
        guard hasAll, packages.isEmpty else { return }

        let pkgId = UUID()
        let dest = packagesDirectory.appendingPathComponent(pkgId.uuidString, isDirectory: true)
        do {
            try fm.moveItem(at: legacyDir, to: dest)
            let pkg = HarmonyPackage(
                id: pkgId,
                name: "HarmonyOS 7.0.0.130",
                folderName: pkgId.uuidString,
                createdAt: Date()
            )
            packages.append(pkg)
            saveRegistry()
        } catch {
            // Leave legacy dir untouched if move fails.
        }
    }

    /// Expands a compact `SEXT4` gzipped sparse-block template into a true APFS sparse ext4 image.
    nonisolated private static func expandSparseExt4(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            try fm.removeItem(at: dst)
        }
        guard let gz = gzopen(src.path, "rb") else {
            throw NSError(domain: "HaritongStorage", code: 10, userInfo: [NSLocalizedDescriptionKey: "无法打开模板: \(src.lastPathComponent)"])
        }
        defer { gzclose(gz) }

        func readExact(_ count: Int) throws -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: count)
            var got = 0
            while got < count {
                let n = buf.withUnsafeMutableBytes { ptr -> Int32 in
                    gzread(gz, ptr.baseAddress!.advanced(by: got), UInt32(count - got))
                }
                if n <= 0 {
                    throw NSError(domain: "HaritongStorage", code: 11, userInfo: [NSLocalizedDescriptionKey: "模板数据不完整"])
                }
                got += Int(n)
            }
            return buf
        }

        // Header: 8-byte magic "SEXT4\0\0\0", uint64 totalSize, uint32 blockSize, uint32 numBlocks (24 bytes)
        let hdr = try readExact(24)
        let magic = Array("SEXT4\0\0\0".utf8)
        guard Array(hdr[0..<8]) == magic else {
            throw NSError(domain: "HaritongStorage", code: 12, userInfo: [NSLocalizedDescriptionKey: "模板格式无效"])
        }
        let totalSize = hdr.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
        let blockSize = Int(hdr.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) })
        let numBlocks = Int(hdr.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self) })

        let fd = open(dst.path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw NSError(domain: "HaritongStorage", code: 13, userInfo: [NSLocalizedDescriptionKey: "无法创建 \(dst.lastPathComponent)"])
        }
        defer { close(fd) }

        guard ftruncate(fd, off_t(totalSize)) == 0 else {
            throw NSError(domain: "HaritongStorage", code: 14, userInfo: [NSLocalizedDescriptionKey: "磁盘预分配失败"])
        }

        for _ in 0..<numBlocks {
            let idxBytes = try readExact(8)
            let blkIdx = idxBytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self) }
            let blockData = try readExact(blockSize)
            let off = off_t(blkIdx * UInt64(blockSize))
            let written = blockData.withUnsafeBytes { pwrite(fd, $0.baseAddress, blockSize, off) }
            if written != blockSize {
                throw NSError(domain: "HaritongStorage", code: 15, userInfo: [NSLocalizedDescriptionKey: "写入稀疏块失败"])
            }
        }
    }
}
