// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import GameController
import GuestHostCore
import Observation
import UIKit

/// Bridges iOS hardware keyboards (`GCKeyboard` + UIKit key presses) and mice
/// (`GCMouse` + UIKit pointer/hover/scroll) to Kernarium's `virtio-input`
/// keyboard, absolute pointer, and relative mouse devices inside HarmonyOS.
@MainActor
@Observable
final class HarmonyHardwareInputController: GuestHardwareSink {
    let input = GuestHardwareInput()

    private(set) var keyboardConnected = false
    private(set) var mouseConnected = false
    private(set) var guestKeyboardReady = false
    private(set) var guestPointerReady = false

    private var observers: [NSObjectProtocol] = []
    private var rawMouseButtons: UInt32 = 0
    private var guestRunning = false
    private var keyboardPlugged = false
    private var mousePlugged = false

    init() {
        input.sink = self
        startObservingHardware()
    }

    func startSession() {
        guestRunning = true
        keyboardPlugged = false
        mousePlugged = false
        guestKeyboardReady = false
        guestPointerReady = false
        input.isActive = true
        input.watchesPointer = true
        input.routesPointer = false
        installStatusHandler()
        syncPluggedDevices(forcePlugBoth: true)
        attachAllGCMice()
    }

    func stopSession() {
        guestRunning = false
        input.isActive = false
        input.routesPointer = false
        input.watchesPointer = false
        input.capturing = false
        guestKeyboardReady = false
        guestPointerReady = false
        keyboardPlugged = false
        mousePlugged = false
        detachAllGCMice()
        kernarium_runtime_loader_set_input_status_handler(nil)
    }

    func setActive(_ active: Bool) {
        input.isActive = guestRunning && active
    }

    // MARK: - GuestHardwareSink

    func hardwareKey(usage: UInt32, pressed: Bool) {
        guard guestRunning else { return }
        _ = kernarium_runtime_loader_send_keyboard_usage(usage, pressed)
    }

    func hardwarePointer(_ report: PointerReport) {
        guard guestRunning else { return }
        _ = kernarium_runtime_loader_send_pointer(
            report.x,
            report.y,
            report.buttons,
            report.inRange
        )
    }

    func hardwareMouse(dx: Int32, dy: Int32, buttons: UInt32, wheel: Int32, horizontalWheel: Int32) {
        guard guestRunning else { return }
        _ = kernarium_runtime_loader_send_mouse(dx, dy, buttons, wheel, horizontalWheel)
    }

    func hardwareKeyboardUsed() {
        guard guestRunning, !keyboardPlugged else { return }
        if kernarium_runtime_loader_set_input_connected(Int32(KERNARIUM_RUNTIME_INPUT_KEYBOARD), true) == 0 {
            keyboardPlugged = true
        }
    }

    func hardwarePointerUsed() {
        guard guestRunning, !mousePlugged else { return }
        if kernarium_runtime_loader_set_input_connected(Int32(KERNARIUM_RUNTIME_INPUT_MOUSE), true) == 0 {
            mousePlugged = true
        }
    }

    // MARK: - Hardware Presence & Status

