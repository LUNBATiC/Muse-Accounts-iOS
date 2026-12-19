//
//  Muse_Accounts_iOSApp.swift
//  Muse Accounts iOS
//

import SwiftUI

@main
struct Muse_Accounts_iOSApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                // The Muse page is always dark, so the native interface is pinned to dark
                // too rather than flipping to light the moment the system does.
                .preferredColorScheme(.dark)
                // Gives every button, toolbar item and card the same tap feedback.
                .background(WindowTapFeedback())
        }
    }
}
