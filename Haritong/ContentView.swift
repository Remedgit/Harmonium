// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct ContentView: View {
    @Environment(HaritongRuntime.self) private var runtime

    var body: some View {
        Group {
            if runtime.phase.isActive {
                SessionView()
            } else {
                HomeView()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: runtime.phase.isActive)
    }
}
