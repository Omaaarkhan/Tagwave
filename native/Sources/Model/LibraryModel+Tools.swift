import AppKit
import Foundation
import UniformTypeIdentifiers

struct RenameRow: Identifiable {
    var id: UUID
    var from: URL
    var to: URL
    var problem: String?
    var replacedCharacters: Bool
    var unchanged: Bool { from.standardizedFileURL.path == to.standardizedFileURL.path }
    var canRename: Bool { problem == nil && !unchanged }
}

struct FileMove: Sendable {
    var id: UUID
    var from: URL
    var to: URL
}

/// Renames that succeeded, filled in once they've run so Undo can reverse them.
@MainActor
private final class MoveRecord {
    var moves: [FileMove] = []
    /// Folders the renames created, removed again on undo if nothing else is in them.
    var createdFolders: [URL] = []
    var reversed: [FileMove] { moves.reversed().map { FileMove(id: $0.id, from: $0.to, to: $0.from) } }
}

extension LibraryModel {
    // MARK: Rename from tags

    func renamePreview(pattern: String, targets: [AudioItem]) -> [RenameRow] {
        var rows = targets.map { item -> RenameRow in
            let plan = renamePlan(item: item, format: pattern)
            return RenameRow(id: item.id, from: item.url, to: plan.destination, problem: nil, replacedCharacters: plan.replacedInvalidCharacters)
        }
        var destinationCounts: [String: Int] = [:]
        for row in rows where !row.unchanged {
            destinationCounts[row.to.path.lowercased(), default: 0] += 1
        }
        for i in rows.indices where !rows[i].unchanged {
            let row = rows[i]
            let sameFileDifferentCase = row.to.path.lowercased() == row.from.path.lowercased()
            if destinationCounts[row.to.path.lowercased(), default: 0] > 1 {
                rows[i].problem = "Another file in this batch gets the same name"
            } else if !sameFileDifferentCase && FileManager.default.fileExists(atPath: row.to.path) {
                rows[i].problem = "A file with this name already exists"
            } else if row.to.lastPathComponent.utf8.count > 255 {
                rows[i].problem = "Name is too long"
            }
        }
        return rows
    }

    func performRename(_ rows: [RenameRow]) {
        let moves = rows.filter(\.canRename).map { FileMove(id: $0.id, from: $0.from, to: $0.to) }
        guard !moves.isEmpty else { return }
        queueMoves(actionName: "Rename from Tags", failureTitle: "Some files couldn't be renamed") { moves }
    }

