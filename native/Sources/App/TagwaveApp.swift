import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Files opened from Finder before the window exists wait here.
    @MainActor static var pendingURLs: [URL] = []
    @MainActor static var openHandler: (([URL]) -> Void)?
    /// SwiftUI's openWindow action, captured from the menu bar commands (built at launch).
    @MainActor static var openWindow: OpenWindowAction?

    /// Handles Open Documents events ourselves. When AppKit sees one at launch (Finder's Open With, a drop
    /// on the Dock icon) it treats the launch as a document open and SwiftUI never shows the main window.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleOpenDocuments(_:withReply:)),
                                                     forEventClass: AEEventClass(kCoreEventClass),
                                                     andEventID: AEEventID(kAEOpenDocuments))
    }

    @objc private func handleOpenDocuments(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        let urls = (0..<list.numberOfItems).compactMap { index in
            list.atIndex(index + 1)?.fileURLValue
        }
        open(urls)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls)
    }

    private func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        MainActor.assumeIsolated {
            if let handler = Self.openHandler {
                handler(urls)
            } else {
                Self.pendingURLs += urls
            }
            Self.showMainWindowIfNeeded()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            TitleBarDoubleClick.install()
            Self.showMainWindowIfNeeded()
        }
    }

    /// The content view sets `openHandler` when it appears; if it hasn't shortly after launch, open the window.
    @MainActor static func showMainWindowIfNeeded() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                guard openHandler == nil else { return }
                openWindow?(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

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

