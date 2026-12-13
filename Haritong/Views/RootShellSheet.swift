// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

struct RootShellSheet: View {
    @Environment(HaritongRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss

    @State private var commandInput: String = ""
    @State private var history: [String] = []
    @State private var historyIndex: Int?
    @State private var copiedNotice = false
    @FocusState private var inputFocused: Bool

    private let quickCommands: [(label: String, command: String)] = [
        ("id", "id"),
        ("df -h", "df -h"),
        ("free -m", "free -m"),
        ("ps -ef", "ps -ef"),
        ("应用列表", "bm dump -a"),
        ("系统参数", "param get | head -n 40"),
        ("最近日志", "hilog -x | tail -n 40"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                quickActionBar
                Divider()
                terminalOutput
                Divider()
                commandInputBar
            }
            .background(Color.black)
            .navigationTitle("Root Shell")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(runtime.phase == .running ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text("ttyS0 · root")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            UIPasteboard.general.string = runtime.consoleText
                            copiedNotice = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedNotice = false
                            }
                        } label: {
                            Image(systemName: copiedNotice ? "checkmark" : "doc.on.doc")
                        }
                        .accessibilityLabel("复制输出")

                        Button("完成") { dismiss() }
                    }
                }
            }
            .onAppear {
                if runtime.phase == .running {
                    runtime.sendConsoleText("\n")
                }
            }
        }
    }

    private var quickActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chipButton("唤醒提示符", tint: .green) {
                    runtime.sendConsoleText("\n")
                }
                chipButton("Ctrl+C", tint: .orange) {
                    runtime.sendCtrlC()
                }
                chipButton("清屏", tint: .secondary) {
                    runtime.clearConsole()
                }

                Divider()
                    .frame(height: 18)

                ForEach(quickCommands, id: \.label) { item in
                    chipButton(item.label, tint: .blue) {
                        runCommand(item.command)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(.secondarySystemBackground))
    }

    private func chipButton(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.monospaced().weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(tint.opacity(0.16), in: Capsule())
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
        }
    }

    private var terminalOutput: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(runtime.consoleText.isEmpty ? "等待串口 Root Shell 输出…\n（系统启动完成后点击「唤醒提示符」或直接输入命令）" : runtime.consoleText)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(red: 0.86, green: 0.96, blue: 0.88))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .textSelection(.enabled)
                    .id("terminalBottom")
            }
            .background(Color.black)
            .onChange(of: runtime.consoleText.count) { _, _ in
                proxy.scrollTo("terminalBottom", anchor: .bottom)
            }
            .onAppear {
                proxy.scrollTo("terminalBottom", anchor: .bottom)
            }
        }
    }

    private var commandInputBar: some View {
        HStack(spacing: 8) {
            Text("#")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(.green)

            TextField("输入 root 命令…", text: $commandInput)
                .font(.system(size: 14, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.send)
                .focused($inputFocused)
                .onSubmit {
                    submitCurrentInput()
                }

            if !history.isEmpty {
                Button {
                    navigateHistory(older: true)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    navigateHistory(older: false)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                submitCurrentInput()
            } label: {
                Image(systemName: "paperplane.fill")
                    .font(.subheadline)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(runtime.phase != .booting && runtime.phase != .running)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
    }

    private func submitCurrentInput() {
        let cmd = commandInput
        commandInput = ""
        historyIndex = nil
        runCommand(cmd)
    }

    private func runCommand(_ cmd: String) {
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, history.last != trimmed {
            history.append(trimmed)
        }
        runtime.sendShellCommand(cmd)
    }

    private func navigateHistory(older: Bool) {
        guard !history.isEmpty else { return }
        if older {
            if let idx = historyIndex {
                historyIndex = max(0, idx - 1)
            } else {
                historyIndex = history.count - 1
            }
        } else if let idx = historyIndex {
            if idx + 1 < history.count {
                historyIndex = idx + 1
            } else {
                historyIndex = nil
                commandInput = ""
                return
            }
        }
        if let idx = historyIndex {
            commandInput = history[idx]
        }
    }
}
