// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

@main
struct HaritongApp: App {
    @State private var runtime: HaritongRuntime

    init() {
        let settings = HarmonySettings()
        let storage = HarmonyStorage()
        _runtime = State(initialValue: HaritongRuntime(settings: settings, storage: storage))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(runtime)
        }
    }
}
