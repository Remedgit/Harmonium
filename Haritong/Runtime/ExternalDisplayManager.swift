// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import GuestHostCore
import MetalKit
import Observation
import UIKit

/// Manages an attached USB-C / DisplayPort / HDMI external monitor via iOS
/// `UIWindowSceneSessionRoleExternalDisplayNonInteractive`.
@MainActor
@Observable
final class ExternalDisplayManager {
    static let shared = ExternalDisplayManager()

    private(set) var isConnected = false
    private(set) var screenPixelSize: CGSize = .zero
    private(set) var externalMetalView: GuestMetalView?

    fileprivate var externalWindow: UIWindow?

    private init() {}

    fileprivate func attach(windowScene: UIWindowScene) {
        let screen = windowScene.screen
        screen.overscanCompensation = .none
        let nativeBounds = screen.nativeBounds
        let window = UIWindow(windowScene: windowScene)
        window.backgroundColor = .black

        let device = MTLCreateSystemDefaultDevice()
        let metalView = GuestMetalView(frame: window.bounds, device: device)
        metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        metalView.scale = .native
        metalView.isPaused = true
        metalView.enableSetNeedsDisplay = true
        metalView.autoResizeDrawable = false
        metalView.isMultipleTouchEnabled = false

        let rootVC = UIViewController()
        rootVC.view = metalView
        window.rootViewController = rootVC
        window.isHidden = false

        self.externalWindow = window
        self.externalMetalView = metalView
        self.screenPixelSize = nativeBounds.size
        self.isConnected = true
    }

    fileprivate func detach(windowScene: UIWindowScene) {
        guard externalWindow?.windowScene === windowScene else { return }
        externalWindow?.isHidden = true
        externalWindow?.rootViewController = nil
        externalWindow = nil
        externalMetalView = nil
        screenPixelSize = .zero
        isConnected = false
    }

    /// Computes a clean even-aligned guest resolution for the external DP monitor,
    /// capped at 2560x1600 to keep Metal 4 / Virgl frame rates smooth on iPhone.
    var recommendedGuestResolution: (width: UInt32, height: UInt32, dpi: UInt32) {
        let rawW = max(1280.0, Double(screenPixelSize.width))
        let rawH = max(720.0, Double(screenPixelSize.height))
        let maxW = 2560.0
        let maxH = 1600.0
        let scale = min(1.0, min(maxW / rawW, maxH / rawH))
        let w = UInt32(max(1280, Int((rawW * scale).rounded()) & ~1))
        let h = UInt32(max(720, Int((rawH * scale).rounded()) & ~1))
        return (w, h, 160)
    }
}

/// UIKit scene delegate registered under `UIWindowSceneSessionRoleExternalDisplayNonInteractive`
/// in `Info.plist`. Automatically projects a full-screen Metal canvas onto any connected DP/HDMI monitor.
@objc(ExternalDisplaySceneDelegate)
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        MainActor.assumeIsolated {
            ExternalDisplayManager.shared.attach(windowScene: windowScene)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        MainActor.assumeIsolated {
            ExternalDisplayManager.shared.detach(windowScene: windowScene)
        }
    }
}
