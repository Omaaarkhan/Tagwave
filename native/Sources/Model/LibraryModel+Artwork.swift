import AppKit
import Foundation
import UniformTypeIdentifiers

extension LibraryModel {
    static let imageTypes: [UTType] = [.png, .jpeg, .webP, .heic, .tiff, .bmp, .gif]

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

    /// Embeds an image file. Asks first when it would replace existing artwork.
    func setArtwork(from image: URL, for ids: [UUID]) {
        let targets = items(ids)
        guard !targets.isEmpty else { return }
        let replacing = targets.filter(\.hasCover).count
        let run = { [weak self] in
            guard let self else { return }
            Task {
                guard let prepared = await Self.prepareImage(image) else {
                    self.alert = AlertInfo(title: "Unsupported image", message: "\(image.lastPathComponent) couldn't be read as an image.")
                    return
                }
                self.runFileOperation("Set artwork", ids: ids) { item in
                    try MediaTools.replaceCover(on: item.url, image: prepared)
                }
            }
        }
        if replacing > 0 {
            confirmation = PendingConfirmation(
                title: "Replace artwork on \(replacing) \(plural(replacing))?",
                message: "This writes \(image.lastPathComponent) into \(targets.count) \(plural(targets.count)) now and can't be undone.",
                actionTitle: "Replace Artwork", action: run)
        } else {
            run()
        }
    }

    /// ffmpeg embeds JPEG and PNG as attached pictures; convert anything else to PNG first.
    nonisolated static func prepareImage(_ url: URL) async -> URL? {
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png"].contains(ext) { return url }
        guard let image = NSImage(contentsOf: url) else { return nil }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-artwork-\(UUID().uuidString).png")
        do {
            try writeImage(image, to: output, format: .png, quality: 100)
            return output
        } catch {
            return nil
        }
    }

    func confirmRemoveArtwork(_ ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover)
        guard !targets.isEmpty else { return }
        let targetIDs = targets.map(\.id)
        confirmation = PendingConfirmation(
            title: "Remove artwork from \(targets.count) \(plural(targets.count))?",
            message: "The embedded artwork is deleted from the files now. This can't be undone.",
            actionTitle: "Remove Artwork"
        ) { [weak self] in
            self?.runFileOperation("Remove artwork", ids: targetIDs) { item in
                try MediaTools.removeCover(from: item.url)
            }
        }
    }

    func copyArtworkToPasteboard(_ id: UUID?) {
        guard let id, let item = item(id), item.hasCover else { return }
        do {
            let data = try MediaTools.coverData(from: item.url)
            guard let image = NSImage(data: data) else { throw ToolError.badData("The artwork couldn't be read.") }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            setStatus("Copied artwork from \(item.url.lastPathComponent)")
        } catch {
            showError(error, title: "Couldn't copy artwork")
        }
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
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-paste-\(UUID().uuidString).png")
        do {
            try writeImage(image, to: destination, format: .png, quality: 100)
            setArtwork(from: destination, for: ids)
        } catch {
            showError(error, title: "Couldn't paste artwork")
        }
    }

    func saveArtwork(_ ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover)
        guard !targets.isEmpty else { return }
        if targets.count == 1 {
            let item = targets[0]
            let data: Data
            do { data = try MediaTools.coverData(from: item.url) } catch { showError(error, title: "Couldn't read artwork"); return }
            let ext = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(item.url.deletingPathExtension().lastPathComponent) artwork.\(ext)"
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            do {
                try data.write(to: destination)
                appendLog("Saved artwork to \(destination.lastPathComponent)")
            } catch {
                showError(error, title: "Couldn't save artwork")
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
                let ext = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
                try data.write(to: folder.appendingPathComponent("\(item.url.deletingPathExtension().lastPathComponent) artwork.\(ext)"))
            }
        }
    }

    /// Copies one file's artwork into others (the album health fix).
    func copyArtwork(from sourceID: UUID, to ids: [UUID]) {
        guard let source = item(sourceID), source.hasCover else { return }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-copy-\(UUID().uuidString)")
        do {
            let data = try MediaTools.coverData(from: source.url)
            let file = destination.appendingPathExtension(data.starts(with: [0x89, 0x50]) ? "png" : "jpg")
            try data.write(to: file)
            runFileOperation("Copy artwork", ids: ids) { item in
                try MediaTools.replaceCover(on: item.url, image: file)
            }
        } catch {
            showError(error, title: "Couldn't copy artwork")
        }
    }

    /// Embeds downloaded image data (from a release lookup).
    func embedArtwork(_ data: Data, ids: [UUID]) {
        let ext = data.starts(with: [0x89, 0x50]) ? "png" : "jpg"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-release-\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: file)
            runFileOperation("Embed release artwork", ids: ids) { item in
                try MediaTools.replaceCover(on: item.url, image: file)
            }
        } catch {
            showError(error, title: "Couldn't embed artwork")
        }
    }

    func adjustArtwork(_ options: CoverAdjustment, ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover).map(\.id)
        runFileOperation("Adjust artwork", ids: targets) { item in
            try MediaTools.adjustCover(on: item.url, options: options)
        }
    }

    func setArtworkType(_ type: String, ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover).map(\.id)
        runFileOperation("Set artwork type", ids: targets) { item in
            try MediaTools.setCoverProperties(on: item.url, type: type, description: nil)
        }
    }

    func setArtworkDescription(_ description: String, ids: [UUID]) {
        let targets = items(ids).filter(\.hasCover).map(\.id)
        runFileOperation("Set artwork description", ids: targets) { item in
            try MediaTools.setCoverProperties(on: item.url, type: nil, description: description)
        }
    }
}

