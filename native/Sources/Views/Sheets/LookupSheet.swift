import SwiftUI

/// Search MusicBrainz or Discogs, pick a release, then review a file-by-file match with
/// per-field changes that can be unticked before anything is staged.
struct LookupSheet: View {
    let ids: [UUID]
    @State private var source: LookupSource
    @Environment(LibraryModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var artist = ""
    @State private var album = ""
    @State private var results: [ReleaseSummary] = []
    @State private var selectedResult: ReleaseSummary.ID?
    /// Bumped by every search, so a slow answer can't replace the results of a newer one.
    @State private var searchNumber = 0
    @State private var searching = false
    @State private var loadingRelease = false
    @State private var errorText: String?
    @State private var detail: ReleaseDetail?
    @State private var assignments: [UUID: Int?] = [:]
    @State private var qualities: [UUID: TrackMatch] = [:]
    @State private var rejected: Set<String> = []
    @State private var embedArtwork = false

    init(source: LookupSource, ids: [UUID]) {
        self.ids = ids
        _source = State(initialValue: source)
    }

    private var files: [AudioItem] { sortAlbumTracks(model.items(ids)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let detail {
                matchView(detail)
            } else {
                searchView
            }
        }
        .frame(width: 820, height: 600)
        .onAppear(perform: prefill)
        .onChange(of: source) { _, _ in search() }
    }

    // MARK: Search

    private var searchView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Look Up Release").font(.headline)
                Spacer()
                Picker("Source", selection: $source) {
                    ForEach(LookupSource.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
            Text("\(files.count) \(files.count == 1 ? "file" : "files") will be matched against the release you choose.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Artist", text: $artist).textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                TextField("Album", text: $album).textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Button("Search", action: search)
                    .keyboardShortcut(.defaultAction)
                    .disabled(searching || (artist.isEmpty && album.isEmpty))
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                if source == .discogs && !Keychain.hasValue() {
                    SettingsLink { Text("Open Settings…") }
                }
            }
            Table(results, selection: $selectedResult) {
                TableColumn("Title") { Text($0.title) }
                TableColumn("Artist") { Text($0.artist) }
                TableColumn("Year") { Text(String($0.date.prefix(4))).monospacedDigit() }.width(44)
                TableColumn("Tracks") { r in Text(r.trackCount.map(String.init) ?? "").monospacedDigit() }.width(46)
                TableColumn("Format") { Text($0.format) }.width(min: 60, ideal: 90)
                TableColumn("Country") { Text($0.country) }.width(54)
                TableColumn("Label") { Text($0.label) }
            }
            .contextMenu(forSelectionType: ReleaseSummary.ID.self) { _ in } primaryAction: { selection in
                if let id = selection.first { openRelease(id) }
            }
            .overlay {
                if searching { ProgressView() }
                else if results.isEmpty { Text("Search for the release these files belong to.").foregroundStyle(.secondary) }
            }
            HStack {
                if source == .musicBrainz {
                    Text("Data from MusicBrainz (CC0).").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Data from Discogs, under the Discogs API terms.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue") { if let id = selectedResult { openRelease(id) } }
                    .disabled(selectedResult == nil || loadingRelease)
            }
            .overlay { if loadingRelease { ProgressView().controlSize(.small) } }
        }
        .padding(18)
    }

    private func prefill() {
        let items = files
        artist = mostCommon(items.map { $0.tags["album_artist"] ?? "" })?.value ?? mostCommon(items.map { $0.tags["artist"] ?? "" })?.value ?? ""
        album = mostCommon(items.map { $0.tags["album"] ?? "" })?.value ?? ""
        if !artist.isEmpty || !album.isEmpty { search() }
    }

    private func search() {
        guard !artist.isEmpty || !album.isEmpty else { return }
        searchNumber += 1
        let number = searchNumber
        errorText = nil
        searching = true
        results = []
        selectedResult = nil
        let (source, artist, album) = (source, artist, album)
        Task {
            var found: [ReleaseSummary] = []
            var problem: String?
            do {
                let token = source == .discogs ? await Keychain.load() : nil
                found = try await OnlineLookup.search(source, artist: artist, album: album, token: token)
                if found.isEmpty { problem = "No releases found." }
            } catch {
                problem = error.localizedDescription
            }
            guard number == searchNumber else { return }
            results = found
            selectedResult = found.first?.id
            errorText = problem
            searching = false
        }
    }

    private func openRelease(_ id: ReleaseSummary.ID) {
        guard !loadingRelease, let summary = results.first(where: { $0.id == id }) else { return }
        loadingRelease = true
        errorText = nil
        Task {
            do {
                let token = summary.source == .discogs ? await Keychain.load() : nil
                let release = try await OnlineLookup.release(summary, token: token)
                let matches = matchFilesToTracks(files: files, tracks: release.tracks)
                var newAssignments: [UUID: Int?] = [:]
                var newQualities: [UUID: TrackMatch] = [:]
                for (file, match) in zip(files, matches) {
                    newAssignments[file.id] = match.trackIndex
                    newQualities[file.id] = match
                }
                assignments = newAssignments
                qualities = newQualities
                rejected = files.contains { !($0.tags["genre"] ?? "").isEmpty } ? ["album|genre"] : []
                embedArtwork = release.coverURL != nil && files.contains { !$0.hasCover }
                detail = release
            } catch {
                errorText = error.localizedDescription
            }
            loadingRelease = false
        }
    }

    // MARK: Match

    private struct FieldChange: Identifiable {
        var key: String
        var field: String
        var old: String
        var new: String
        var id: String { key }
    }

    private func albumChanges(_ release: ReleaseDetail) -> [FieldChange] {
        let proposed: [(String, String)] = [
            ("album", release.summary.title), ("album_artist", release.albumArtist), ("date", release.date),
            ("publisher", release.label), ("genre", release.genre)
        ]
        return proposed.compactMap { field, new in
            guard !new.isEmpty else { return nil }
            let current = FieldValue.combine(files.map { $0.tags[field] ?? "" })
            if current == .value(new) { return nil }
            return FieldChange(key: "album|\(field)", field: field, old: current.isMixed ? "Mixed" : current.text, new: new)
        }
    }

    private func trackChanges(_ file: AudioItem, _ release: ReleaseDetail) -> [FieldChange] {
        guard let index = assignments[file.id] ?? nil, release.tracks.indices.contains(index) else { return [] }
        let track = release.tracks[index]
        var proposed: [(String, String)] = [
            ("title", track.title),
            ("artist", track.artist),
            ("track", joinNumberPair(number: String(track.number), total: String(release.trackCount(onDisc: track.disc))))
        ]
        if release.discCount > 1 || !(file.tags["disc"] ?? "").isEmpty {
            proposed.append(("disc", joinNumberPair(number: String(track.disc), total: String(release.discCount))))
        }
        return proposed.compactMap { field, new in
            let old = file.tags[field] ?? ""
            return old == new || new.isEmpty ? nil : FieldChange(key: "\(file.id)|\(field)", field: field, old: old, new: new)
        }
    }

    private func matchView(_ release: ReleaseDetail) -> some View {
        let albumLevel = albumChanges(release)
        let fileList = files
        let acceptedCount = albumLevel.filter { !rejected.contains($0.key) }.count
            + fileList.flatMap { trackChanges($0, release) }.filter { !rejected.contains($0.key) }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(release.summary.title).font(.headline)
                    Text([release.albumArtist, String(release.date.prefix(4)), release.label, trackCountText(release.tracks.count), release.summary.source.rawValue]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Back to Results") { detail = nil }
            }
            .padding(18)

            Divider()

            List {
                if !albumLevel.isEmpty {
                    Section(fileList.count == 1 ? "Album fields" : "Album fields (all \(fileList.count) files)") {
                        ForEach(albumLevel) { change in changeToggle(change) }
                    }
                }
                Section("Tracks") {
                    ForEach(fileList) { file in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Image(systemName: "waveform").foregroundStyle(.secondary)
                                Text(file.shortName).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: 260, alignment: .leading)
                                matchGlyph(qualities[file.id])
                                Picker("Track", selection: Binding(
                                    get: { assignments[file.id] ?? nil },
                                    set: { assignments[file.id] = $0; qualities[file.id] = TrackMatch(trackIndex: $0, quality: .strong, reason: "Chosen by you") }
                                )) {
                                    Text("Don't change").tag(Int?.none)
                                    ForEach(release.tracks.indices, id: \.self) { i in
                                        let t = release.tracks[i]
                                        Text("\(release.discCount > 1 ? "\(t.disc)-" : "")\(t.number). \(t.title)").tag(Int?.some(i))
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity)
                            }
                            if let match = qualities[file.id], match.quality == .weak {
                                Text(match.reason).font(.caption).foregroundStyle(.orange).padding(.leading, 24)
                            }
                            ForEach(trackChanges(file, release)) { change in
                                changeToggle(change).padding(.leading, 24)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            Divider()
            HStack {
                if release.coverURL != nil {
                    Toggle(files.allSatisfy(\.hasCover) ? "Also replace the artwork with the release's (writes files now)"
                           : "Also add the release artwork to files without any (writes files now)", isOn: $embedArtwork)
                        .toggleStyle(.checkbox)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply \(acceptedCount) \(acceptedCount == 1 ? "Change" : "Changes")") {
                    apply(release)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(acceptedCount == 0 && !embedArtwork)
            }
            .padding(14)
        }
    }

    private func changeToggle(_ change: FieldChange) -> some View {
        Toggle(isOn: Binding(
            get: { !rejected.contains(change.key) },
            set: { if $0 { rejected.remove(change.key) } else { rejected.insert(change.key) } }
        )) {
            HStack(spacing: 6) {
                Text(displayName(change.field)).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                if !change.old.isEmpty {
                    Text(change.old).strikethrough().foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                }
                Text(change.new).foregroundStyle(.green).lineLimit(1)
            }
            .font(.callout)
        }
        .toggleStyle(.checkbox)
    }

    @ViewBuilder
    private func matchGlyph(_ match: TrackMatch?) -> some View {
        switch match?.quality {
        case .strong: Image(systemName: "link").foregroundStyle(.green).help(match?.reason ?? "")
        case .weak: Image(systemName: "link").foregroundStyle(.orange).help(match?.reason ?? "")
        default: Image(systemName: "link.badge.plus").foregroundStyle(.secondary).help("Not matched")
        }
    }

    private func apply(_ release: ReleaseDetail) {
        var changes: [UUID: [String: String?]] = [:]
        let albumLevel = albumChanges(release).filter { !rejected.contains($0.key) }
        for file in files {
            var fileChanges: [String: String?] = [:]
            for change in albumLevel { fileChanges[change.field] = change.new }
            for change in trackChanges(file, release) where !rejected.contains(change.key) {
                fileChanges[change.field] = change.new
            }
            if !fileChanges.isEmpty { changes[file.id] = fileChanges }
        }
        model.applyChanges("Apply \(release.summary.source.rawValue) Match", changes)
        model.appendLog("Matched \(fileCount(changes.count)) to \(release.summary.title) (\(release.summary.source.rawValue))")
        if embedArtwork, let url = release.coverURL {
            let missing = files.filter { !$0.hasCover }
            let targets = (missing.isEmpty ? files : missing).map(\.id)
            Task {
                do {
                    let token = release.summary.source == .discogs ? await Keychain.load() : nil
                    let data = try await OnlineLookup.fetchData(url, token: token)
                    model.embedArtwork(data, ids: targets)
                } catch {
                    model.showError(error, title: "Couldn't download artwork")
                }
            }
        }
    }
}
