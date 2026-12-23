import AppKit
import Foundation
import UniformTypeIdentifiers

extension LibraryModel {
    static let imageTypes: [UTType] = [.png, .jpeg, .webP, .heic, .tiff, .bmp, .gif]

    static func firstImage(in urls: [URL]) -> URL? {
        urls.first { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return imageTypes.contains { type.conforms(to: $0) }
        }
    }

    private func plural(_ count: Int) -> String { count == 1 ? "file" : "files" }

    func chooseArtwork(for ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose artwork for \(ids.count) \(plural(ids.count))"
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.imageTypes
        guard panel.runModal() == .OK, let image = panel.url else { return }
        setArtwork(from: image, for: ids)
    }

    /// Embeds an image file as the front cover, fitted to the Spotify profile. Undoable.
    func setArtwork(from image: URL, for ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let options = SpotifyArtwork.savedOptions()
        Task {
            let result = await Self.runConcurrently([image], width: 1) { url -> SpotifyArtwork.Result? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? SpotifyArtwork.prepare(data, options: options)
            }.first ?? nil
            guard let result else {
                self.alert = AlertInfo(title: "Unsupported image", message: "\(image.lastPathComponent) couldn't be read as an image.")
                return
            }
            self.writeCovers(Dictionary(uniqueKeysWithValues: ids.map { ($0, ArtworkChange.front(result.data)) }), actionName: "Set Artwork")
            if let warning = result.warning { self.setStatus("Artwork set. \(warning).") }
        }
    }

