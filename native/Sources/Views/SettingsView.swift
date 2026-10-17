import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ToolsSettings()
                .tabItem { Label("Tools", systemImage: "hammer") }
            OnlineSettings()
                .tabItem { Label("Online", systemImage: "globe") }
        }
        .frame(width: 520)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @AppStorage(Prefs.recursive) private var recursive = true
    @AppStorage(Prefs.renamePattern) private var renamePattern = Prefs.defaultRenamePattern
    @AppStorage(Prefs.filenamePattern) private var filenamePattern = Prefs.defaultFilenamePattern
    @AppStorage(Prefs.tagToTagFormat) private var tagToTagFormat = Prefs.defaultTagToTagFormat

    var body: some View {
        Form {
            Section {
                Toggle("Include subfolders when opening a folder", isOn: $recursive)
            }
            Section {
                TextField("Rename from tags", text: $renamePattern)
                TextField("Tags from filename", text: $filenamePattern)
                TextField("Copy between fields", text: $tagToTagFormat)
            } header: {
                Text("Default patterns")
            } footer: {
                Text("Use %field% placeholders such as %artist%, %album%, %track%, %title% and %year%, and functions like $num(%track%,2) or $title(%album%). \"/\" in a rename pattern creates folders.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Restore Defaults") {
                    renamePattern = Prefs.defaultRenamePattern
                    filenamePattern = Prefs.defaultFilenamePattern
                    tagToTagFormat = Prefs.defaultTagToTagFormat
                }
            }
        }
        .formStyle(.grouped)
        .font(.body)
    }
}

private struct ToolsSettings: View {
    @AppStorage(MediaTools.ffmpegPathKey) private var ffmpegPath = ""
    @AppStorage(MediaTools.ffprobePathKey) private var ffprobePath = ""
    @State private var detected: [String: String] = [:]

    var body: some View {
        Form {
            Section {
                toolRow("ffmpeg", path: $ffmpegPath)
                toolRow("ffprobe", path: $ffprobePath)
            } footer: {
                Text("\(appName) reads and writes tags with ffmpeg, which is installed separately (for example `brew install ffmpeg`). Leave a path empty to search $PATH, /opt/homebrew/bin, /usr/local/bin and /opt/local/bin.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: detect)
        .onChange(of: ffmpegPath) { _, _ in detect() }
        .onChange(of: ffprobePath) { _, _ in detect() }
    }

    private func toolRow(_ name: String, path: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(name, text: path, prompt: Text("Automatic"))
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
                    if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
                }
            }
            if let found = detected[name] {
                Label(found, systemImage: found.hasPrefix("/") ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(found.hasPrefix("/") ? .green : .red)
            }
        }
    }

    private func detect() {
        MediaTools.resetToolCache()
        for name in ["ffmpeg", "ffprobe"] {
            detected[name] = (try? MediaTools.locate(name)) ?? "Not found"
        }
    }
}

private struct OnlineSettings: View {
    @State private var token = ""
    @State private var saved = false
    @State private var hasStoredToken = Keychain.read() != nil

    var body: some View {
        Form {
            Section {
                SecureField("Personal access token", text: $token, prompt: Text(hasStoredToken ? "Saved in Keychain" : "Not set"))
                HStack {
                    Link("Get a token from Discogs", destination: URL(string: "https://www.discogs.com/settings/developers")!)
                    Spacer()
                    if hasStoredToken {
                        Button("Remove") {
                            Keychain.write("")
                            hasStoredToken = false
                            token = ""
                        }
                    }
                    Button(saved ? "Saved" : "Save to Keychain") {
                        Keychain.write(token.trimmingCharacters(in: .whitespacesAndNewlines))
                        hasStoredToken = Keychain.read() != nil
                        token = ""
                        saved = true
                    }
                    .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Discogs")
            } footer: {
                Text("Discogs lookups need a personal access token. It's stored in your login Keychain, not in \(appName)'s settings. MusicBrainz needs no account.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: token) { _, _ in saved = false }
    }
}
