import SwiftUI

/// Minimum-size choices for the results filter.
private let minimumSizes = [0, 600, 1000, 1400, 3000]

/// Find Artwork: searches online sources for covers that fit the selected tracks or album.
struct FindArtworkSheet: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Starts at the size from Settings. Changing it here only filters these results.
    @State private var minimumSize = UserDefaults.standard.integer(forKey: Prefs.artworkMinimumSize)
    @AppStorage(Prefs.artworkResizeSize) private var resizeSize = SpotifyArtwork.recommendedSide
    @State private var finder: ArtworkFinder
    @State private var exactOnly = false
    @State private var applying = false
    @State private var applyError: String?

    init(ids: [UUID], tags: [[String: String]]) {
        self.ids = ids
        _finder = State(initialValue: ArtworkFinder(query: ArtworkQuery.from(tags: tags)))
    }

    var body: some View {
        let shown = finder.filtered(minimumSize: minimumSize, exactOnly: exactOnly)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find Artwork").font(.headline)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                ArtworkQueryBar(finder: finder)
                SourceStatusRow(finder: finder)
            }
            .padding([.horizontal, .top], 18)
            .padding(.bottom, 10)

            Divider()
            HStack(spacing: 0) {
                ArtworkGrid(finder: finder, candidates: shown, emptyHint: emptyHint(total: finder.candidates.count))
                Divider()
                ArtworkPreview(finder: finder)
                    .frame(width: 320)
            }
            .frame(height: 440)
            Divider()

            HStack(spacing: 12) {
                ArtworkFilterControls(minimumSize: $minimumSize, exactOnly: $exactOnly)
                Spacer()
                Text("\(shown.count) of \(finder.candidates.count) shown")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            Divider()

            HStack(spacing: 8) {
                ArtworkSizePicker(size: $resizeSize)
                if let applyError {
                    Label(applyError, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
                Spacer()
                if applying { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(ids.count == 1 ? "Apply to Track" : "Apply to \(ids.count) Tracks") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(finder.selected == nil || applying)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 980)
        .task { await finder.search() }
    }

    private var subtitle: String {
        let what = finder.query.summary.isEmpty ? "these tracks" : "“\(finder.query.summary)”"
        return "For \(ids.count == 1 ? "1 track" : "\(ids.count) tracks") · searching for \(what)"
    }

    private func emptyHint(total: Int) -> String {
        if finder.isSearching { return "Searching…" }
        if finder.query.isEmpty { return "Enter an artist and an album or title to search." }
        if total == 0 { return "Nothing found. Try a shorter or different query." }
        return "No results match the filters. Lower the minimum size or show all matches."
    }

    private func apply() {
        guard let candidate = finder.selected else { return }
        applying = true
        applyError = nil
        Task {
            do {
                let data = try await finder.preparedArtwork(for: candidate)
                var changes: [UUID: ArtworkChange] = [:]
                for id in ids { changes[id] = .front(data) }
                model.writeCovers(changes, actionName: "Set Artwork")
                dismiss()
            } catch {
                applyError = error.localizedDescription
                applying = false
            }
        }
    }
}

// MARK: Batch

/// Suggests artwork for every album that's missing it or has small artwork. Auto-picks only clear winners;
/// nothing is written until Apply.
struct BatchArtworkSheet: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var minimumSize = UserDefaults.standard.integer(forKey: Prefs.artworkMinimumSize)
    @AppStorage(Prefs.artworkResizeSize) private var resizeSize = SpotifyArtwork.recommendedSide
    @State private var jobs: [BatchArtworkJob] = []
    @State private var selectedJob: String?
    @State private var exactOnly = false
    @State private var running = false
    @State private var applying = false
    @State private var applyNote = ""

    var body: some View {
        let chosenCount = jobs.filter { $0.include && $0.finder.selected != nil }.count
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Find Artwork for Albums").font(.headline)
                Text(summary)
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 18)
            .padding(.bottom, 10)
            Divider()

            HStack(spacing: 0) {
                List(selection: $selectedJob) {
                    ForEach($jobs) { $job in
                        BatchJobRow(job: $job)
                            .tag(job.id)
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 320)
                Divider()
                if let job = jobs.first(where: { $0.id == selectedJob }) {
                    VStack(spacing: 0) {
                        ArtworkQueryBar(finder: job.finder)
                            .id(job.id)
                            .padding(10)
                        Divider()
                        ArtworkGrid(finder: job.finder,
                                    candidates: job.finder.filtered(minimumSize: minimumSize, exactOnly: exactOnly),
                                    emptyHint: job.finder.isSearching ? "Searching…" : "No results match the filters.")
                    }
                    .onChange(of: job.finder.selectedID) { _, id in
                        if id != nil, let index = jobs.firstIndex(where: { $0.id == job.id }) { jobs[index].include = true }
                    }
                } else {
                    ContentUnavailableView("Choose an Album", systemImage: "square.stack")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 440)
            Divider()

            HStack(spacing: 12) {
                ArtworkFilterControls(minimumSize: $minimumSize, exactOnly: $exactOnly)
                Spacer()
                if running {
                    ProgressView().controlSize(.small)
                    Text("Searching \(min(jobs.filter { $0.status == .done }.count + 1, jobs.count)) of \(jobs.count)…")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            Divider()

            HStack(spacing: 8) {
                ArtworkSizePicker(size: $resizeSize)
                if !applyNote.isEmpty {
                    Text(applyNote).font(.callout).foregroundStyle(.orange).lineLimit(2)
                }
                Spacer()
                if applying { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(chosenCount == 1 ? "Apply to 1 Album" : "Apply to \(chosenCount) Albums") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosenCount == 0 || applying)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 1040)
        .task {
            guard jobs.isEmpty else { return }
            jobs = model.albumsNeedingArtwork.map { BatchArtworkJob(album: $0) }
            selectedJob = jobs.first?.id
            await runSearches()
        }
    }

    /// Goes by the size in Settings, which decided what's listed, and not by the filter below the results.
    private var summary: String {
        let size = UserDefaults.standard.integer(forKey: Prefs.artworkMinimumSize)
        if jobs.isEmpty { return size > 0 ? "Every album has artwork of at least \(size) px." : "Every album has artwork." }
        let small = size > 0 ? " or \(jobs.count == 1 ? "has" : "have") artwork under \(size) px" : ""
        return "\(jobs.count) \(jobs.count == 1 ? "album is" : "albums are") missing artwork\(small). Clear matches are picked for you; review the rest."
    }

    /// One album at a time, so the services' rate limits aren't hit all at once.
    private func runSearches() async {
        running = true
        for index in jobs.indices {
            guard !Task.isCancelled else { break }
            // Leave an album alone when its artwork was already chosen by hand.
            guard jobs[index].finder.selected == nil else {
                jobs[index].status = .done
                continue
            }
            jobs[index].status = .searching
            let finder = jobs[index].finder
            await finder.search()
            if let pick = autoPickArtwork(finder.candidates, minimumSize: minimumSize) {
                finder.selectedID = pick.id
                jobs[index].include = true
                jobs[index].status = .done
                jobs[index].autoPicked = true
            } else {
                jobs[index].status = .done
            }
        }
        running = false
    }

    private func apply() {
        let chosen = jobs.filter { $0.include && $0.finder.selected != nil }
        applying = true
        applyNote = ""
        Task {
            var changes: [UUID: ArtworkChange] = [:]
            var failed: [String] = []
            for job in chosen {
                guard let candidate = job.finder.selected else { continue }
                do {
                    let data = try await job.finder.preparedArtwork(for: candidate)
                    for id in job.album.itemIDs { changes[id] = .front(data) }
                } catch {
                    failed.append(job.album.title)
                }
            }
            if !changes.isEmpty {
                model.writeCovers(changes, actionName: "Set Album Artwork")
            }
            if failed.isEmpty {
                dismiss()
            } else {
                applyNote = "Couldn't download artwork for \(failed.joined(separator: ", "))."
                applying = false
            }
        }
    }
}

struct BatchArtworkJob: Identifiable {
    enum Status { case waiting, searching, done }

    let album: AlbumGroup
    let finder: ArtworkFinder
    var status = Status.waiting
    var include = false
    var autoPicked = false

    var id: String { album.id }

    @MainActor init(album: AlbumGroup) {
        self.album = album
        finder = ArtworkFinder(query: ArtworkQuery.from(tags: album.items.map(\.tags)))
    }
}

private struct BatchJobRow: View {
    @Binding var job: BatchArtworkJob

    var body: some View {
        HStack(spacing: 8) {
            Toggle("Include \(job.album.title)", isOn: $job.include)
                .labelsHidden()
                .disabled(job.finder.selected == nil)
            Group {
                if let selected = job.finder.selected, let image = job.finder.thumbnails[selected.id] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ArtworkThumbnail(item: job.album.coverItem, size: 36, cornerRadius: 4)
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                Text(job.album.title).lineLimit(2)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(job.finder.selected == nil && job.status == .done ? .orange : .secondary)
                    .lineLimit(2)
            }
        }
        .help("\(job.album.title) — \(job.album.artist)")
    }

    private var statusText: String {
        switch job.status {
        case .waiting: return "Waiting"
        case .searching: return "Searching…"
        case .done:
            if let selected = job.finder.selected {
                return "\(job.autoPicked ? "Picked" : "Chosen"): \(selected.sizeText), \(selected.source.rawValue)"
            }
            return job.finder.candidates.isEmpty ? "Nothing found" : "Review \(job.finder.candidates.count) options"
        }
    }
}

// MARK: Shared pieces

private struct ArtworkQueryBar: View {
    let finder: ArtworkFinder
    /// Decided once, or emptying the Album field to type another would turn it into the Title field.
    @State private var searchesByTitle: Bool

    init(finder: ArtworkFinder) {
        self.finder = finder
        _searchesByTitle = State(initialValue: finder.query.isTrackSearch)
    }

    var body: some View {
        @Bindable var finder = finder
        HStack(spacing: 8) {
            TextField("Artist", text: $finder.query.artist)
                .frame(minWidth: 140)
            if searchesByTitle {
                TextField("Title", text: $finder.query.title)
                    .frame(minWidth: 180)
            } else {
                TextField("Album", text: $finder.query.album)
                    .frame(minWidth: 180)
            }
            Button("Search") { Task { await finder.search() } }
                .disabled(finder.query.isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .onSubmit { Task { await finder.search() } }
    }
}

private struct SourceStatusRow: View {
    let finder: ArtworkFinder

    var body: some View {
        HStack(spacing: 14) {
            ForEach(finder.sources, id: \.kind) { source in
                HStack(spacing: 4) {
                    switch source.state {
                    case .searching:
                        ProgressView().controlSize(.mini)
                        Text(source.kind.rawValue)
                    case .found(let count):
                        Image(systemName: count > 0 ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(count > 0 ? .green : .secondary)
                        Text("\(source.kind.rawValue) \(count)")
                    case .failed(let message):
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(source.kind.rawValue).help(message)
                    case .needsKey(let message):
                        Image(systemName: "key").foregroundStyle(.secondary)
                        Text(source.kind.rawValue).foregroundStyle(.tertiary).help(message)
                    }
                }
                .font(.caption)
            }
        }
    }
}

private struct ArtworkGrid: View {
    let finder: ArtworkFinder
    let candidates: [ArtworkCandidate]
    let emptyHint: String
    private let columns = [GridItem(.adaptive(minimum: 148, maximum: 180), spacing: 14, alignment: .top)]

    var body: some View {
        if candidates.isEmpty {
            VStack(spacing: 8) {
                if finder.isSearching { ProgressView() }
                Text(emptyHint).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(candidates) { candidate in
                        ArtworkTile(candidate: candidate, image: finder.thumbnails[candidate.id],
                                    isLoading: finder.isSearching, isSelected: finder.selectedID == candidate.id)
                            .onTapGesture { finder.selectedID = candidate.id }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(candidate.album) by \(candidate.artist), \(candidate.sizeText), \(candidate.source.rawValue), \(candidate.confidenceText) match")
                            .accessibilityAddTraits(finder.selectedID == candidate.id ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { finder.selectedID = candidate.id }
                    }
                }
                .padding(14)
            }
        }
    }
}

private struct ArtworkTile: View {
    let candidate: ArtworkCandidate
    let image: NSImage?
    let isLoading: Bool
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6))
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomLeading) {
                Text(candidate.shortSide.map { "\($0) px" } ?? "?")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(5)
            }
            .overlay(alignment: .topTrailing) {
                ConfidenceBadge(candidate: candidate).padding(5)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3)
                    .padding(-3)
            }
            Text(candidate.album)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(candidate.artist)
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Text(candidate.source.rawValue)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
        }
        .contentShape(Rectangle())
        .help("\(candidate.artist) – \(candidate.album)\(candidate.note.isEmpty ? "" : " (\(candidate.note))")\n\(candidate.sizeText) from \(candidate.source.rawValue), \(candidate.confidenceText.lowercased()) match")
    }
}

private struct ConfidenceBadge: View {
    let candidate: ArtworkCandidate

    var body: some View {
        Text(candidate.confidenceText)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color, in: Capsule())
    }

    private var color: Color {
        switch candidate.confidenceText {
        case "Exact": return .green
        case "High": return .teal
        case "Medium": return .orange
        default: return .gray
        }
    }
}

