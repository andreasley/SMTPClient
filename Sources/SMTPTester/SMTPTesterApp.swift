import AppKit
import SwiftUI

/// A mini email client for testing the SMTPClient library.
@main
struct SMTPTesterApp: App {

    @StateObject private var store = DataStore()

    init() {
        // The app runs as a bare SwiftPM executable without an app bundle,
        // so it must opt into behaving like a regular windowed application.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("SMTP Tester") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 800, minHeight: 500)
        }

        Settings {
            SettingsView()
                .environmentObject(store)
        }
    }
}
