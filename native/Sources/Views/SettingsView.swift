import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ToolsSettings()
                .tabItem { Label("Tools", systemImage: "hammer") }
            ArtworkSettings()
                .tabItem { Label("Artwork", systemImage: "photo") }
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
    var body: some View {
        Form {
            KeychainSecretSection(
                title: "Discogs", fieldLabel: "Personal access token",
                service: Keychain.discogsService, account: Keychain.discogsAccount,
                link: ("Get a token from Discogs", URL(string: "https://www.discogs.com/settings/developers")!),
                footer: "Used for release lookups and artwork search. Stored in your login Keychain, not in \(appName)'s settings. MusicBrainz, Apple Music, Deezer and the Cover Art Archive need no account.")
            KeychainSecretSection(
                title: "Last.fm", fieldLabel: "API key",
                service: Keychain.lastFMService, account: Keychain.lastFMAccount,
                link: ("Get a free API key from Last.fm", URL(string: "https://www.last.fm/api/account/create")!),
                footer: "Adds Last.fm to artwork search, which helps with unreleased and obscure music. Stored in your login Keychain.")
        }
        .formStyle(.grouped)
    }
}

/// A secret field that saves to the Keychain and never shows the stored value.
private struct KeychainSecretSection: View {
    let title: String
    let fieldLabel: String
    let service: String
    let account: String
    let link: (String, URL)
    let footer: String
    @State private var value = ""
    @State private var saved = false
    @State private var failed = false
    @State private var hasStored = false

    var body: some View {
        Section {
            SecureField(fieldLabel, text: $value, prompt: Text(hasStored ? "Saved in Keychain" : "Not set"))
            HStack {
                Link(link.0, destination: link.1)
                Spacer()
                if hasStored {
                    Button("Remove") {
                        Keychain.write("", service: service, account: account)
                        refresh()
                        value = ""
                    }
                }
                Button(saved ? "Saved" : "Save to Keychain") {
                    saved = Keychain.write(value.trimmingCharacters(in: .whitespacesAndNewlines), service: service, account: account)
                    failed = !saved
                    refresh()
                    if saved { value = "" }
                }
                .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if failed {
                Label("The Keychain didn't accept it. Unlock your login Keychain and try again.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer).foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
        .onChange(of: value) { _, newValue in
            // Saving empties the field itself, which shouldn't take the confirmation away.
            if !newValue.isEmpty { saved = false }
        }
    }

    private func refresh() {
        hasStored = Keychain.hasValue(service: service, account: account)
    }
}

private struct ArtworkSettings: View {
    @AppStorage(Prefs.artworkMinimumSize) private var minimumSize = 1000
    @AppStorage(Prefs.artworkResizeSize) private var resizeSize = SpotifyArtwork.recommendedSide
    @AppStorage(Prefs.artworkQuality) private var quality = 90

    var body: some View {
        Form {
            Section {
                Picker("Minimum size", selection: $minimumSize) {
                    ForEach([0, 600, 1000, 1400, 3000], id: \.self) { size in
                        Text(size == 0 ? "Any" : "\(size) px").tag(size)
                    }
                }
            } footer: {
                Text("Search results smaller than this are hidden by default, and albums with smaller artwork get a health warning.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Embed size", selection: $resizeSize) {
                    ForEach(SpotifyArtwork.Preset.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Stepper("JPEG quality: \(quality)", value: $quality, in: 50...100, step: 5)
            } header: {
                Text("Embedded artwork")
            } footer: {
                Text("All artwork Tagwave writes follows Spotify's cover art requirements: square (center-cropped if needed), sRGB, baseline JPEG with no colour profile or orientation metadata, and never enlarged. Spotify accepts 640–10000 px per side. 1400 px looks sharp everywhere without adding megabytes to every track.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
