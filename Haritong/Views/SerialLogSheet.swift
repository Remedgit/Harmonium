// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

struct SerialLogSheet: View {
    @Environment(HaritongRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss

    @State private var copiedNotice = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runtime.consoleText.isEmpty ? "暂无串口日志输出" : runtime.consoleText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(red: 0.88, green: 0.94, blue: 0.90))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .textSelection(.enabled)
                        .id("serialLogBottom")
                }
                .background(Color.black)
                .onChange(of: runtime.consoleText.count) { _, _ in
                    proxy.scrollTo("serialLogBottom", anchor: .bottom)
                }
                .onAppear {
                    proxy.scrollTo("serialLogBottom", anchor: .bottom)
                }
            }
            .navigationTitle("串口日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空") {
                        runtime.clearConsole()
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
                        .accessibilityLabel("复制日志")

                        Button("完成") { dismiss() }
                    }
                }
            }
        }
    }
}
