// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

/// Streaming ZIP / ZIP64 extractor powered by system zlib.
/// Handles archives with > 4 GiB entries (such as `system.patched.img`) using < 1 MiB RAM.
nonisolated enum ZipExtractor {
    enum ZipError: LocalizedError {
        case cannotOpen
        case invalidArchive(String)
        case unsupportedCompression(UInt16)
        case decompressionFailed(Int32)
        case ioFailed(String)

        var errorDescription: String? {
            switch self {
            case .cannotOpen: "无法打开压缩包文件"
            case .invalidArchive(let detail): "无效的 Zip 归档：\(detail)"
            case .unsupportedCompression(let method): "不支持的 Zip 压缩方式 (\(method))"
            case .decompressionFailed(let code): "解压数据失败 (zlib \(code))"
            case .ioFailed(let detail): "磁盘读写失败：\(detail)"
            }
        }
    }

    private struct CentralEntry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    static func extractMatchingFiles(
        from zipURL: URL,
        to destinationDir: URL,
        allowedFileNames: Set<String>,
        progress: @Sendable (Double, String) -> Void
    ) throws -> [String] {
        let fh = try FileHandle(forReadingFrom: zipURL)
        defer { try? fh.close() }

        let fileSize = try fh.seekToEnd()
        let entries = try parseCentralDirectory(fileHandle: fh, fileSize: fileSize)
        let targets = entries.filter { entry in
            let base = (entry.name as NSString).lastPathComponent
            return !entry.name.hasSuffix("/") && allowedFileNames.contains(base)
        }
        guard !targets.isEmpty else {
            throw ZipError.invalidArchive("归档内未找到所需镜像文件")
        }

        let totalBytes = max(1, targets.reduce(UInt64(0)) { $0 + $1.uncompressedSize })
        var writtenTotal: UInt64 = 0
        var extractedNames: [String] = []
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        for entry in targets {
            let baseName = (entry.name as NSString).lastPathComponent
            let outURL = destinationDir.appendingPathComponent(baseName)
            if fm.fileExists(atPath: outURL.path) {
                try fm.removeItem(at: outURL)
            }
            progress(Double(writtenTotal) / Double(totalBytes), baseName)
            try extractEntry(entry, from: fh, to: outURL) { delta in
                writtenTotal += delta
                progress(min(1.0, Double(writtenTotal) / Double(totalBytes)), baseName)
            }
            extractedNames.append(baseName)
        }
        progress(1.0, "完成")
        return extractedNames
    }

    private static func parseCentralDirectory(fileHandle fh: FileHandle, fileSize: UInt64) throws -> [CentralEntry] {
        // Search last 65 KiB for End of Central Directory (0x06054b50).
        let searchLen = Int(min(fileSize, 65_557))
        let searchStart = fileSize - UInt64(searchLen)
        try fh.seek(toOffset: searchStart)
        guard let tail = try fh.read(upToCount: searchLen), tail.count >= 22 else {
            throw ZipError.invalidArchive("文件过小")
        }

        var eocdPos: Int?
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            if readUInt32(tail, i) == 0x0605_4b50 {
                eocdPos = i
                break
            }
        }
        guard let eocdIdx = eocdPos else {
            throw ZipError.invalidArchive("未找到 EOCD 记录")
        }

        var totalEntries = UInt64(readUInt16(tail, eocdIdx + 10))
        var cdSize = UInt64(readUInt32(tail, eocdIdx + 12))
        var cdOffset = UInt64(readUInt32(tail, eocdIdx + 16))

        // Check for ZIP64 EOCD Locator (0x07064b50) 20 bytes before EOCD.
        if eocdIdx >= 20 && readUInt32(tail, eocdIdx - 20) == 0x0706_4b50 {
            let zip64EocdOffset = readUInt64(tail, eocdIdx - 20 + 8)
            try fh.seek(toOffset: zip64EocdOffset)
            guard let z64 = try fh.read(upToCount: 56), z64.count == 56,
                  readUInt32(z64, 0) == 0x0606_4b50 else {
                throw ZipError.invalidArchive("ZIP64 EOCD 损坏")
            }
            totalEntries = readUInt64(z64, 32)
            cdSize = readUInt64(z64, 40)
            cdOffset = readUInt64(z64, 48)
        }

        guard cdSize > 0, cdSize <= 64 * 1024 * 1024, cdOffset + cdSize <= fileSize else {
            throw ZipError.invalidArchive("Central Directory 偏移异常")
        }

        try fh.seek(toOffset: cdOffset)
        guard let cdData = try fh.read(upToCount: Int(cdSize)), cdData.count == Int(cdSize) else {
            throw ZipError.invalidArchive("读取 Central Directory 失败")
        }

        var entries: [CentralEntry] = []
        entries.reserveCapacity(Int(min(totalEntries, 256)))
        var cursor = 0
        while cursor + 46 <= cdData.count {
            guard readUInt32(cdData, cursor) == 0x0201_4b50 else { break }
            let method = readUInt16(cdData, cursor + 10)
            var compSize = UInt64(readUInt32(cdData, cursor + 20))
            var uncompSize = UInt64(readUInt32(cdData, cursor + 24))
            let nameLen = Int(readUInt16(cdData, cursor + 28))
            let extraLen = Int(readUInt16(cdData, cursor + 30))
            let commentLen = Int(readUInt16(cdData, cursor + 32))
            var localOff = UInt64(readUInt32(cdData, cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextEntry = extraStart + extraLen + commentLen
            guard nextEntry <= cdData.count else { break }

            let name = String(data: cdData[nameStart..<extraStart], encoding: .utf8) ?? ""

            // Parse ZIP64 Extended Information Extra Field (header ID 0x0001).
            var eCursor = extraStart
            let extraEnd = extraStart + extraLen
            while eCursor + 4 <= extraEnd {
                let headerId = readUInt16(cdData, eCursor)
                let dataSize = Int(readUInt16(cdData, eCursor + 2))
                let fieldStart = eCursor + 4
                let fieldEnd = fieldStart + dataSize
                guard fieldEnd <= extraEnd else { break }
                if headerId == 0x0001 {
                    var fPos = fieldStart
                    if uncompSize == 0xFFFF_FFFF, fPos + 8 <= fieldEnd {
                        uncompSize = readUInt64(cdData, fPos); fPos += 8
                    }
                    if compSize == 0xFFFF_FFFF, fPos + 8 <= fieldEnd {
                        compSize = readUInt64(cdData, fPos); fPos += 8
                    }
                    if localOff == 0xFFFF_FFFF, fPos + 8 <= fieldEnd {
                        localOff = readUInt64(cdData, fPos); fPos += 8
                    }
                }
                eCursor = fieldEnd
            }

            entries.append(CentralEntry(
                name: name,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOff
            ))
            cursor = nextEntry
        }
        return entries
    }

    private static func extractEntry(
        _ entry: CentralEntry,
        from fh: FileHandle,
        to outURL: URL,
        onProgress: (UInt64) -> Void
    ) throws {
        try fh.seek(toOffset: entry.localHeaderOffset)
        guard let localHdr = try fh.read(upToCount: 30), localHdr.count == 30,
              readUInt32(localHdr, 0) == 0x0403_4b50 else {
            throw ZipError.invalidArchive("本地文件头损坏: \(entry.name)")
        }
        let nameLen = UInt64(readUInt16(localHdr, 26))
        let extraLen = UInt64(readUInt16(localHdr, 28))
        let dataOffset = entry.localHeaderOffset + 30 + nameLen + extraLen
        try fh.seek(toOffset: dataOffset)

        let outFd = open(outURL.path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        guard outFd >= 0 else {
            throw ZipError.ioFailed("无法创建 \(outURL.lastPathComponent)")
        }
        defer { close(outFd) }

        let chunkSize = 256 * 1024
        var reportedSinceLast: UInt64 = 0
        let reportThreshold: UInt64 = 4 * 1024 * 1024

        switch entry.compressionMethod {
        case 0: // Stored
            var remaining = entry.compressedSize
            while remaining > 0 {
                let toRead = Int(min(UInt64(chunkSize), remaining))
                guard let chunk = try fh.read(upToCount: toRead), !chunk.isEmpty else {
                    throw ZipError.ioFailed("读取提前结束")
                }
                try writeAll(chunk, to: outFd)
                remaining -= UInt64(chunk.count)
                reportedSinceLast += UInt64(chunk.count)
                if reportedSinceLast >= reportThreshold || remaining == 0 {
                    onProgress(reportedSinceLast)
                    reportedSinceLast = 0
                }
            }

        case 8: // Deflate
            var stream = z_stream()
            let initRc = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard initRc == Z_OK else {
                throw ZipError.decompressionFailed(initRc)
            }
            defer { inflateEnd(&stream) }

            var outBuf = [UInt8](repeating: 0, count: chunkSize)
            var remaining = entry.compressedSize
            while remaining > 0 {
                let toRead = Int(min(UInt64(chunkSize), remaining))
                guard let inChunk = try fh.read(upToCount: toRead), !inChunk.isEmpty else {
                    throw ZipError.ioFailed("压缩流读取提前结束")
                }
                remaining -= UInt64(inChunk.count)

                try inChunk.withUnsafeBytes { inPtr in
                    stream.next_in = UnsafeMutablePointer(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = uInt(inChunk.count)

                    while stream.avail_in > 0 {
                        var status: Int32 = Z_OK
                        let produced: Int = outBuf.withUnsafeMutableBytes { outPtr in
                            stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                            stream.avail_out = uInt(chunkSize)
                            status = inflate(&stream, Z_NO_FLUSH)
                            return chunkSize - Int(stream.avail_out)
                        }
                        if produced > 0 {
                            try writeAll(outBuf[0..<produced], to: outFd)
                            reportedSinceLast += UInt64(produced)
                            if reportedSinceLast >= reportThreshold {
                                onProgress(reportedSinceLast)
                                reportedSinceLast = 0
                            }
                        }
                        if status == Z_STREAM_END {
                            return
                        }
                        if status != Z_OK && status != Z_BUF_ERROR {
                            throw ZipError.decompressionFailed(status)
                        }
                    }
                }
            }
            if reportedSinceLast > 0 {
                onProgress(reportedSinceLast)
            }

        default:
            throw ZipError.unsupportedCompression(entry.compressionMethod)
        }
    }

    private static func writeAll<C: ContiguousBytes>(_ bytes: C, to fd: Int32) throws {
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 {
                    throw ZipError.ioFailed("写入失败 (errno \(errno))")
                }
                written += n
            }
        }
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset])
            | (UInt16(data[data.startIndex + offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[data.startIndex + offset])
            | (UInt32(data[data.startIndex + offset + 1]) << 8)
            | (UInt32(data[data.startIndex + offset + 2]) << 16)
            | (UInt32(data[data.startIndex + offset + 3]) << 24)
    }

    private static func readUInt64(_ data: Data, _ offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32(data, offset))
        let hi = UInt64(readUInt32(data, offset + 4))
        return lo | (hi << 32)
    }
}
