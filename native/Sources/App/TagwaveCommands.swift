import SwiftUI

struct TagwaveCommands: Commands {
    let model: LibraryModel

    private var hasFiles: Bool { !model.items.isEmpty }
    private var hasSelection: Bool { !model.selection.isEmpty }
    private var selectionHasArtwork: Bool { model.selectedItems.contains { $0.hasCover } }

    /// Asks the toolbar directly: SwiftUI's own switch does nothing while the field already has text in it.
    private func focusSearchField() {
        for item in NSApp.mainWindow?.toolbar?.items ?? [] {
            if let searchItem = item as? NSSearchToolbarItem { searchItem.beginSearchInteraction() }
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Folder…") { model.openFolderPanel() }
                .keyboardShortcut("o")
            Button("Open Files…") { model.openFilesPanel() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Open Playlist…") { model.openPlaylistPanel() }
        }

        CommandGroup(replacing: .saveItem) {
            Button(model.dirtyCount > 0 ? "Save \(model.dirtyCount) Changed \(model.dirtyCount == 1 ? "File" : "Files")" : "Save") { model.saveAll() }
                .keyboardShortcut("s")
                .disabled(!model.hasUnsavedChanges || model.isWriting)
            Button("Save Selected Files") { model.saveSelected() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!(model.pendingEdit != nil || model.selectedItems.contains { $0.isDirty }) || model.isWriting)
            Divider()
            Menu("Export List") {
                Button("CSV…") { model.export(kind: "csv") }
                Button("JSON…") { model.export(kind: "json") }
                Button("HTML…") { model.export(kind: "html") }
            }
            .disabled(!hasFiles)
            Button("Create Playlist…") { model.generatePlaylist() }
                .disabled(!hasFiles)
            Divider()
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w")
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Select All Files") { model.selectAll() }
                .disabled(!hasFiles)
            Button("Invert Selection") { model.invertSelection() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(!hasFiles)
            Button("Remove from List") { model.confirmRemoveFromList(model.selection) }
                .disabled(!hasSelection)
            Divider()
            Button("Find") { focusSearchField() }
                .keyboardShortcut("f")
                .disabled(!hasFiles)
        }

        CommandGroup(after: .sidebar) {
            Toggle("as Files", isOn: Binding(get: { model.viewMode == .files }, set: { _ in model.viewMode = .files }))
                .keyboardShortcut("1")
            Toggle("as Albums", isOn: Binding(get: { model.viewMode == .albums }, set: { _ in model.viewMode = .albums }))
                .keyboardShortcut("2")
            Divider()
            Button(model.showInspector ? "Hide Inspector" : "Show Inspector") { model.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Menu("Inspector Sections") {
                InspectorSectionToggles()
            }
            Divider()
        }

        CommandMenu("Tag") {
            Group {
            Button("Rename from Tags…") { model.activeSheet = .renameFromTags }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Tags from Filename…") { model.activeSheet = .tagsFromFilename }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Button("Copy Between Fields…") { model.activeSheet = .tagToTag }
                .keyboardShortcut("3", modifiers: [.command, .option])
            Button("Number Tracks…") { model.activeSheet = .autoNumber }
                .keyboardShortcut("4", modifiers: [.command, .option])
            Divider()
            Button("Replace…") { model.activeSheet = .replace(regex: false) }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Replace with Regular Expression…") { model.activeSheet = .replace(regex: true) }
            Button("Change Case…") { model.activeSheet = .caseConversion }
                .keyboardShortcut("k", modifiers: [.command, .option])
            Divider()
            Button("Edit All Tags") {
                model.showInspector = true
                UserDefaults.standard.set(true, forKey: InspectorSectionID.tags.storageKey)
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            }
            .disabled(!hasFiles)
        }

        CommandMenu("Tools") {
            Button("Look Up on MusicBrainz…") { model.activeSheet = .lookup(.musicBrainz, ids: model.toolTargets().map(\.id)) }
                .keyboardShortcut("l")
                .disabled(!hasFiles)
            Button("Look Up on Discogs…") { model.activeSheet = .lookup(.discogs, ids: model.toolTargets().map(\.id)) }
                .disabled(!hasFiles)
            Divider()
            Button("Find Artwork…") { model.findArtwork(for: model.toolTargets().map(\.id)) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!hasFiles)
            Button("Find Artwork for Albums…") { model.activeSheet = .batchArtwork }
                .disabled(!hasFiles)
            Menu("Artwork") {
                ArtworkMenuItems(model: model, ids: model.selectedIDs)
            }
            .disabled(!hasSelection)
            Menu("Convert To") {
                ForEach(AudioConversionFormat.allCases) { format in
                    Button(format.rawValue) { model.confirmConvert(model.selectedIDs, to: format) }
                }
            }
            .disabled(!hasSelection)
            Divider()
            Button("Quick Look") { model.toggleQuickLook() }
                .disabled(!hasSelection)
            Button("Reveal in Finder") { model.reveal(model.selectedIDs) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!hasSelection)
            Button("Open in Default App") { model.openInDefaultApp(model.selectedIDs) }
                .disabled(!hasSelection)
        }

        CommandGroup(before: .windowList) {
            OpenActivityButton()
            Divider()
        }
    }
}

private struct OpenActivityButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let _ = (AppDelegate.openWindow = openWindow)
        Button("Activity") { openWindow(id: "activity") }
            .keyboardShortcut("l", modifiers: [.command, .shift])
    }
}

/// Artwork actions shared by the menu bar, context menus and the inspector.
struct ArtworkMenuItems: View {
    let model: LibraryModel
    let ids: [UUID]

    private var hasArtwork: Bool { model.items(ids).contains { $0.hasCover } }

    var body: some View {
        Button("Find Artwork Online…") { model.findArtwork(for: ids) }
        Button("Choose Image…") { model.chooseArtwork(for: ids) }
        if ids.count > 1 {
            Button("Use Shown Cover for All \(ids.count)") {
                let shown = model.shownCoverSourceID.flatMap { ids.contains($0) ? $0 : nil }
                if let source = shown ?? ids.first(where: { model.item($0)?.hasCover == true }) {
                    model.copyArtwork(from: source, to: ids, actionName: "Use Cover for All")
                }
            }
            .disabled(!hasArtwork)
        }
        Button("Paste Image") { model.pasteArtwork(ids) }
        Divider()
        Button("Copy Image") { model.copyArtworkToPasteboard(ids.first { model.item($0)?.hasCover == true }) }
            .disabled(!hasArtwork)
        Button("Save Image As…") { model.saveArtwork(ids) }
            .disabled(!hasArtwork)
        Button("Resize or Convert…") {
            model.selection = Set(ids)
            model.activeSheet = .adjustArtwork
        }
        .disabled(!hasArtwork)
        Menu("Picture Type") {
            Button("Front Cover") { model.setArtworkType("Cover (front)", ids: ids) }
            Button("Back Cover") { model.setArtworkType("Cover (back)", ids: ids) }
            Menu("More") {
                ForEach(coverTypeNames.filter { !$0.hasPrefix("Cover") }, id: \.self) { type in
                    Button(type) { model.setArtworkType(type, ids: ids) }
                }
            }
        }
        .disabled(!hasArtwork)
        Button("Description…") {
            model.selection = Set(ids)
            model.activeSheet = .artworkDescription
        }
        .disabled(!hasArtwork)
        Divider()
        Button("Remove Artwork", role: .destructive) { model.removeArtwork(ids) }
            .disabled(!hasArtwork)
    }
}
