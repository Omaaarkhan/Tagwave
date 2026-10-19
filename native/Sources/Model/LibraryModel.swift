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
    /// Identity of the file table. Bumped when a load publishes rows, so SwiftUI builds the table
    /// fresh instead of diff-inserting rows, which trips AppKit's row-height reentrancy warning.
    private(set) var tableGeneration = 0

    var sources: [LibrarySource] = []
    var selection: Set<UUID> = []
    var sidebarSelection: SidebarItem? = .all
    var search = ""
    var sortOrder: [FieldComparator] = [FieldComparator(field: "path")]
    var viewMode: ViewMode = .files
    var showInspector = true
    var activeSheet: ActiveSheet?
    var alert: AlertInfo?
    var confirmation: PendingConfirmation?
    var quickLookURL: URL?
    var editingCell: CellRef?
    var selectedAlbumID: String?
    /// The cover shown in the inspector's cover browser, which "Use Shown Cover for All" applies.
    var shownCoverSourceID: UUID?
    /// Custom field names added from the inspector during this session, shown even before they have a value.
    var extraInspectorFields: [String] = []

    var log: [LogEntry] = []
    var statusMessage = ""
    var isBusy = false
    var progress: (done: Int, total: Int)?

    @ObservationIgnored weak var undoManager: UndoManager?
    /// Column under the pointer, used to pick which cell a double-click edits.
    @ObservationIgnored var hoveredField: String?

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
        var groups = groupAlbums(scopedItems(for: sidebarSelection))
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
        return albums.first { $0.id == id }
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
        load(scanAudioFiles(urls: [url], recursive: recursive), into: LibrarySource(name: url.lastPathComponent, kind: .folder, urls: [url]))
    }

    func openFiles(_ urls: [URL]) {
        let files = scanAudioFiles(urls: urls, recursive: false)
        let name = files.count == 1 ? files[0].lastPathComponent : "\(files.count) Files"
        load(files, into: LibrarySource(name: name, kind: .files, urls: files))
    }

    func openPlaylist(_ url: URL) {
        load(readPlaylist(url), into: LibrarySource(name: url.deletingPathExtension().lastPathComponent, kind: .playlist, urls: [url]))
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

    /// Reads files concurrently (bounded) and streams them into the list in batches.
    func load(_ urls: [URL], into source: LibrarySource) {
        let known = Set(items.map(\.url.standardizedFileURL))
        let fresh = urls.filter { !known.contains($0.standardizedFileURL) }
        guard !fresh.isEmpty else {
            setStatus(urls.isEmpty ? "No supported audio files found in \(source.name)" : "\(source.name) is already open")
            if urls.isEmpty { appendLog("No supported audio files found in \(source.name)") }
            return
        }
        sources.append(source)
        let sourceID = source.id
        isBusy = true
        progress = (0, fresh.count)
        setStatus("Reading \(fresh.count) files…")
        appendLog("Opening \(source.name) (\(fresh.count) files)")
        let started = Date()

        Task {
            var unreadable = 0
            var pending: [AudioItem] = []
            var shownFirst = false
            for await batch in Self.readStream(fresh, sourceID: sourceID) {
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
            publish(pending)
            isBusy = false
            progress = nil
            let elapsed = Date().timeIntervalSince(started)
            setStatus("Opened \(fresh.count) files from \(source.name) in \(String(format: "%.1f", elapsed)) s")
            appendLog("Read \(fresh.count) files in \(String(format: "%.2f", elapsed)) s")
            if unreadable > 0 {
                appendLog("\(unreadable) files in \(source.name) couldn't be read", error: true)
            }
        }
    }

    private func publish(_ batch: [AudioItem]) {
        guard !batch.isEmpty else { return }
        tableGeneration &+= 1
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

    func removeFromList(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let removedDirty = items.filter { ids.contains($0.id) && $0.isDirty }.count
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        let remainingSources = Set(items.compactMap(\.sourceID))
        sources.removeAll { !remainingSources.contains($0.id) }
        if case .source(let id) = sidebarSelection, !remainingSources.contains(id) { sidebarSelection = .all }
        undoManager?.removeAllActions(withTarget: self)
        appendLog("Removed \(ids.count) files from the list" + (removedDirty > 0 ? " (\(removedDirty) had unsaved changes)" : ""))
    }

    func removeSource(_ id: UUID) {
        removeFromList(Set(items.filter { $0.sourceID == id }.map(\.id)))
        sources.removeAll { $0.id == id }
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
            tags[field] = value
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

    func saveAll() {
        save(items.filter(\.isDirty).map(\.id))
    }

    func saveSelected() {
        save(selectedItems.filter(\.isDirty).map(\.id))
    }

    /// Writes tags with ffmpeg and re-reads the files, all off the main actor.
    func save(_ ids: [UUID]) {
        let targets = items(ids).filter(\.isDirty)
        guard !targets.isEmpty else {
            setStatus("Nothing to save")
            return
        }
        isBusy = true
        setStatus("Saving \(targets.count) files…")
        Task {
            let results = await Self.runConcurrently(targets, width: 4) { item -> (UUID, String?, AudioItem?) in
                do {
                    try MediaTools.save(item)
                    return (item.id, nil, MediaTools.read(item.url, id: item.id, sourceID: item.sourceID))
                } catch {
                    return (item.id, error.localizedDescription, nil)
                }
            }
            var failures: [String] = []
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
                } else if let error {
                    items[i].error = error
                    failures.append("\(items[i].url.lastPathComponent): \(error)")
                }
            }
            isBusy = false
            setStatus("Saved \(saved) \(saved == 1 ? "file" : "files")" + (failures.isEmpty ? "" : ", \(failures.count) failed"))
            appendLog("Saved \(saved) files")
            report("Some files couldn't be saved", failures: failures)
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
        let targets = items(ids)
        guard !targets.isEmpty else { return }
        isBusy = true
        setStatus("\(title)…")
        Task {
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
            isBusy = false
            setStatus("\(title): \(succeeded.count) of \(targets.count) files")
            appendLog("\(title) on \(succeeded.count) files")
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
