// SPDX-License-Identifier: GPL-2.0-or-later
import GuestHostCore
import SwiftUI

struct SessionView: View {
    @Environment(HaritongRuntime.self) private var runtime
    @Environment(\.scenePhase) private var scenePhase

    @State private var sideKeysOpen = false
    @State private var toolbarHidden = false
    @State private var showConsole = false
    @State private var showSettings = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            let preset = runtime.activeInstance?.displayPreset ?? runtime.settings.displayPreset
            if runtime.isProjectingToExternalDisplay {
                ZStack {
                    Color(white: 0.08).ignoresSafeArea()
                    ExternalTrackpadView(
                        hardwareInput: runtime.hardwareInputController.input,
                        controller: runtime.hardwareInputController,
                        active: !showConsole && !showSettings
                    )
                    .ignoresSafeArea()

                    VStack(spacing: 12) {
                        Image(systemName: "display")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.white.opacity(0.75))
                        Text("已全屏投放至外接显示器")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("\(runtime.activeResolution.width) × \(runtime.activeResolution.height) · 本机屏幕已切换为触控板")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                        HStack(spacing: 10) {
                            Label(
                                runtime.hardwareInputController.keyboardConnected ? "外接键盘已连接" : "未接键盘",
                                systemImage: "keyboard"
                            )
                            .foregroundStyle(runtime.hardwareInputController.keyboardConnected ? .green : .white.opacity(0.55))
                            Label(
                                runtime.hardwareInputController.mouseConnected ? "外接鼠标已连接" : "触控板模式",
                                systemImage: "computermouse"
                            )
                            .foregroundStyle(runtime.hardwareInputController.mouseConnected ? .green : .cyan)
                        }
                        .font(.caption2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        Text("单指移动 · 单指轻点左键 · 双指轻点右键 · 双指滑动滚轮")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .allowsHitTesting(false)
                }
            } else if preset.isFoldableDuo {
                GeometryReader { geo in
                    let folded = runtime.isFoldableFolded
                    let fullW = folded ? geo.size.width * (1776.0 / 872.0) : geo.size.width
                    let fullH = folded ? geo.size.width * (1254.0 / 872.0) : geo.size.height
                    GuestDisplayView(
                        scale: preset.displayScale,
                        touchDidBegin: {
                            if sideKeysOpen {
                                withAnimation(.snappy) { sideKeysOpen = false }
                            }
                        },
                        hardwareInput: runtime.hardwareInputController.input,
                        hardwareFocus: !showConsole && !showSettings
                    ) { metalView, geometry in
                        runtime.attachDisplayView(metalView, geometry: geometry)
                    }
                    .frame(width: fullW, height: fullH)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: folded ? .leading : .center)
                    .clipped()
                    .onAppear {
                        runtime.updateFoldableContainerSize(geo.size)
                    }
                    .onChange(of: geo.size) { _, newSize in
                        runtime.updateFoldableContainerSize(newSize)
                    }
                }
                .ignoresSafeArea()
            } else {
                GuestDisplayView(
                    scale: preset.displayScale,
                    touchDidBegin: {
                        if sideKeysOpen {
                            withAnimation(.snappy) { sideKeysOpen = false }
                        }
                    },
                    hardwareInput: runtime.hardwareInputController.input,
                    hardwareFocus: !showConsole && !showSettings
                ) { metalView, geometry in
                    runtime.attachDisplayView(metalView, geometry: geometry)
                }
                .ignoresSafeArea()
            }

            if runtime.phase == .preparing || runtime.phase == .booting || runtime.phase == .suspending {
                bootingOverlay
            }

            if runtime.settings.showStatsOverlay {
                VStack {
                    statsCapsule
                        .padding(.top, 8)
                        .onTapGesture {
                            withAnimation(.snappy) {
                                runtime.settings.showStatsOverlay = false
                            }
                        }
                        .accessibilityLabel("点击隐藏性能浮窗")
                    Spacer()
                        .allowsHitTesting(false)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            HStack {
                Spacer()
                if toolbarHidden {
                    hiddenToolbarHandle
                } else {
                    sideKeysControl
                        .padding(.trailing, 10)
                }
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.visible)
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                runtime.handleBackgroundTransition(isBackground: true)
            case .active:
                runtime.handleBackgroundTransition(isBackground: false)
            default:
                break
            }
        }
        .sheet(isPresented: $showConsole) {
            SerialLogSheet()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
    }

