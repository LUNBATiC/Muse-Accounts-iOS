//
//  Muse_Accounts_iOSApp.swift
//  Muse Accounts iOS
//

import SwiftUI

@main
struct Muse_Accounts_iOSApp: App {
    @State private var previousCrash: String?

    init() {
        CrashLogger.install()
        DirectRefreshBackground.register()
        _previousCrash = State(initialValue: CrashLogger.previousLog())
        Task { @MainActor in
            // 群聊的卡住提醒与每日汇报只在 App 运行时检查。
            RoomAutomation.shared.start()
        }
    }

    var body: some Scene {
        WindowGroup {
            if let previousCrash {
                CrashLogView(log: previousCrash) {
                    CrashLogger.clear()
                    self.previousCrash = nil
                }
                .preferredColorScheme(.dark)
            } else {
                ContentView()
                    // The Muse page is always dark, so the native interface is pinned to dark
                    // too rather than flipping to light the moment the system does.
                    .preferredColorScheme(.dark)
                    // Gives every button, toolbar item and card the same tap feedback.
                    .background(WindowTapFeedback())
            }
        }
    }
}
