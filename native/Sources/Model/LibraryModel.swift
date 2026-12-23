import AppKit
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class LibraryModel {
    // MARK: State

    /// All loaded files. Every mutation bumps `revision`, which keys the derived-data caches.
    var items: [AudioItem] = [] {
        didSet { revision &+= 1 }
    }
    private(set) var revision = 0
    /// Identity of the file table. Bumped when rows are added to it (a load, or a search or sidebar change
    /// that shows more files), so SwiftUI builds the table fresh instead of diff-inserting rows, which
    /// trips AppKit's row-height reentrancy warning.
    private(set) var tableGeneration = 0

    var sources: [LibrarySource] = []
    var selection: Set<UUID> = []
    var sidebarSelection: SidebarItem? = .all {
        didSet { if sidebarSelection != oldValue { visibleScopeChanged() } }
    }
    var search = "" {
        didSet { if search != oldValue { visibleScopeChanged() } }
    }
    var sortOrder: [FieldComparator] = [FieldComparator(field: "path")]
    var viewMode: ViewMode = .files {
        didSet { if viewMode != oldValue { viewModeChanged() } }
    }
    var showInspector = true
    var activeSheet: ActiveSheet?
    var alert: AlertInfo?
    var confirmation: PendingConfirmation?
    var quickLookURL: URL?
    var editingCell: CellRef?
    var pendingEdit: PendingEdit?
    var selectedAlbumID: String? {
        didSet {
            guard let selectedAlbumID else { return }
            selectedAlbumTrackIDs = albums.first { $0.id == selectedAlbumID }?.itemIDs ?? []
        }
    }
    /// Tracks of the selected album. An album's ID comes from its title, so editing the title changes the ID;
    /// these find the album again under its new one.
    private var selectedAlbumTrackIDs: [UUID] = []
    /// The cover shown in the inspector's cover browser, which "Use Shown Cover for All" applies.
    var shownCoverSourceID: UUID?
    /// Custom field names added from the inspector during this session, shown even before they have a value.
    var extraInspectorFields: [String] = []

    var log: [LogEntry] = []
    var statusMessage = ""
    /// Loads and file operations in progress. They can overlap, so they're counted.
    private var activeJobs = 0
    /// The subset of `activeJobs` that changes files on disk.
    private var activeWrites = 0
    var isBusy: Bool { activeJobs > 0 }
    var isWriting: Bool { activeWrites > 0 }
    /// Files read so far across every load in progress.
    private(set) var progress: (done: Int, total: Int)?

    @ObservationIgnored weak var undoManager: UndoManager?
    /// Files being read by a load, so opening the same folder twice can't list them twice.
    @ObservationIgnored private var loadingURLs: Set<URL> = []
    /// Sources being read. They stay in the sidebar even while none of their files are listed yet.
    @ObservationIgnored private var loadingSources: [UUID] = []
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    /// Column under the pointer, used to pick which cell a double-click edits.
    @ObservationIgnored var hoveredCell: CellRef?

    // MARK: Caches (not observed; keyed on observed inputs)

    private struct VisibleKey: Equatable {
        var revision: Int
        var search: String
        var sidebar: SidebarItem?
        var sort: [FieldComparator]
    }

    @ObservationIgnored private var indexCache: [UUID: Int] = [:]
    @ObservationIgnored private var visibleKey: VisibleKey?
    @ObservationIgnored private var visibleCache: [AudioItem] = []
    @ObservationIgnored private var selectedKey: (Int, Set<UUID>)?
    @ObservationIgnored private var selectedCache: [AudioItem] = []
    @ObservationIgnored private var statsRevision = -1
    @ObservationIgnored private var statsCache = Stats()
    @ObservationIgnored private var albumsKey: VisibleKey?
    @ObservationIgnored private var albumsCache: [AlbumGroup] = []
    @ObservationIgnored private var healthRevision = -1
    @ObservationIgnored private var healthMinimumArtwork = -1
    @ObservationIgnored private var healthCache: [String: [HealthIssue]] = [:]

    struct Stats {
        var dirty = 0
        var filterCounts: [SmartFilter: Int] = [:]
        var sourceCounts: [UUID: Int] = [:]
    }

    init() {}

    // MARK: Jobs

    func beginJob() { activeJobs += 1 }
    func endJob() { activeJobs -= 1 }

    /// Runs operations that change files one after another, in the order they were asked for. Each one rewrites
    /// whole files, so two running at once on the same file would lose one of the changes.
    func queueWrite(_ work: @escaping @MainActor () async -> Void) {
        let previous = lastWrite
        beginJob()
        activeWrites += 1
        lastWrite = Task {
            await previous?.value
            await work()
            activeWrites -= 1
            endJob()
        }
    }

    /// Waits until every queued file operation has finished.
    func finishWrites() async {
        while isWriting { await lastWrite?.value }
    }

    // MARK: Lookup

    func index(of id: UUID) -> Int? {
        if let i = indexCache[id], i < items.count, items[i].id == id { return i }
        indexCache = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        return indexCache[id]
    }

    func item(_ id: UUID) -> AudioItem? {
        index(of: id).map { items[$0] }
    }

    func items(_ ids: some Sequence<UUID>) -> [AudioItem] {
        ids.compactMap { item($0) }
    }

    /// Items shown in the table: sidebar scope, search, and sort applied. Cached until any input changes.
    var visibleItems: [AudioItem] {
        let key = VisibleKey(revision: revision, search: search, sidebar: sidebarSelection, sort: sortOrder)
        if key == visibleKey { return visibleCache }
        var rows = scopedItems(for: sidebarSelection)
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            rows = rows.filter { item in
                ["filename", "title", "artist", "album", "album_artist", "genre", "date", "composer", "comment"]
                    .contains { item.value($0).localizedCaseInsensitiveContains(needle) }
            }
        }
        rows.sort(using: sortOrder)
        visibleKey = key
        visibleCache = rows
        return rows
    }

    /// Called after the search or sidebar scope changes, while `visibleCache` still holds the rows on screen.
    private func visibleScopeChanged() {
        // Two folders can hold parts of the same album.
        healthCache.removeAll()
        guard viewMode == .files else {
            selection.formIntersection(selectedAlbum?.itemIDs ?? [])
            return
        }
        let shownCount = visibleCache.count
        let rows = visibleItems
        if rows.count > shownCount { tableGeneration &+= 1 }
        // Files that are no longer listed shouldn't stay selected, or tools would change files you can't see.
        if !selection.isEmpty { selection.formIntersection(rows.map(\.id)) }
    }

    /// Keeps the selection on something that's visible in the new view.
    private func viewModeChanged() {
        commitPendingEdit()
        editingCell = nil
        guard viewMode == .albums, !selection.isEmpty else { return }
        if let album = albums.first(where: { !selection.isDisjoint(with: $0.itemIDs) }) { selectedAlbumID = album.id }
        selection.formIntersection(selectedAlbum?.itemIDs ?? [])
    }

    private func scopedItems(for scope: SidebarItem?) -> [AudioItem] {
        switch scope {
        case .none, .all: return items
        case .source(let id): return items.filter { $0.sourceID == id }
        case .filter(let filter): return items.filter(filter.matches)
        }
    }

    var selectedItems: [AudioItem] {
        if let key = selectedKey, key.0 == revision, key.1 == selection { return selectedCache }
        let result = items.filter { selection.contains($0.id) }
        selectedKey = (revision, selection)
        selectedCache = result
        return result
    }

    var selectedIDs: [UUID] { selectedItems.map(\.id) }

    var stats: Stats {
        if statsRevision == revision { return statsCache }
        var s = Stats()
        for item in items {
            if item.isDirty { s.dirty += 1 }
            for filter in SmartFilter.allCases where filter.matches(item) {
                s.filterCounts[filter, default: 0] += 1
            }
            if let source = item.sourceID { s.sourceCounts[source, default: 0] += 1 }
        }
        statsRevision = revision
        statsCache = s
        return s
    }

    var dirtyCount: Int { stats.dirty }

    /// Album groups for the current sidebar scope and search, cached like `visibleItems`.
    var albums: [AlbumGroup] {
        let key = VisibleKey(revision: revision, search: search, sidebar: sidebarSelection, sort: [])
        if key == albumsKey { return albumsCache }
        var groups: [AlbumGroup]
        if case .filter(let filter) = sidebarSelection {
            // Albums stay whole, or their health checks and fixes would treat the tracks that don't match as missing.
            groups = groupAlbums(items).filter { $0.items.contains(where: filter.matches) }
        } else {
            groups = groupAlbums(scopedItems(for: sidebarSelection))
        }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            groups = groups.filter { group in
                group.title.localizedCaseInsensitiveContains(needle) || group.artist.localizedCaseInsensitiveContains(needle)
                    || group.items.contains { $0.value("title").localizedCaseInsensitiveContains(needle) }
            }
        }
        albumsKey = key
        albumsCache = groups
        return groups
    }

    var selectedAlbum: AlbumGroup? {
        guard let id = selectedAlbumID else { return nil }
        if let album = albums.first(where: { $0.id == id }) { return album }
        guard let track = selectedAlbumTrackIDs.first else { return nil }
        return albums.first { $0.itemIDs.contains(track) }
    }

    func health(for album: AlbumGroup) -> [HealthIssue] {
        let minimumArtwork = UserDefaults.standard.integer(forKey: Prefs.artworkMinimumSize)
        if healthRevision != revision || healthMinimumArtwork != minimumArtwork {
            healthCache.removeAll()
            healthRevision = revision
            healthMinimumArtwork = minimumArtwork
        }
        if let cached = healthCache[album.id] { return cached }
        let issues = albumHealth(album, minimumArtworkSize: minimumArtwork)
        healthCache[album.id] = issues
        return issues
    }

    /// Targets for a tool: the selection, or every visible file when nothing is selected.
    func toolTargets() -> [AudioItem] {
        if viewMode == .albums, selection.isEmpty, let album = selectedAlbum { return album.items }
        let selected = selectedItems
        return selected.isEmpty ? visibleItems : selected
    }

    /// Selected items in table order, which tools like Auto number follow.
    func orderedTargets() -> [AudioItem] {
        let targets = Set(toolTargets().map(\.id))
        if viewMode == .albums, let album = selectedAlbum {
            return album.items.filter { targets.contains($0.id) }
        }
        return visibleItems.filter { targets.contains($0.id) }
    }

    // MARK: Titles

    var windowTitle: String {
        switch sidebarSelection {
        case .source(let id): return sources.first { $0.id == id }?.name ?? appName
        case .filter(let filter): return filter.title
        default: return sources.count == 1 ? sources[0].name : appName
        }
    }

    var windowSubtitle: String {
        guard !items.isEmpty else { return "" }
        let count = viewMode == .albums ? albums.count : visibleItems.count
        let noun = viewMode == .albums ? (count == 1 ? "album" : "albums") : (count == 1 ? "file" : "files")
        let unsaved = dirtyCount
        return unsaved > 0 ? "\(count) \(noun), \(unsaved) unsaved" : "\(count) \(noun)"
    }

    // MARK: Log and errors

    func appendLog(_ message: String, error: Bool = false) {
        log.append(LogEntry(message: message, isError: error))
        if log.count > 2000 { log.removeFirst(log.count - 2000) }
    }

    func setStatus(_ message: String) {
        statusMessage = message
    }

    func report(_ title: String, failures: [String]) {
        guard !failures.isEmpty else { return }
        failures.forEach { appendLog("\(title): \($0)", error: true) }
        let shown = failures.prefix(6).joined(separator: "\n")
        let more = failures.count > 6 ? "\n…and \(failures.count - 6) more (see Window › Activity)." : ""
        alert = AlertInfo(title: title, message: shown + more)
    }

    func showError(_ error: Error, title: String = "Something went wrong") {
        appendLog("\(title): \(error.localizedDescription)", error: true)
        alert = AlertInfo(title: title, message: error.localizedDescription)
    }

    // MARK: Opening files

    func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        if panel.runModal() == .OK {
            panel.urls.forEach { openFolder($0) }
        }
    }

    func openFilesPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie]
        if panel.runModal() == .OK {
            openFiles(panel.urls)
        }
    }

    func openPlaylistPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.m3uPlaylist, .plainText, .init(filenameExtension: "m3u8") ?? .plainText]
        if panel.runModal() == .OK, let url = panel.url {
            openPlaylist(url)
        }
    }

    func openFolder(_ url: URL) {
        let recursive = UserDefaults.standard.bool(forKey: Prefs.recursive)
        load(LibrarySource(name: url.lastPathComponent, kind: .folder, urls: [url])) {
            scanAudioFiles(urls: [url], recursive: recursive)
        }
    }

    func openFiles(_ urls: [URL]) {
        let files = scanAudioFiles(urls: urls, recursive: false)
        let name = files.count == 1 ? files[0].lastPathComponent : files.isEmpty ? "what you opened" : "\(files.count) Files"
        load(LibrarySource(name: name, kind: .files, urls: files)) { files }
    }

    func openPlaylist(_ url: URL) {
        load(LibrarySource(name: url.deletingPathExtension().lastPathComponent, kind: .playlist, urls: [url])) {
            readPlaylist(url)
        }
    }

    /// Handles URLs dropped on the window or passed to the app: folders, playlists and audio files.
    func openDropped(_ urls: [URL]) {
        var files: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue {
                openFolder(url)
            } else if ["m3u", "m3u8"].contains(url.pathExtension.lowercased()) {
                openPlaylist(url)
            } else {
                files.append(url)
            }
        }
        if !files.isEmpty { openFiles(files) }
    }

    /// Finds a source's files with `scan`, off the main actor because a big folder takes a while, then reads them.
    func load(_ source: LibrarySource, scan: @escaping @Sendable () -> [URL]) {
        do {
            _ = try MediaTools.find("ffprobe")
        } catch {
            showError(error, title: "\(appName) needs ffmpeg")
            return
        }
        beginJob()
        setStatus("Looking for audio files in \(source.name)…")
        Task {
            let urls = await Self.runConcurrently([source.name], width: 1) { _ in scan() }.first ?? []
            await read(urls, into: source)
            endJob()
        }
    }

    /// Reads files concurrently (bounded) and streams them into the list in batches.
    private func read(_ urls: [URL], into newSource: LibrarySource) async {
        guard !urls.isEmpty else {
            let message = "No supported audio files found in \(newSource.name)"
            setStatus(message)
            appendLog(message)
            alert = AlertInfo(title: "Nothing to open", message: "\(message).")
            return
        }
        // Also catches a playlist that lists the same file twice.
        var known = Set(items.map(\.url.standardizedFileURL)).union(loadingURLs)
        var fresh: [URL] = []
        for url in urls {
            if known.insert(url.standardizedFileURL).inserted { fresh.append(url) }
        }
        guard !fresh.isEmpty else {
            setStatus("\(newSource.name) is already open")
            return
        }
        // Opening a folder again adds its new files to the entry it already has in the sidebar.
        let source = sources.first { $0.kind == newSource.kind && $0.urls == newSource.urls } ?? newSource
        if !sources.contains(source) { sources.append(source) }
        let sourceID = source.id
        loadingSources.append(sourceID)
        let loading = Set(fresh.map(\.standardizedFileURL))
        loadingURLs.formUnion(loading)
        progress = (progress?.done ?? 0, (progress?.total ?? 0) + fresh.count)
        appendLog("Opening \(source.name) (\(fileCount(fresh.count)))")
        let started = Date()

        var unreadable = 0
        var pending: [AudioItem] = []
        var shownFirst = false
        for await batch in Self.readStream(fresh, sourceID: sourceID) {
            // Removing a folder from the sidebar also stops reading it.
            guard sources.contains(source) else { break }
            unreadable += batch.filter(\.hasError).count
            if let p = progress { progress = (p.done + batch.count, p.total) }
            // Show the first batch right away; publish the rest in one go when reading finishes.
            if shownFirst {
                pending.append(contentsOf: batch)
            } else {
                shownFirst = true
                publish(batch)
            }
        }
        let wasRemoved = !sources.contains(source)
        if !wasRemoved { publish(pending) }
        loadingURLs.subtract(loading)
        if let position = loadingSources.firstIndex(of: sourceID) { loadingSources.remove(at: position) }
        if loadingURLs.isEmpty { progress = nil }
        guard !wasRemoved else {
            setStatus("Stopped opening \(source.name)")
            return
        }
        let elapsed = Date().timeIntervalSince(started)
        let problem = unreadable > 0 ? ", \(unreadable) couldn't be read" : ""
        setStatus("Opened \(fileCount(fresh.count)) from \(source.name) in \(String(format: "%.1f", elapsed)) s\(problem)")
        appendLog("Read \(fileCount(fresh.count)) in \(String(format: "%.2f", elapsed)) s")
        if unreadable > 0 {
            appendLog("\(fileCount(unreadable)) in \(source.name) couldn't be read", error: true)
        }
    }

    /// Adds rows to the list as one table rebuild.
    func publish(_ batch: [AudioItem]) {
        guard !batch.isEmpty else { return }
        // Rebuilding would throw away what's being typed into a cell.
        if editingCell == nil { tableGeneration &+= 1 }
        items.append(contentsOf: batch)
    }

    /// ffprobe calls run on a global queue (not the cooperative pool), at most `width` at a time.
    nonisolated static func readStream(_ urls: [URL], sourceID: UUID?, width: Int = 8) -> AsyncStream<[AudioItem]> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await withTaskGroup(of: AudioItem.self) { group in
                    var iterator = urls.makeIterator()
                    func addNext(_ group: inout TaskGroup<AudioItem>) {
                        guard let url = iterator.next() else { return }
                        group.addTask { await readOffPool(url, sourceID: sourceID) }
                    }
                    for _ in 0..<max(1, width) { addNext(&group) }
                    var batch: [AudioItem] = []
                    var lastFlush = Date()
                    for await item in group {
                        batch.append(item)
                        addNext(&group)
                        if batch.count >= 48 || Date().timeIntervalSince(lastFlush) > 0.2 {
                            continuation.yield(batch)
                            batch.removeAll(keepingCapacity: true)
                            lastFlush = Date()
                        }
                    }
                    if !batch.isEmpty { continuation.yield(batch) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated static func readOffPool(_ url: URL, id: UUID = UUID(), sourceID: UUID?) async -> AudioItem {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: MediaTools.read(url, id: id, sourceID: sourceID))
            }
        }
    }

    /// Runs blocking work off the main actor, bounded to `width` concurrent jobs.
    nonisolated static func runConcurrently<T: Sendable, R: Sendable>(_ inputs: [T], width: Int = 4, _ work: @escaping @Sendable (T) -> R) async -> [R] {
        await withTaskGroup(of: (Int, R).self) { group in
            var results = [R?](repeating: nil, count: inputs.count)
            var next = 0
            func addNext(_ group: inout TaskGroup<(Int, R)>) {
                guard next < inputs.count else { return }
                let index = next
                let input = inputs[index]
                next += 1
                group.addTask {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            continuation.resume(returning: (index, work(input)))
                        }
                    }
                }
            }
            for _ in 0..<max(1, width) { addNext(&group) }
            for await (index, result) in group {
                results[index] = result
                addNext(&group)
            }
            return results.compactMap { $0 }
        }
    }

    // MARK: List management

    /// Removes files from the list, asking first when that would throw away unsaved changes.
    /// With `source`, its sidebar entry goes too.
    func confirmRemoveFromList(_ ids: Set<UUID>, source: UUID? = nil) {
        let unsaved = items(ids).filter(\.isDirty).count
        guard unsaved > 0 else {
            removeFromList(ids, source: source)
            return
        }
        confirmation = PendingConfirmation(
            title: "Remove \(fileCount(ids.count)) from the list?",
            message: "\(fileCount(unsaved)) \(unsaved == 1 ? "has" : "have") unsaved changes, which will be lost. The files themselves stay on disk.",
            actionTitle: "Remove"
        ) { [weak self] in self?.removeFromList(ids, source: source) }
    }

    private func removeFromList(_ ids: Set<UUID>, source: UUID?) {
        let removedDirty = items.filter { ids.contains($0.id) && $0.isDirty }.count
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        let usedSources = Set(items.compactMap(\.sourceID)).union(loadingSources)
        sources.removeAll { $0.id == source || !usedSources.contains($0.id) }
        if case .source(let id) = sidebarSelection, !sources.contains(where: { $0.id == id }) { sidebarSelection = .all }
        appendLog("Removed \(fileCount(ids.count)) from the list" + (removedDirty > 0 ? " (\(removedDirty) had unsaved changes)" : ""))
    }

    func removeSource(_ id: UUID) {
        confirmRemoveFromList(Set(items.filter { $0.sourceID == id }.map(\.id)), source: id)
    }

    func selectAll() {
        selection = Set(viewMode == .albums ? (selectedAlbum?.itemIDs ?? []) : visibleItems.map(\.id))
    }

    func invertSelection() {
        let pool = viewMode == .albums ? (selectedAlbum?.itemIDs ?? []) : visibleItems.map(\.id)
        selection = Set(pool).subtracting(selection)
    }

    // MARK: Field values

    /// The value of a field across items. Supports the pseudo-fields "track.number", "track.total",
    /// "disc.number" and "disc.total", which address one half of a "3/12" value.
    func fieldValue(_ field: String, ids: [UUID]) -> FieldValue {
        FieldValue.combine(items(ids).map { Self.read(field, from: $0.tags) })
    }

    static func read(_ field: String, from tags: [String: String]) -> String {
        switch field {
        case "track.number": return splitNumberPair(tags["track"] ?? "").number
        case "track.total": return splitNumberPair(tags["track"] ?? "").total
        case "disc.number": return splitNumberPair(tags["disc"] ?? "").number
        case "disc.total": return splitNumberPair(tags["disc"] ?? "").total
        default: return tags[field] ?? ""
        }
    }

    static func write(_ field: String, value: String, into tags: inout [String: String]) {
        switch field {
        case "track.number", "track.total", "disc.number", "disc.total":
            let base = field.hasPrefix("track") ? "track" : "disc"
            let pair = splitNumberPair(tags[base] ?? "")
            tags[base] = field.hasSuffix("number")
                ? joinNumberPair(number: value, total: pair.total)
                : joinNumberPair(number: pair.number, total: value)
        default:
            // An empty custom field is the same as not having it.
            if value.isEmpty && !commonFields.contains(field) { tags.removeValue(forKey: field) } else { tags[field] = value }
        }
    }

    // MARK: Undoable tag edits

    /// Applies `transform` to the tags of each item and registers one undo step for the whole change.
    @discardableResult
    func mutateTags(_ actionName: String, ids: some Sequence<UUID>, _ transform: (inout [String: String], AudioItem) -> Void) -> Int {
        var before: [UUID: [String: String]] = [:]
        var changed = 0
        for id in ids {
            guard let i = index(of: id) else { continue }
            var tags = items[i].tags
            transform(&tags, items[i])
            if tags != items[i].tags {
                before[id] = items[i].tags
                items[i].tags = tags
                changed += 1
            }
        }
        if changed > 0 {
            registerUndo(actionName, restoring: before)
            setStatus("\(actionName) changed \(changed) \(changed == 1 ? "file" : "files"). Press ⌘S to save or ⌘Z to undo.")
        }
        return changed
    }

    func setField(_ field: String, value: String, ids: [UUID]) {
        let label = displayName(field.components(separatedBy: ".").first ?? field)
        mutateTags("Edit \(label)", ids: ids) { tags, _ in
            Self.write(field, value: value, into: &tags)
        }
    }

    /// Whether setting a field would change any of the files. Clearing "Multiple values" by leaving the
    /// field empty doesn't count; that has its own command.
    func wouldChange(_ field: String, to value: String, ids: [UUID]) -> Bool {
        let current = fieldValue(field, ids: ids)
        if current.isMixed { return !value.isEmpty }
        return current.text != value
    }

    /// Keeps track of what's being typed into a focused tag field.
    func noteTyping(_ value: String, field: String, ids: [UUID]) {
        let edit = PendingEdit(field: field, value: value, ids: ids)
        pendingEdit = wouldChange(field, to: value, ids: ids) ? edit : nil
    }

    /// Stages text from a field that still has focus.
    func commitPendingEdit() {
        guard let edit = pendingEdit else { return }
        pendingEdit = nil
        if wouldChange(edit.field, to: edit.value, ids: edit.ids) {
            setField(edit.field, value: edit.value, ids: edit.ids)
        }
    }

    func removeField(_ field: String, ids: [UUID]) {
        mutateTags("Remove \(displayName(field))", ids: ids) { tags, _ in
            if commonFields.contains(field) { tags[field] = "" } else { tags.removeValue(forKey: field) }
        }
        extraInspectorFields.removeAll { $0 == field }
    }

    /// Applies per-item tag maps (a value of nil removes a custom field).
    func applyChanges(_ actionName: String, _ changes: [UUID: [String: String?]]) {
        mutateTags(actionName, ids: changes.keys) { tags, item in
            for (field, value) in changes[item.id] ?? [:] {
                if let value { Self.write(field, value: value, into: &tags) } else { tags.removeValue(forKey: field) }
            }
        }
    }

    private func registerUndo(_ actionName: String, restoring snapshot: [UUID: [String: String]]) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.restore(actionName, snapshot: snapshot)
            }
        }
        undoManager.setActionName(actionName)
    }

    private func restore(_ actionName: String, snapshot: [UUID: [String: String]]) {
        var current: [UUID: [String: String]] = [:]
        for (id, tags) in snapshot {
            guard let i = index(of: id) else { continue }
            current[id] = items[i].tags
            items[i].tags = tags
        }
        registerUndo(actionName, restoring: current)
    }

    func undo() { undoManager?.undo() }
    func redo() { undoManager?.redo() }
    var canUndo: Bool { _ = revision; return undoManager?.canUndo ?? false }

    // MARK: Saving

    /// True when there's something for Save to do, including text in a field that still has focus.
    var hasUnsavedChanges: Bool { dirtyCount > 0 || pendingEdit != nil }

    func saveAll() {
        commitPendingEdit()
        save(items.filter(\.isDirty).map(\.id))
    }

    func saveSelected() {
        commitPendingEdit()
        save(selectedItems.filter(\.isDirty).map(\.id))
    }

    /// Writes tags with ffmpeg and re-reads the files, all off the main actor.
    func save(_ ids: [UUID]) {
        guard items(ids).contains(where: \.isDirty) else {
            setStatus("Nothing to save")
            return
        }
        queueWrite { [self] in
            let targets = items(ids).filter(\.isDirty)
            guard !targets.isEmpty else { return }
            setStatus("Saving \(fileCount(targets.count))…")
            let results = await Self.runConcurrently(targets, width: 4) { item -> (UUID, String?, AudioItem?) in
                let kind = item.url.pathExtension.uppercased()
                do {
                    let dropped = try MediaTools.save(item)
                    let fields = dropped.map(displayName).joined(separator: ", ")
                    let problem = dropped.isEmpty ? nil : "\(kind) files can't store \(fields)"
                    return (item.id, problem, MediaTools.read(item.url, id: item.id, sourceID: item.sourceID))
                } catch {
                    return (item.id, error.localizedDescription, nil)
                }
            }
            var failures: [String] = []
            var incomplete: [String] = []
            var saved = 0
            for (id, error, fresh) in results {
                guard let i = index(of: id) else { continue }
                if let fresh {
                    // Keep any edit made while the save was running.
                    let sentTags = targets.first { $0.id == id }?.tags
                    let editedMeanwhile = sentTags != nil && items[i].tags != sentTags
                    let pending = items[i].tags
                    items[i].absorb(fresh)
                    if editedMeanwhile { items[i].tags = pending }
                    saved += 1
                    if let error { incomplete.append("\(items[i].url.lastPathComponent): \(error)") }
                } else if let error {
                    // The file itself is still readable and its changes are still unsaved, so it isn't marked unreadable.
                    failures.append("\(items[i].url.lastPathComponent): \(error)")
                }
            }
            setStatus("Saved \(fileCount(saved))" + (failures.isEmpty ? "" : ", \(failures.count) failed"))
            appendLog("Saved \(fileCount(saved))")
            report(failures.isEmpty ? "Some fields weren't saved" : "Some files couldn't be saved", failures: failures + incomplete)
        }
    }

    /// Re-reads files after a disk operation, keeping unsaved tag edits.
    func refreshFromDisk(_ ids: [UUID]) async {
        let targets = items(ids)
        let fresh = await Self.runConcurrently(targets, width: 8) { item in
            MediaTools.read(item.url, id: item.id, sourceID: item.sourceID)
        }
        for item in fresh {
            guard let i = index(of: item.id) else { continue }
            let pending = items[i].isDirty ? items[i].tags : nil
            items[i].absorb(item)
            if let pending { items[i].tags = pending }
            items[i].artworkRevision &+= 1
        }
    }

    /// Runs a per-file disk operation off the main actor, then refreshes the affected items.
    func runFileOperation(_ title: String, ids: [UUID], width: Int = 4, refresh: Bool = true,
                          _ operation: @escaping @Sendable (AudioItem) throws -> Void) {
        guard !ids.isEmpty else { return }
        queueWrite { [self] in
            let targets = items(ids)
            setStatus("\(title)…")
            let results = await Self.runConcurrently(targets, width: width) { item -> (UUID, String?) in
                do {
                    try operation(item)
                    return (item.id, nil)
                } catch {
                    return (item.id, "\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let succeeded = results.filter { $0.1 == nil }.map(\.0)
            if refresh { await refreshFromDisk(succeeded) }
            setStatus("\(title): \(succeeded.count) of \(fileCount(targets.count))")
            appendLog("\(title) on \(fileCount(succeeded.count))")
            report("\(title) failed for some files", failures: results.compactMap(\.1))
        }
    }

    // MARK: Finder

    func reveal(_ ids: [UUID]) {
        let urls = items(ids).map(\.url)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    func openInDefaultApp(_ ids: [UUID]) {
        items(ids).prefix(10).forEach { NSWorkspace.shared.open($0.url) }
    }

    func toggleQuickLook() {
        if quickLookURL != nil {
            quickLookURL = nil
        } else {
            quickLookURL = selectedItems.first?.url
        }
    }
}