    /// Queues renames behind any other file operation and registers their undo right away, so that during an
    /// undo it's recorded as the redo. `moves` is read when the renames run, after the ones they reverse.
    private func queueMoves(actionName: String, failureTitle: String, emptyFolders: @escaping @MainActor () -> [URL] = { [] },
                            moves: @escaping @MainActor () -> [FileMove]) {
        let record = MoveRecord()
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { model in
                MainActor.assumeIsolated {
                    model.queueMoves(actionName: actionName, failureTitle: "Some renames couldn't be reversed",
                                     emptyFolders: { record.createdFolders }, moves: { record.reversed })
                }
            }
            undoManager.setActionName(actionName)
        }
        queueWrite { [self] in
            let (done, failures) = applyMoves(moves(), record: record)
            record.moves = done
            // Deepest first. rmdir leaves a folder alone when anything is in it.
            for folder in emptyFolders().sorted(by: { $0.path.count > $1.path.count }) { rmdir(folder.path) }
            if !done.isEmpty { setStatus("Renamed \(fileCount(done.count)). Press ⌘Z to undo.") }
            report(failureTitle, failures: failures)
        }
    }

    /// Moves files on disk and updates their URLs. Returns the moves that succeeded.
    private func applyMoves(_ moves: [FileMove], record: MoveRecord) -> ([FileMove], [String]) {
        var done: [FileMove] = []
        var failures: [String] = []
        let fm = FileManager.default
        for move in moves {
            do {
                var folder = move.to.deletingLastPathComponent()
                while !fm.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
                    record.createdFolders.append(folder)
                    folder.deleteLastPathComponent()
                }
                try fm.createDirectory(at: move.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                if move.from.path.lowercased() == move.to.path.lowercased() {
                    // Case-only rename on a case-insensitive volume: go through a temporary name.
                    let temp = move.from.deletingLastPathComponent().appendingPathComponent(".tagwave-rename-\(UUID().uuidString)")
                    try fm.moveItem(at: move.from, to: temp)
                    do {
                        try fm.moveItem(at: temp, to: move.to)
                    } catch {
                        // Never leave the file under its hidden temporary name.
                        try? fm.moveItem(at: temp, to: move.from)
                        throw error
                    }
                } else {
                    if fm.fileExists(atPath: move.to.path) {
                        throw ToolError.processFailed("A file already exists at \(move.to.path)")
                    }
                    try fm.moveItem(at: move.from, to: move.to)
                }
                if let i = index(of: move.id) { items[i].url = move.to }
                appendLog("Renamed \(move.from.lastPathComponent) → \(move.to.lastPathComponent)")
                done.append(move)
            } catch {
                failures.append("\(move.from.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (done, failures)
    }

    // MARK: Tag tools

    func applyTagsFromFilename(pattern: String, targets: [AudioItem]) {
        var changes: [UUID: [String: String?]] = [:]
        for item in targets {
            let parsed = tagsFromFilename(stem: item.url.deletingPathExtension().lastPathComponent, pattern: pattern)
            if !parsed.isEmpty { changes[item.id] = parsed.mapValues { Optional($0) } }
        }
        applyChanges("Tags from Filename", changes)
    }

    func applyAutoNumber(_ plan: [UUID: (track: String, disc: String?)]) {
        mutateTags("Auto Number", ids: plan.keys) { tags, item in
            guard let entry = plan[item.id] else { return }
            tags["track"] = entry.track
            if let disc = entry.disc { tags["disc"] = disc }
        }
    }

    // MARK: Convert, export, playlist

    func convert(_ ids: [UUID], to format: AudioConversionFormat) {
        let targets = items(ids)
        guard !targets.isEmpty else { return }
        beginJob()
        setStatus("Converting \(fileCount(targets.count)) to \(format.rawValue)…")
        Task {
            let results = await Self.runConcurrently(targets, width: 3) { item -> (AudioItem?, String?) in
                do {
                    let output = try MediaTools.convert(item, to: format)
                    return (MediaTools.read(output, sourceID: item.sourceID), nil)
                } catch {
                    return (nil, "\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let created = results.compactMap(\.0)
            publish(created)
            if !created.isEmpty { selection = Set(created.map(\.id)) }
            endJob()
            setStatus("Converted \(created.count) of \(fileCount(targets.count)) to \(format.rawValue)")
            created.forEach { appendLog("Created \($0.url.lastPathComponent)") }
            report("Some files couldn't be converted", failures: results.compactMap(\.1))
        }
    }

    func confirmConvert(_ ids: [UUID], to format: AudioConversionFormat) {
        let count = ids.count
        guard count > 0 else { return }
        confirmation = PendingConfirmation(
            title: "Convert \(count) \(count == 1 ? "file" : "files") to \(format.rawValue)?",
            message: "New \(format.rawValue) files are created next to the originals. The originals aren't changed.",
            actionTitle: "Convert", isDestructive: false
        ) { [weak self] in self?.convert(ids, to: format) }
    }

    func export(kind: String) {
        let rows = selectedItems.isEmpty ? visibleItems : selectedItems
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(appName) export.\(kind)"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let columns = ["filename", "title", "artist", "album", "album_artist", "track", "disc", "date", "genre", "duration", "codec", "bitrate", "path"]
        var text = ""
        switch kind {
        case "json":
            let objects = rows.map { item in Dictionary(uniqueKeysWithValues: columns.map { ($0, item.value($0)) }) }
            if let data = try? JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys]) {
                text = String(decoding: data, as: UTF8.self)
            }
        case "html":
            text = "<!doctype html><meta charset=\"utf-8\"><title>\(appName) export</title><table><thead><tr>"
            text += columns.map { "<th>\(htmlEscape(displayName($0)))</th>" }.joined()
            text += "</tr></thead><tbody>\n"
            for item in rows {
                text += "<tr>" + columns.map { "<td>\(htmlEscape(item.value($0)))</td>" }.joined() + "</tr>\n"
            }
            text += "</tbody></table>\n"
        default:
            text = columns.map(csvEscape).joined(separator: ",") + "\n"
            for item in rows {
                text += columns.map { csvEscape(item.value($0)) }.joined(separator: ",") + "\n"
            }
        }
        do {
            try text.write(to: destination, atomically: true, encoding: .utf8)
            appendLog("Exported \(rows.count) rows to \(destination.lastPathComponent)")
        } catch {
            showError(error, title: "Export failed")
        }
    }

    func generatePlaylist() {
        let rows = selectedItems.isEmpty ? visibleItems : selectedItems
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Playlist.m3u"
        panel.allowedContentTypes = [.m3uPlaylist]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        var text = "#EXTM3U\n"
        for item in rows {
            let duration = item.technical["duration_seconds"] ?? "0"
            let title = (item.tags["title"] ?? "").isEmpty ? item.url.deletingPathExtension().lastPathComponent : item.tags["title"]!
            let artist = item.tags["artist"] ?? ""
            text += "#EXTINF:\(duration),\(artist.isEmpty ? title : "\(artist) - \(title)")\n\(item.url.path)\n"
        }
        do {
            try text.write(to: destination, atomically: true, encoding: .utf8)
            appendLog("Created playlist with \(rows.count) entries")
        } catch {
            showError(error, title: "Couldn't create playlist")
        }
    }
}
