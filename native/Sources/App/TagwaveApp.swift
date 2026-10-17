import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Files opened from Finder before the window exists wait here.
    @MainActor static var pendingURLs: [URL] = []
    @MainActor static var openHandler: (([URL]) -> Void)?

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if let handler = Self.openHandler {
                handler(urls)
            } else {
                Self.pendingURLs += urls
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct TagwaveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = LibraryModel()

    init() {
        LegacyMigration.run()
        Prefs.registerDefaults()
    }

    var body: some Scene {
        Window(appName, id: "main") {
            ContentView()
                .environment(model)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            TagwaveCommands(model: model)
        }

        Window("Activity", id: "activity") {
            ActivityView()
                .environment(model)
        }
        .defaultSize(width: 680, height: 420)
        .keyboardShortcut("l", modifiers: [.command, .shift])

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