    private var statsCapsule: some View {
        HStack(spacing: 10) {
            Text(runtime.stats.engineLabel)
                .fontWeight(.semibold)
                .foregroundStyle(runtime.aotLoaded ? Color.green : Color.white)
            Text("\(runtime.activeResolution.width)×\(runtime.activeResolution.height)")
            Text("\(runtime.stats.fps) FPS")
            Text("CPU \(runtime.stats.cpuPercent)%")
            if runtime.stats.memoryHeldMiB > 0 {
                Text("\(runtime.stats.memoryHeldMiB) MiB")
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var bootingOverlay: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            Text(
                runtime.phase == .suspending
                    ? "正在保存 RAM（休眠挂起）…"
                    : (runtime.phase == .preparing ? "正在初始化数据分区" : "正在启动 \(runtime.activeInstance?.name ?? "HarmonyOS 7.0")")
            )
                .font(.headline)
                .foregroundStyle(.white)
            Text(
                runtime.phase == .suspending
                    ? "保存完成后将返回主页，下次可快速热启动"
                    : "首次启动加载桌面与着色器耗时约 1–2 分钟"
            )
                .font(.caption)
                .foregroundStyle(.white.opacity(0.72))
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var sideKeysControl: some View {
        VStack(spacing: 10) {
            if sideKeysOpen {
                VStack(spacing: 10) {
                    sideKeyButton(icon: "power", label: "电源") {
                        runtime.pressKey(.power)
                    }
                    sideKeyButton(icon: "speaker.plus.fill", label: "音量+") {
                        runtime.pressKey(.volumeUp)
                    }
                    sideKeyButton(icon: "speaker.minus.fill", label: "音量-") {
                        runtime.pressKey(.volumeDown)
                    }
                    Divider().background(.white.opacity(0.25))
                    sideKeyButton(icon: "chevron.backward", label: "返回") {
                        runtime.pressKey(.back)
                    }
                    sideKeyButton(icon: "house.fill", label: "主页") {
                        runtime.pressKey(.home)
                    }
                    if (runtime.activeInstance?.displayPreset ?? runtime.settings.displayPreset).isFoldableDuo {
                        sideKeyButton(
                            icon: runtime.isFoldableFolded ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
                            label: runtime.isFoldableFolded ? "展开" : "折叠",
                            tint: .cyan
                        ) {
                            runtime.toggleFoldableStateManually()
                        }
                    }
                    Divider().background(.white.opacity(0.25))
                    sideKeyButton(icon: "terminal.fill", label: "日志") {
                        showConsole = true
                    }
                    sideKeyButton(icon: "gearshape.fill", label: "设置") {
                        showSettings = true
                    }
                    if runtime.activeInstance?.isWarmResumeEnabled == true {
                        sideKeyButton(icon: "pause.circle.fill", label: "挂起", tint: .orange) {
                            runtime.requestCloseOrSuspend()
                        }
                    }
                    sideKeyButton(
                        icon: runtime.settings.showStatsOverlay ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.0percent",
                        label: runtime.settings.showStatsOverlay ? "隐藏HUD" : "显示HUD",
                        tint: runtime.settings.showStatsOverlay ? .white : .white.opacity(0.6)
                    ) {
                        withAnimation(.snappy) {
                            runtime.settings.showStatsOverlay.toggle()
                        }
                    }
                    sideKeyButton(icon: "eye.slash.fill", label: "隐藏") {
                        withAnimation(.snappy) {
                            sideKeysOpen = false
                            toolbarHidden = true
                        }
                    }
                    sideKeyButton(icon: "stop.circle.fill", label: "关机", tint: .red) {
                        runtime.requestStop()
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 8)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            Button {
                withAnimation(.snappy) {
                    sideKeysOpen.toggle()
                }
            } label: {
                Image(systemName: sideKeysOpen ? "chevron.right" : "line.3.horizontal")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 48)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .accessibilityLabel(sideKeysOpen ? "收起侧边键" : "展开侧边键")
        }
    }

    private var hiddenToolbarHandle: some View {
        ZStack(alignment: .trailing) {
            Color.clear
                .frame(width: 24, height: 72)
                .contentShape(Rectangle())
            Capsule()
                .fill(.white.opacity(0.32))
                .frame(width: 4, height: 42)
                .padding(.trailing, 2)
        }
        .onTapGesture {
            withAnimation(.snappy) {
                toolbarHidden = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
                    if value.translation.width < -12 {
                        withAnimation(.snappy) {
                            toolbarHidden = false
                            sideKeysOpen = true
                        }
                    }
                }
        )
        .accessibilityLabel("显示工具栏")
    }

    private func sideKeyButton(
        icon: String,
        label: String,
        tint: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.system(size: 9))
            }
            .foregroundStyle(tint)
            .frame(width: 44, height: 36)
        }
    }
}
