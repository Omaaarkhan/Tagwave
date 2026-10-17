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
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("tagforge-artwork-\(UUID().uuidString).png")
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
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("tagforge-paste-\(UUID().uuidString).png")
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
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("tagforge-copy-\(UUID().uuidString)")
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
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tagforge-release-\(UUID().uuidString).\(ext)")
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
