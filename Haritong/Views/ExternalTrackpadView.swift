// SPDX-License-Identifier: GPL-2.0-or-later
import GuestHostCore
import SwiftUI
import UIKit

/// Full-screen iPhone companion surface shown while Harmonium projects full-screen
/// onto an external USB-C / DisplayPort / HDMI monitor:
/// - Captures hardware keyboard presses as first responder and forwards them to HarmonyOS.
/// - Turns the iPhone display into a multi-touch trackpad (move, left/right click, two-finger scroll).
struct ExternalTrackpadView: UIViewRepresentable {
    let hardwareInput: GuestHardwareInput
    let controller: HarmonyHardwareInputController
    let active: Bool

    func makeUIView(context: Context) -> TrackpadCanvasView {
        let view = TrackpadCanvasView()
        view.hardwareInput = hardwareInput
        view.controller = controller
        return view
    }

    func updateUIView(_ uiView: TrackpadCanvasView, context: Context) {
        uiView.hardwareInput = hardwareInput
        uiView.controller = controller
        if active && uiView.window != nil && !uiView.isFirstResponder {
            uiView.becomeFirstResponder()
        } else if !active && uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }
}

final class TrackpadCanvasView: UIView {
    var hardwareInput: GuestHardwareInput?
    weak var controller: HarmonyHardwareInputController?

    private var lastPanPoint: CGPoint?
    private var lastScrollPoint: CGPoint?
    private var mouseSensitivity: CGFloat = 1.6

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true

        let singlePan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        singlePan.minimumNumberOfTouches = 1
        singlePan.maximumNumberOfTouches = 1
        addGestureRecognizer(singlePan)

        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerScroll(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        addGestureRecognizer(twoFingerPan)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleLeftClick))
        singleTap.numberOfTouchesRequired = 1
        addGestureRecognizer(singleTap)

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleRightClick))
        twoFingerTap.numberOfTouchesRequired = 2
        addGestureRecognizer(twoFingerTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            becomeFirstResponder()
        }
    }

    // Forward all USB-C / Bluetooth hardware keyboard events directly to HarmonyOS.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key {
                let usage = UInt32(key.keyCode.rawValue)
                if usage != 0 {
                    controller?.hardwareKeyboardUsed()
                    controller?.hardwareKey(usage: usage, pressed: true)
                    handled = true
                }
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key {
                let usage = UInt32(key.keyCode.rawValue)
                if usage != 0 {
                    controller?.hardwareKey(usage: usage, pressed: false)
                    handled = true
                }
            }
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        pressesEnded(presses, with: event)
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        let pt = gr.location(in: self)
        switch gr.state {
        case .began:
            lastPanPoint = pt
            if !isFirstResponder { becomeFirstResponder() }
        case .changed:
            if let prev = lastPanPoint {
                let dx = Int32(((pt.x - prev.x) * mouseSensitivity).rounded())
                let dy = Int32(((pt.y - prev.y) * mouseSensitivity).rounded())
                if dx != 0 || dy != 0 {
                    controller?.hardwarePointerUsed()
                    controller?.hardwareMouse(dx: dx, dy: dy, buttons: 0, wheel: 0, horizontalWheel: 0)
                }
            }
            lastPanPoint = pt
        default:
            lastPanPoint = nil
        }
    }

    @objc private func handleTwoFingerScroll(_ gr: UIPanGestureRecognizer) {
        let pt = gr.location(in: self)
        switch gr.state {
        case .began:
            lastScrollPoint = pt
        case .changed:
            if let prev = lastScrollPoint {
                let wheel = Int32(((pt.y - prev.y) * 3.0).rounded())
                let hwheel = Int32(((pt.x - prev.x) * 3.0).rounded())
                if wheel != 0 || hwheel != 0 {
                    controller?.hardwarePointerUsed()
                    controller?.hardwareMouse(dx: 0, dy: 0, buttons: 0, wheel: wheel, horizontalWheel: hwheel)
                }
            }
            lastScrollPoint = pt
        default:
            lastScrollPoint = nil
        }
    }

    @objc private func handleLeftClick() {
        if !isFirstResponder { becomeFirstResponder() }
        controller?.hardwarePointerUsed()
        controller?.hardwareMouse(dx: 0, dy: 0, buttons: 1 << 0, wheel: 0, horizontalWheel: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.controller?.hardwareMouse(dx: 0, dy: 0, buttons: 0, wheel: 0, horizontalWheel: 0)
        }
    }

    @objc private func handleRightClick() {
        if !isFirstResponder { becomeFirstResponder() }
        controller?.hardwarePointerUsed()
        controller?.hardwareMouse(dx: 0, dy: 0, buttons: 1 << 1, wheel: 0, horizontalWheel: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.controller?.hardwareMouse(dx: 0, dy: 0, buttons: 0, wheel: 0, horizontalWheel: 0)
        }
    }
}
