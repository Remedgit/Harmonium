// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import UIKit

/// StikDebug URL request builder (mirrors Andarium's `StikDebugRequest`).
nonisolated enum StikDebugRequest {
    static let scheme = "stikdebug"
    static let probe = URL(string: "\(scheme)://")!
    static let script = "universal.js"
    static let waitLimit: TimeInterval = 90
    static let pollInterval = Duration.milliseconds(500)

    static func url(bundleIdentifier: String, processIdentifier: Int32) -> URL? {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encodedId = bundleIdentifier.addingPercentEncoding(withAllowedCharacters: unreserved),
              !encodedId.isEmpty else {
            return nil
        }
        return URL(
            string: "\(scheme)://enable-jit?bundle-id=\(encodedId)&pid=\(processIdentifier)&script-name=\(script)"
        )
    }
}

enum StikDebugJitState: Equatable, Sendable {
    case idle
    case waitingForAttach
    case preparingMemory
    case ready(memoryMiB: Int, cpuCount: Int)
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .waitingForAttach, .preparingMemory: true
        default: false
        }
    }

    var badgeText: String {
        switch self {
        case .idle: "未启用"
        case .waitingForAttach: "等待附加"
        case .preparingMemory: "准备内存"
        case .ready: "已就绪"
        case .failed: "未就绪"
        }
    }
}

@MainActor
enum StikDebugLauncher {
    static var isInstalled: Bool {
        UIApplication.shared.canOpenURL(StikDebugRequest.probe)
    }

    static var currentBundleIdentifier: String? {
        Bundle.main.bundleIdentifier
    }

    static func openStikDebug() async -> Bool {
        guard let bundleId = currentBundleIdentifier,
              let url = StikDebugRequest.url(bundleIdentifier: bundleId, processIdentifier: getpid()) else {
            return false
        }
        return await UIApplication.shared.open(url, options: [:])
    }
}
