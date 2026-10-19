import SwiftUI

struct FileTableView: View {
    @Environment(LibraryModel.self) private var model
    @AppStorage("fileTableColumns") private var columns = TableColumnCustomization<AudioItem>()

    var body: some View {
        @Bindable var model = model
        Table(model.visibleItems, selection: $model.selection, sortOrder: $model.sortOrder, columnCustomization: $columns) {
            TableColumn("") { item in
                StatusGlyph(item: item)
            }
            .width(14)
            .customizationID("status")
            .disabledCustomizationBehavior(.all)

            TableColumn("#", sortUsing: FieldComparator(field: "track")) { item in
                EditableCell(item: item, field: "track.number", numeric: true)
            }
            .width(min: 26, ideal: 34, max: 60)
            .customizationID("track")

            TableColumn("Title", sortUsing: FieldComparator(field: "title")) { item in
                EditableCell(item: item, field: "title", fallback: item.url.deletingPathExtension().lastPathComponent)
            }
            .width(min: 120, ideal: 260)
            .customizationID("title")

            TableColumn("Artist", sortUsing: FieldComparator(field: "artist")) { item in
                EditableCell(item: item, field: "artist")
            }
            .width(min: 80, ideal: 160)
            .customizationID("artist")

            TableColumn("Album", sortUsing: FieldComparator(field: "album")) { item in
                EditableCell(item: item, field: "album")
            }
            .width(min: 80, ideal: 170)
            .customizationID("album")

            TableColumn("Year", sortUsing: FieldComparator(field: "date")) { item in
                EditableCell(item: item, field: "date", numeric: true)
            }
            .width(min: 36, ideal: 48, max: 90)
            .customizationID("date")

            TableColumn("Time", sortUsing: FieldComparator(field: "duration")) { item in
                Text(item.technical["duration"] ?? "")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 40, ideal: 50, max: 80)
            .customizationID("duration")

            Group {
                tagColumn("Album Artist", "album_artist")
                tagColumn("Genre", "genre")
                tagColumn("Disc", "disc")
                tagColumn("Composer", "composer")
                tagColumn("Comment", "comment")
                tagColumn("BPM", "bpm")
                tagColumn("Grouping", "grouping")
                tagColumn("Publisher", "publisher")
                tagColumn("Copyright", "copyright")
            }

            Group {
                infoColumn("Filename", "filename")
                infoColumn("Folder", "folder")
                infoColumn("Path", "path")
                infoColumn("Codec", "codec")
                infoColumn("Bitrate", "bitrate")
                infoColumn("Sample Rate", "sample_rate")
                infoColumn("Size", "file_size")
                infoColumn("Artwork", "cover_info")
                infoColumn("Encoded By", "encoded_by")
            }
        }
        .id(model.tableGeneration)
        .contextMenu(forSelectionType: UUID.self) { ids in
            FileContextMenu(ids: Array(ids))
        } primaryAction: { ids in
            beginEditing(ids)
        }
        .onKeyPress(.space) {
            guard model.editingCell == nil else { return .ignored }
            model.toggleQuickLook()
            return .handled
        }
        .onDeleteCommand {
            model.removeFromList(model.selection)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar()
        }
    }

    private func tagColumn(_ title: String, _ field: String) -> some TableColumnContent<AudioItem, FieldComparator> {
        TableColumn(title, sortUsing: FieldComparator(field: field)) { item in
            EditableCell(item: item, field: field)
        }
        .width(min: 40, ideal: 120)
        .customizationID(field)
        .defaultVisibility(.hidden)
    }

    private func infoColumn(_ title: String, _ field: String) -> some TableColumnContent<AudioItem, FieldComparator> {
        TableColumn(title, sortUsing: FieldComparator(field: field)) { item in
            Text(item.value(field))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.value(field))
        }
        .width(min: 40, ideal: field == "path" ? 320 : 110)
        .customizationID(field)
        .defaultVisibility(.hidden)
    }

    /// Double-click edits the cell under the pointer; Return edits the title of the selected row.
    private func beginEditing(_ ids: Set<UUID>) {
        guard ids.count == 1, let id = ids.first else {
            model.showInspector = true
            UserDefaults.standard.set(true, forKey: InspectorSectionID.tags.storageKey)
            return
        }
        let fromKeyboard = NSApp.currentEvent?.type == .keyDown
        let field = fromKeyboard ? "title" : (model.hoveredField ?? "title")
        model.editingCell = CellRef(id: id, field: field)
    }
}

struct StatusGlyph: View {
    let item: AudioItem

    var body: some View {
        Group {
            if item.hasError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(item.error)
            } else if item.isDirty {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .help("Unsaved changes")
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity)
        .font(.caption)
    }
}

/// A table cell that shows text and turns into a text field when the model says it's being edited.
struct EditableCell: View {
    let item: AudioItem
    let field: String
    var numeric = false
    var fallback: String?

    @Environment(LibraryModel.self) private var model
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var isEditing: Bool {
        model.editingCell == CellRef(id: item.id, field: field)
    }

    var body: some View {
        let value = LibraryModel.read(field, from: item.tags)
        Group {
            if isEditing {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onAppear {
                        draft = value
                        DispatchQueue.main.async { focused = true }
                    }
                    .onSubmit(commit)
                    .onExitCommand { model.editingCell = nil }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused { commit() }
                    }
            } else if value.isEmpty, let fallback {
                Text(fallback)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else {
                Text(value)
                    .lineLimit(1)
                    .monospacedDigit()
                    .foregroundStyle(numeric ? .secondary : .primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: numeric && !isEditing ? .trailing : .leading)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.hoveredField = field }
        }
    }

    private func commit() {
        guard isEditing else { return }
        model.editingCell = nil
        if draft != LibraryModel.read(field, from: item.tags) {
            model.setField(field, value: draft, ids: [item.id])
        }
    }
}

struct FileContextMenu: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model

    var body: some View {
        let targets = ids.isEmpty ? model.selectedIDs : ids
        Button("Save") { model.save(targets) }
            .disabled(!model.items(targets).contains { $0.isDirty })
        Divider()
        Button("Quick Look") {
            model.selection = Set(targets)
            model.quickLookURL = model.item(targets.first ?? UUID())?.url
        }
        Button("Reveal in Finder") { model.reveal(targets) }
        Button("Open in Default App") { model.openInDefaultApp(targets) }
        if targets.count == 1, let id = targets.first {
            Button("Show Album") { model.showAlbum(containing: id) }
        }
        Divider()
        Menu("Artwork") {
            ArtworkMenuItems(model: model, ids: targets)
        }
        Menu("Convert To") {
            ForEach(AudioConversionFormat.allCases) { format in
                Button(format.rawValue) { model.confirmConvert(targets, to: format) }
            }
        }
        Divider()
        Button("Select All Files") { model.selectAll() }
        Button("Invert Selection") { model.invertSelection() }
        Button("Remove from List") { model.removeFromList(Set(targets)) }
    }
}