    /// Removes embedded artwork. Undoable.
    func removeArtwork(_ ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover).map(\.id)
        guard !targets.isEmpty else { return }
        writeCovers(Dictionary(uniqueKeysWithValues: targets.map { ($0, ArtworkChange.all([])) }), actionName: "Remove Artwork")
    }

    func copyArtworkToPasteboard(_ id: UUID?) {
        guard let id, let item = item(id), item.hasCover else { return }
        Task {
            guard let data = await Self.coverData(from: item.url), let image = NSImage(data: data) else {
                self.alert = AlertInfo(title: "Couldn't copy artwork", message: "The artwork in \(item.url.lastPathComponent) couldn't be read.")
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            self.setStatus("Copied artwork from \(item.url.lastPathComponent)")
        }
    }

    /// Reads embedded artwork off the main actor.
    private static func coverData(from url: URL) async -> Data? {
        await runConcurrently([url], width: 1) { try? MediaTools.coverData(from: $0) }.first ?? nil
    }

    var pasteboardHasImage: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    func pasteArtwork(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        guard let image = NSPasteboard.general.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage else {
            alert = AlertInfo(title: "Nothing to paste", message: "The clipboard doesn't contain an image.")
            return
        }
        guard let data = image.tiffRepresentation else {
            alert = AlertInfo(title: "Couldn't paste artwork", message: "The image on the clipboard couldn't be read.")
            return
        }
        embedArtwork(data, ids: ids, actionName: "Paste Artwork")
    }

    func saveArtwork(_ ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover)
        guard !targets.isEmpty else { return }
        if targets.count == 1 {
            let item = targets[0]
            Task {
                guard let data = await Self.coverData(from: item.url) else {
                    self.alert = AlertInfo(title: "Couldn't read artwork", message: "The artwork in \(item.url.lastPathComponent) couldn't be read.")
                    return
                }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = Self.artworkFileName(for: item, data: data)
                guard panel.runModal() == .OK, let destination = panel.url else { return }
                do {
                    try data.write(to: destination)
                    self.setStatus("Saved artwork to \(destination.lastPathComponent)")
                } catch {
                    self.showError(error, title: "Couldn't save artwork")
                }
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "Save Here"
            panel.message = "Choose a folder for \(targets.count) artwork files"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            runFileOperation("Save artwork", ids: targets.map(\.id), refresh: false) { item in
                let data = try MediaTools.coverData(from: item.url)
                try Self.writeWithoutReplacing(data, to: folder.appendingPathComponent(Self.artworkFileName(for: item, data: data)))
            }
        }
    }

    nonisolated private static func artworkFileName(for item: AudioItem, data: Data) -> String {
        "\(item.url.deletingPathExtension().lastPathComponent) artwork.\(EmbeddedPicture(data: data).fileExtension)"
    }

    /// Adds a number to the name when it's taken, because tracks on different albums are often called the same.
    nonisolated private static func writeWithoutReplacing(_ data: Data, to destination: URL) throws {
        let stem = destination.deletingPathExtension().lastPathComponent
        var target = destination
        var number = 2
        while true {
            do {
                try data.write(to: target, options: .withoutOverwriting)
                return
            } catch CocoaError.fileWriteFileExists {
                target = destination.deletingLastPathComponent().appendingPathComponent("\(stem) \(number).\(destination.pathExtension)")
                number += 1
            }
        }
    }

    /// Copies one file's artwork into others (the album health fix, and "Use This Cover for All"). Undoable.
    func copyArtwork(from sourceID: UUID, to ids: [UUID], actionName: String = "Copy Artwork") {
        guard let source = item(sourceID), source.hasCover else { return }
        let url = source.url
        Task {
            guard let data = await Self.coverData(from: url) else {
                self.alert = AlertInfo(title: "Couldn't copy artwork", message: "The artwork in \(url.lastPathComponent) couldn't be read.")
                return
            }
            var changes: [UUID: ArtworkChange] = [:]
            for id in ids where id != sourceID { changes[id] = .front(data) }
            self.writeCovers(changes, actionName: actionName)
        }
    }

    /// Embeds image data (from a release lookup or the clipboard), fitted to the Spotify profile. Undoable.
    func embedArtwork(_ data: Data, ids: [UUID], actionName: String = "Embed Release Artwork") {
        let options = SpotifyArtwork.savedOptions()
        Task {
            let prepared = await Self.runConcurrently([data], width: 1) { try? SpotifyArtwork.prepare($0, options: options).data }.first ?? nil
            guard let prepared else {
                self.alert = AlertInfo(title: "Unsupported image", message: "The artwork couldn't be read as an image.")
                return
            }
            var changes: [UUID: ArtworkChange] = [:]
            for id in ids { changes[id] = .front(prepared) }
            self.writeCovers(changes, actionName: actionName)
        }
    }

    /// Refits embedded artwork to the Spotify profile at the given size. Undoable.
    func adjustArtwork(_ options: SpotifyArtwork.Options, ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover)
        guard !targets.isEmpty else { return }
        beginJob()
        setStatus("Resizing artwork…")
        Task {
            let results = await Self.runConcurrently(targets, width: 4) { item -> (UUID, Data?, String?) in
                do {
                    let data = try MediaTools.coverData(from: item.url)
                    return (item.id, try SpotifyArtwork.prepare(data, options: options).data, nil)
                } catch {
                    return (item.id, nil, "\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            endJob()
            report("Some artwork couldn't be resized", failures: results.compactMap(\.2))
            var changes: [UUID: ArtworkChange] = [:]
            for (id, data, _) in results { if let data { changes[id] = .front(data) } }
            if !changes.isEmpty { writeCovers(changes, actionName: "Resize Artwork") }
        }
    }

    func setArtworkType(_ type: String, ids: [UUID]) {
        describeArtwork(ids, actionName: "Set Artwork Type", type: coverTypeNames.firstIndex(of: type), description: nil)
    }

    func setArtworkDescription(_ description: String, ids: [UUID]) {
        describeArtwork(ids, actionName: "Set Artwork Description", type: nil, description: description)
    }

    private func describeArtwork(_ ids: [UUID], actionName: String, type: Int?, description: String?) {
        var changes: [UUID: ArtworkChange] = [:]
        for item in items(ids) where item.hasCover { changes[item.id] = .describe(type: type, description: description) }
        writeCovers(changes, actionName: actionName)
    }
}

// MARK: Undoable artwork writes

extension LibraryModel {
    /// Changes artwork in files as one undoable action. The pictures the files had before are kept in memory
    /// so Undo can put them back.
    func writeCovers(_ changes: [UUID: ArtworkChange], actionName: String) {
        guard !items(changes.keys).isEmpty else { return }
        queueCovers(actionName: actionName) { changes }
    }

    /// `covers` is read when the write runs, after any earlier write whose covers it restores.
    private func queueCovers(actionName: String, covers: @escaping @MainActor () -> [UUID: ArtworkChange]) {
        // Register Undo now, not when the writes finish, so that during an undo it's recorded as the redo.
        // The box is filled with the replaced covers once they've been read.
        let replaced = CoverSnapshot()
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { model in
                MainActor.assumeIsolated { model.queueCovers(actionName: actionName) { replaced.covers } }
            }
            undoManager.setActionName(actionName)
        }
        queueWrite { [self] in
            let changes = covers()
            let targets = items(changes.keys)
            guard !targets.isEmpty else { return }
            setStatus("\(actionName)…")
            let results = await Self.runConcurrently(targets, width: 4) { item -> (UUID, [EmbeddedPicture]?, String?) in
                do {
                    guard let change = changes[item.id] else { return (item.id, nil, nil) }
                    return (item.id, try change.apply(to: item.url), nil)
                } catch {
                    return (item.id, nil, "\(item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            var previous: [UUID: ArtworkChange] = [:]
            for (id, pictures, _) in results { if let pictures { previous[id] = .all(pictures) } }
            replaced.covers = previous
            await refreshFromDisk(Array(previous.keys))
            let failures = results.compactMap(\.2)
            setStatus("\(actionName): \(previous.count) of \(fileCount(targets.count))")
            appendLog("\(actionName) on \(fileCount(previous.count))")
            report("\(actionName) failed for some files", failures: failures)
        }
    }

    /// Opens Find Artwork for files, or for an album's tracks.
    func findArtwork(for ids: [UUID]) {
        guard !ids.isEmpty else { return }
        activeSheet = .findArtwork(ids: ids)
    }

    /// Albums whose tracks lack artwork or whose artwork is below the minimum size.
    var albumsNeedingArtwork: [AlbumGroup] {
        let minimum = UserDefaults.standard.integer(forKey: Prefs.artworkMinimumSize)
        return albums.filter { album in
            album.items.contains { !$0.hasCover && !$0.hasError }
                || album.items.contains { ($0.coverPixels ?? Int.max) < minimum }
        }
    }
}

/// Covers replaced by an artwork write, filled in after the write so Undo can restore them.
@MainActor
final class CoverSnapshot {
    var covers: [UUID: ArtworkChange] = [:]
}

/// A change to the pictures embedded in one file.
enum ArtworkChange: Sendable {
    /// Replaces the first picture, which is the one shown as artwork, and keeps any others.
    case front(Data)
    /// Changes the first picture's type or description.
    case describe(type: Int?, description: String?)
    /// Replaces every picture. An empty list removes them all.
    case all([EmbeddedPicture])

    /// Makes the change and returns the pictures the file had before.
    func apply(to url: URL) throws -> [EmbeddedPicture] {
        let previous: [EmbeddedPicture]
        var pictures: [EmbeddedPicture]
        switch self {
        case .all(let replacement):
            // Artwork that's too damaged to read can still be removed. It just can't be put back.
            previous = (try? MediaTools.pictures(in: url)) ?? []
            pictures = replacement
        case .front(let data):
            previous = try MediaTools.pictures(in: url)
            pictures = previous
            if pictures.isEmpty {
                pictures = [EmbeddedPicture(data: data)]
            } else {
                pictures[0].data = data
            }
        case .describe(let type, let description):
            let fileExtension = url.pathExtension.lowercased()
            guard !mp4Extensions.contains(fileExtension) else {
                throw ToolError.processFailed("\(fileExtension.uppercased()) files can't store an artwork type or description.")
            }
            previous = try MediaTools.pictures(in: url)
            pictures = previous
            guard !pictures.isEmpty else { return previous }
            if let type { pictures[0].type = type }
            if let description { pictures[0].description = description }
        }
        try MediaTools.setPictures(pictures, on: url)
        return previous
    }
}
