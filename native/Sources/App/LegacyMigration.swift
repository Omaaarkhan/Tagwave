import Foundation

/// One-time move of settings, the Discogs token and app data from the app's old name, TagForge.
enum LegacyMigration {
    private static let doneKey = "migratedFromTagForge"
    private static let oldBundleID = "local.tagforge.app"
    private static let oldName = "TagForge"

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }

        // Preferences, including column layout and window frames. Keys already set under the new name win.
        if let old = defaults.persistentDomain(forName: oldBundleID) {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }

        // Discogs token: copy into the new Keychain item, then delete the old one.
        let oldService = "\(oldName) Discogs token"
        if Keychain.read() == nil, let token = Keychain.read(service: oldService), !token.isEmpty,
           Keychain.write(token) {
            Keychain.write("", service: oldService)
        }

        // Application Support folder, if an older version created one.
        let fm = FileManager.default
        if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let from = support.appendingPathComponent(oldName, isDirectory: true)
            let to = support.appendingPathComponent(appName, isDirectory: true)
            if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) {
                try? fm.moveItem(at: from, to: to)
            }
        }

        defaults.set(true, forKey: doneKey)
    }
}