private struct ArtworkPreview: View {
    let finder: ArtworkFinder

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5))
                if let image = finder.selectedImage ?? finder.selectedID.flatMap({ finder.thumbnails[$0] }) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Text("Select artwork to preview it at full size")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
                if finder.isLoadingSelected { ProgressView() }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if let candidate = finder.selected {
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.album).font(.headline).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(candidate.artist).foregroundStyle(.secondary).lineLimit(2)
                    if !candidate.note.isEmpty {
                        Text(candidate.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text("\(candidate.sizeText) · \(candidate.source.rawValue) · \(candidate.confidenceText) match")
                        .font(.caption).foregroundStyle(.secondary)
                    if let side = candidate.shortSide, side < SpotifyArtwork.minimumSide {
                        Label("Below Spotify's \(SpotifyArtwork.minimumSide) px minimum", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let error = finder.selectedError {
                        Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }
}

private struct ArtworkFilterControls: View {
    @Binding var minimumSize: Int
    @Binding var exactOnly: Bool

    var body: some View {
        Picker("Minimum size", selection: $minimumSize) {
            ForEach(minimumSizes, id: \.self) { size in
                Text(size == 0 ? "Any" : "\(size) px").tag(size)
            }
        }
        .fixedSize()
        Toggle("Exact matches only", isOn: $exactOnly)
            .toggleStyle(.checkbox)
    }
}

/// Embed size, shared with Settings ▸ Artwork. Everything written follows the Spotify profile.
private struct ArtworkSizePicker: View {
    @Binding var size: Int

    var body: some View {
        Picker("Embed at", selection: $size) {
            ForEach(SpotifyArtwork.Preset.allCases) { Text($0.shortTitle).tag($0.rawValue) }
        }
        .fixedSize()
        .help("Artwork is made square and sRGB and saved as a baseline JPEG, following Spotify's cover art requirements. It's never enlarged.")
    }
}
