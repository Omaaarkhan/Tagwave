import AppKit
import Observation

/// State for one artwork search: the query, each source's progress, ranked candidates, thumbnails and the
/// full-size image of the selected candidate. Shared by the Find Artwork sheet and the batch sheet.
@MainActor
@Observable
final class ArtworkFinder {
    enum SourceState: Equatable {
        case searching
        case found(Int)
        case failed(String)
        case needsKey(String)
    }

    var query: ArtworkQuery
    private(set) var sources: [(kind: ArtworkSourceKind, state: SourceState)] = []
    /// Ranked, with visual duplicates collapsed.
    private(set) var candidates: [ArtworkCandidate] = []
    private(set) var thumbnails: [String: NSImage] = [:]
    private(set) var isSearching = false
    var selectedID: String? {
        didSet { if selectedID != oldValue { loadSelected() } }
    }
    private(set) var selectedImage: NSImage?
    private(set) var selectedData: Data?
    private(set) var selectedError: String?
    private(set) var isLoadingSelected = false

    @ObservationIgnored private var found: [ArtworkCandidate] = []
    @ObservationIgnored private var fullImages: [String: Data] = [:]
    @ObservationIgnored private var selectedTask: Task<Void, Never>?
    @ObservationIgnored let http: ArtworkHTTP

    init(query: ArtworkQuery, http: ArtworkHTTP = LiveArtworkHTTP()) {
        self.query = query
        self.http = http
    }

    var selected: ArtworkCandidate? { candidates.first { $0.id == selectedID } }

    func filtered(minimumSize: Int, exactOnly: Bool) -> [ArtworkCandidate] {
        candidates.filter { candidate in
            (minimumSize == 0 || (candidate.shortSide ?? Int.max) >= minimumSize)
                && (!exactOnly || candidate.isExactMatch)
        }
    }

    /// Runs every available source. Returns once results, sizes and thumbnails are all in,
    /// but updates `candidates` as each source answers.
    func search() async {
        found = []
        candidates = []
        thumbnails = [:]
        selectedID = nil
        guard !query.isEmpty else {
            sources = []
            return
        }
        isSearching = true
        let lastFMKey = Keychain.lastFMKey
        let discogsToken = Keychain.read()
        let providers = ArtworkSearch.providers(lastFMKey: lastFMKey, discogsToken: discogsToken)
        sources = ArtworkSourceKind.allCases.map { kind in
            if kind == .lastFM && (lastFMKey ?? "").isEmpty { return (kind, .needsKey("Add a Last.fm API key in Settings")) }
            if kind == .discogs && (discogsToken ?? "").isEmpty { return (kind, .needsKey("Add a Discogs token in Settings")) }
            return (kind, .searching)
        }
        let query = self.query
        let http = self.http
        var followUps: [Task<Void, Never>] = []
        for await result in ArtworkSearch.run(query, providers: providers, http: http) {
            guard query == self.query else { return }
            setState(result.source, result.error.map { .failed($0) } ?? .found(result.candidates.count))
            let known = Set(found.map(\.id))
            let fresh = result.candidates.filter { !known.contains($0.id) }
            found += fresh
            rerank()
            followUps.append(Task { await self.complete(fresh) })
        }
        for task in followUps { await task.value }
        isSearching = false
    }

    private func setState(_ kind: ArtworkSourceKind, _ state: SourceState) {
        if let index = sources.firstIndex(where: { $0.kind == kind }) { sources[index].state = state }
    }

    /// Fills in pixel sizes and thumbnails (with their perceptual hashes) for new candidates.
    private func complete(_ fresh: [ArtworkCandidate]) async {
        let http = self.http
        async let probed = ArtworkSearch.probeSizes(fresh, http: http)
        await withTaskGroup(of: (String, Data?).self) { group in
            for candidate in fresh {
                group.addTask { (candidate.id, try? await http.get(candidate.thumbnailURL, headers: [:])) }
            }
            for await (id, data) in group {
                guard let data, let image = NSImage(data: data) else { continue }
                thumbnails[id] = image
                let hash = await Task.detached(priority: .utility) { averageHash(data) }.value
                if let hash, let index = found.firstIndex(where: { $0.id == id }) { found[index].perceptualHash = hash }
            }
        }
        for candidate in await probed {
            if let index = found.firstIndex(where: { $0.id == candidate.id }) {
                found[index].width = candidate.width
                found[index].height = candidate.height
            }
        }
        rerank()
    }

    private func rerank() {
        candidates = collapseVisualDuplicates(rankArtwork(dedupeArtworkURLs(found), query: query))
        if let selectedID, !candidates.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    /// Downloads the selected candidate's full-size image for the preview.
    private func loadSelected() {
        selectedTask?.cancel()
        selectedImage = nil
        selectedData = nil
        selectedError = nil
        guard let candidate = selected else { isLoadingSelected = false; return }
        if let cached = fullImages[candidate.id] {
            show(cached, for: candidate.id)
            return
        }
        isLoadingSelected = true
        selectedTask = Task {
            do {
                let data = try await ArtworkSearch.download(candidate, http: http)
                guard !Task.isCancelled else { return }
                fullImages[candidate.id] = data
                show(data, for: candidate.id)
            } catch {
                guard !Task.isCancelled else { return }
                selectedError = error.localizedDescription
                isLoadingSelected = false
            }
        }
    }

    private func show(_ data: Data, for id: String) {
        selectedData = data
        selectedImage = NSImage(data: data)
        isLoadingSelected = false
        // The real file can differ from what the header probe or the API reported.
        if let size = imagePixelSize(data), let index = found.firstIndex(where: { $0.id == id }),
           found[index].width != size.width || found[index].height != size.height {
            found[index].width = size.width
            found[index].height = size.height
            rerank()
        }
    }

    /// The bytes to embed for a candidate: downloaded at full size, then fitted to the Spotify profile.
    func preparedArtwork(for candidate: ArtworkCandidate, options: SpotifyArtwork.Options = SpotifyArtwork.savedOptions()) async throws -> Data {
        let data: Data
        if let cached = fullImages[candidate.id] {
            data = cached
        } else {
            data = try await ArtworkSearch.download(candidate, http: http)
            fullImages[candidate.id] = data
        }
        return try await Task.detached(priority: .userInitiated) {
            try SpotifyArtwork.prepare(data, options: options).data
        }.value
    }
}