// MARK: Undoable artwork writes

extension LibraryModel {
    /// Writes new front-cover artwork (JPEG or PNG bytes) into files, or removes it where the value is nil,
    /// as one undoable action. The covers it replaces are kept in memory so Undo can put them back.
    func writeCovers(_ changes: [UUID: Data?], actionName: String) {
        let targets = items(changes.keys)
        guard !targets.isEmpty else { return }
        // Register Undo now, not when the writes finish, so that during an undo it's recorded as the redo.
        // The box is filled with the replaced covers once they've been read.
        let replaced = CoverSnapshot()
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { model in
                MainActor.assumeIsolated { model.writeCovers(replaced.covers, actionName: actionName) }
            }
            undoManager.setActionName(actionName)
        }
        isBusy = true
        setStatus("\(actionName)…")
        Task {
            let jobs = targets.map { (item: $0, data: changes[$0.id] ?? nil) }
            let results = await Self.runConcurrently(jobs, width: 4) { job -> (UUID, Data??, String?) in
                do {
                    let previous: Data? = job.item.hasCover ? try? MediaTools.coverData(from: job.item.url) : nil
                    if let data = job.data {
                        let ext = data.starts(with: [0x89, 0x50]) ? "png" : "jpg"
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-cover-\(UUID().uuidString).\(ext)")
                        try data.write(to: file)
                        defer { try? FileManager.default.removeItem(at: file) }
                        try MediaTools.replaceCover(on: job.item.url, image: file)
                    } else if job.item.hasCover {
                        try MediaTools.removeCover(from: job.item.url)
                    }
                    return (job.item.id, .some(previous), nil)
                } catch {
                    return (job.item.id, nil, "\(job.item.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            var previous: [UUID: Data?] = [:]
            for (id, old, _) in results { if let old { previous[id] = old } }
            replaced.covers = previous
            await refreshFromDisk(Array(previous.keys))
            isBusy = false
            let failures = results.compactMap(\.2)
            setStatus("\(actionName): \(previous.count) of \(targets.count) files")
            appendLog("\(actionName) on \(previous.count) files")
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
final class CoverSnapshot: @unchecked Sendable {
    var covers: [UUID: Data?] = [:]
}