    private func startObservingHardware() {
        refreshPresence()
        let names: [Notification.Name] = [
            .GCKeyboardDidConnect,
            .GCKeyboardDidDisconnect,
            .GCMouseDidConnect,
            .GCMouseDidDisconnect,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshPresence()
                    if self.guestRunning {
                        if name == .GCMouseDidConnect, let mouse = note.object as? GCMouse {
                            self.attach(mouse)
                        }
                        self.syncPluggedDevices(forcePlugBoth: false)
                    }
                }
            }
        }
    }

    private func refreshPresence() {
        keyboardConnected = GCKeyboard.coalesced != nil
        mouseConnected = !GCMouse.mice().isEmpty
    }

    private func syncPluggedDevices(forcePlugBoth: Bool) {
        guard guestRunning else { return }
        if (forcePlugBoth || keyboardConnected) && !keyboardPlugged {
            if kernarium_runtime_loader_set_input_connected(Int32(KERNARIUM_RUNTIME_INPUT_KEYBOARD), true) == 0 {
                keyboardPlugged = true
            }
        }
        if (forcePlugBoth || mouseConnected) && !mousePlugged {
            if kernarium_runtime_loader_set_input_connected(Int32(KERNARIUM_RUNTIME_INPUT_MOUSE), true) == 0 {
                mousePlugged = true
            }
        }
    }

    private func installStatusHandler() {
        kernarium_runtime_loader_set_input_status_handler { [weak self] status, on in
            MainActor.assumeIsolated {
                guard let self, self.guestRunning else { return }
                switch Int(status) {
                case KERNARIUM_RUNTIME_INPUT_STATUS_KEYBOARD_REGISTERED:
                    self.guestKeyboardReady = on
                case KERNARIUM_RUNTIME_INPUT_STATUS_POINTER_REGISTERED:
                    self.guestPointerReady = on
                    self.input.routesPointer = on
                    self.input.watchesPointer = !on
                case KERNARIUM_RUNTIME_INPUT_STATUS_POINTER_CAPTURE:
                    self.input.capturing = on
                default:
                    break
                }
            }
        }
    }

    // MARK: - Raw GCMouse (for external display / pointer capture / direct USB-C mice)

    private func attachAllGCMice() {
        rawMouseButtons = 0
        for mouse in GCMouse.mice() {
            attach(mouse)
        }
    }

    private func detachAllGCMice() {
        for mouse in GCMouse.mice() {
            guard let mi = mouse.mouseInput else { continue }
            mi.mouseMovedHandler = nil
            mi.scroll.valueChangedHandler = nil
            mi.leftButton.pressedChangedHandler = nil
            mi.rightButton?.pressedChangedHandler = nil
            mi.middleButton?.pressedChangedHandler = nil
        }
        rawMouseButtons = 0
    }

    private func attach(_ mouse: GCMouse) {
        guard let mi = mouse.mouseInput else { return }
        // Route raw mouse deltas & buttons directly when pointer is captured or
        // when projecting to an external non-interactive DP/HDMI display where
        // UIKit hover/pointer gestures do not fire on the external screen.
        mi.mouseMovedHandler = { [weak self] _, dx, dy in
            MainActor.assumeIsolated {
                guard let self, self.guestRunning, self.shouldUseRawMouse else { return }
                let idx = Int32(dx.rounded())
                let idy = Int32((-dy).rounded())
                guard idx != 0 || idy != 0 else { return }
                self.hardwarePointerUsed()
                self.hardwareMouse(dx: idx, dy: idy, buttons: self.rawMouseButtons, wheel: 0, horizontalWheel: 0)
            }
        }
        mi.scroll.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated {
                guard let self, self.guestRunning, self.shouldUseRawMouse else { return }
                let wheel = Int32((Double(y) * 120.0).rounded())
                let hwheel = Int32((Double(x) * 120.0).rounded())
                guard wheel != 0 || hwheel != 0 else { return }
                self.hardwarePointerUsed()
                self.hardwareMouse(dx: 0, dy: 0, buttons: self.rawMouseButtons, wheel: wheel, horizontalWheel: hwheel)
            }
        }
        bindRawButton(mi.leftButton, bit: 1 << 0)
        if let right = mi.rightButton { bindRawButton(right, bit: 1 << 1) }
        if let middle = mi.middleButton { bindRawButton(middle, bit: 1 << 2) }
    }

    private func bindRawButton(_ button: GCControllerButtonInput, bit: UInt32) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated {
                guard let self, self.guestRunning, self.shouldUseRawMouse else { return }
                if pressed {
                    self.rawMouseButtons |= bit
                } else {
                    self.rawMouseButtons &= ~bit
                }
                self.hardwarePointerUsed()
                self.hardwareMouse(dx: 0, dy: 0, buttons: self.rawMouseButtons, wheel: 0, horizontalWheel: 0)
            }
        }
    }

    /// Set to `true` when rendering onto an external non-interactive DP/HDMI monitor
    /// so USB-C/Bluetooth mice control the HarmonyOS cursor seamlessly via raw deltas.
    var externalDisplayActive = false

    private var shouldUseRawMouse: Bool {
        input.capturing || externalDisplayActive
    }
}
