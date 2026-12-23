import SwiftUI
import UniformTypeIdentifiers

/// One scrolling sheet with collapsible Artwork, Tags and File sections, like Finder's Get Info.
struct InspectorView: View {
    @Environment(LibraryModel.self) private var model
    @AppStorage(InspectorSectionID.artwork.storageKey) private var artworkExpanded = true
    @AppStorage(InspectorSectionID.tags.storageKey) private var tagsExpanded = true
    @AppStorage(InspectorSectionID.file.storageKey) private var fileExpanded = false

    var body: some View {
        let ids = model.selectedIDs
        if ids.isEmpty {
            ContentUnavailableView("No Selection", systemImage: "music.note",
                                   description: Text(model.items.isEmpty ? "Open some music to edit its tags." : "Select one or more files to edit their tags."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let items = model.items(ids)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    InspectorHeader(items: items)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                    InspectorSection(title: "Artwork", isExpanded: $artworkExpanded) {
                        ArtworkHeaderActions(ids: ids, compact: !artworkExpanded)
                    } collapsed: {
                        ArtworkStrip(ids: ids)
                    } content: {
                        ArtworkInspector(ids: ids)
                    }

                    InspectorSection(title: "Tags", isExpanded: $tagsExpanded) {
                        EmptyView()
                    } collapsed: {
                        Text(tagSummary(items))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } content: {
                        TagsInspector(ids: ids)
                    }

                    InspectorSection(title: "File", isExpanded: $fileExpanded) {
                        EmptyView()
                    } collapsed: {
                        Text(FileInspector.summary(items))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } content: {
                        FileInspector(ids: ids)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func tagSummary(_ items: [AudioItem]) -> String {
        let artist = model.fieldValue("artist", ids: items.map(\.id))
        let album = model.fieldValue("album", ids: items.map(\.id))
        let parts = [artist, album].compactMap { value -> String? in
            if case .value(let text) = value, !text.isEmpty { return text }
            return nil
        }
        return parts.isEmpty ? "No artist or album" : parts.joined(separator: " — ")
    }
}

// MARK: Fields

/// A text field bound to one tag across several files. Shows "Multiple values" when they differ.
/// Edits are staged (undoably) when the field loses focus or Return is pressed, to the files
/// that were selected when editing began.
struct InspectorField: View {
    let field: String
    let ids: [UUID]
    var placeholder = ""
    /// Shown when the files disagree. Narrow fields (track and disc numbers) use a shorter word.
    var mixedPrompt = "Multiple values"

    @Environment(LibraryModel.self) private var model
    @State private var draft = ""
    /// The text last read from the files. `draft` differs from it only while there's typing to commit.
    @State private var loaded = ""
    @State private var editingIDs: [UUID]?
    @FocusState private var focused: Bool

    var body: some View {
        let value = model.fieldValue(field, ids: ids)
        TextField(displayName(field), text: $draft, prompt: Text(value.isMixed ? mixedPrompt : placeholder))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { load(ids) }
            .onChange(of: value) { _, newValue in
                // Undo, for example, changes the files under a field that still has focus. Text that Save has
                // just staged counts as loaded too, or a later Undo would be reversed on leaving the field.
                if draft == loaded || draft == newValue.text { load(ids) }
            }
            .onChange(of: ids) { _, newIDs in
                commit()
                if focused { editingIDs = newIDs }
                load(newIDs)
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused {
                    editingIDs = ids
                } else {
                    commit()
                    editingIDs = nil
                    load(ids)
                }
            }
            .onChange(of: draft) { _, text in
                if focused { model.noteTyping(text, field: field, ids: editingIDs ?? ids) }
            }
            .onSubmit(commit)
            .onExitCommand {
                model.pendingEdit = nil
                load(editingIDs ?? ids)
                focused = false
            }
            .help(value.isMixed ? "Multiple values" : draft)
            .contextMenu {
                Button("Clear for \(ids.count == 1 ? "This File" : "All \(ids.count) Files")") {
                    model.setField(field, value: "", ids: ids)
                    load(ids)
                }
            }
    }

    private func load(_ ids: [UUID]) {
        loaded = model.fieldValue(field, ids: ids).text
        draft = loaded
    }

    /// Stages the text for the files that were selected when typing began.
    private func commit() {
        guard draft != loaded else { return }
        loaded = draft
        let target = editingIDs ?? ids
        model.pendingEdit = nil
        if model.wouldChange(field, to: draft, ids: target) {
            model.setField(field, value: draft, ids: target)
        }
    }
}

/// Right-aligned label + control rows, like Get Info and System Settings.
struct FormRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
                .lineLimit(1)
            content
        }
    }
}

// MARK: Tags section

struct TagsInspector: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @AppStorage("inspectorShowMore") private var showMore = false
    @State private var addingField = false
    @State private var newFieldName = ""

    var body: some View {
        let items = model.items(ids)
        let extraKeys = Set(items.flatMap { $0.tags.keys }).subtracting(commonFields).union(model.extraInspectorFields).sorted()
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(primaryFields, id: \.self) { field in
                    FormRow(label: displayName(field)) { InspectorField(field: field, ids: ids) }
                }
                FormRow(label: "Track") {
                    HStack(spacing: 6) {
                        InspectorField(field: "track.number", ids: ids, mixedPrompt: "Multiple")
                        Text("of").foregroundStyle(.secondary)
                        InspectorField(field: "track.total", ids: ids, mixedPrompt: "Multiple")
                    }
                }
                FormRow(label: "Disc") {
                    HStack(spacing: 6) {
                        InspectorField(field: "disc.number", ids: ids, mixedPrompt: "Multiple")
                        Text("of").foregroundStyle(.secondary)
                        InspectorField(field: "disc.total", ids: ids, mixedPrompt: "Multiple")
                    }
                }
            }

            DisclosureGroup(isExpanded: $showMore) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 7) {
                    ForEach(secondaryFields, id: \.self) { field in
                        FormRow(label: displayName(field)) { InspectorField(field: field, ids: ids) }
                    }
                    ForEach(extraKeys, id: \.self) { field in
                        FormRow(label: displayName(field)) {
                            HStack(spacing: 4) {
                                InspectorField(field: field, ids: ids)
                                Button {
                                    model.removeField(field, ids: ids)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .help("Remove \(field) from \(ids.count == 1 ? "this file" : "these files")")
                            }
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                Text(showMore ? "More fields" : "More fields (\(secondaryFields.prefix(3).map(displayName).joined(separator: ", ")), \(secondaryFields.count - 3 + extraKeys.count) more)")
                    .foregroundStyle(.secondary)
            }

            Button {
                newFieldName = ""
                addingField = true
            } label: {
                Label("Add Field…", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .popover(isPresented: $addingField, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Field name").font(.headline)
                    TextField("e.g. lyricist, isrc, mood", text: $newFieldName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .onSubmit(addField)
                    HStack {
                        Spacer()
                        Button("Cancel") { addingField = false }
                        Button("Add", action: addField)
                            .keyboardShortcut(.defaultAction)
                            .disabled(normalizeKey(newFieldName).isEmpty)
                    }
                }
                .padding(14)
            }
        }
    }

    private func addField() {
        let key = normalizeKey(newFieldName)
        guard !key.isEmpty else { return }
        if !commonFields.contains(key) && !model.extraInspectorFields.contains(key) {
            model.extraInspectorFields.append(key)
        }
        showMore = true
        addingField = false
    }
}

/// Title and filename for one file; the count plus shared album and artist for several.
struct InspectorHeader: View {
    let items: [AudioItem]
    @Environment(LibraryModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if items.count == 1, let item = items.first {
                Text(item.tags["title"].flatMap { $0.isEmpty ? nil : $0 } ?? item.url.deletingPathExtension().lastPathComponent)
                    .font(.headline)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text(item.url.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(item.url.path)
            } else {
                Text("\(items.count) files selected").font(.headline)
                if !shared.isEmpty {
                    Text(shared)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// "Album — Artist" when every selected file agrees on them.
    private var shared: String {
        let ids = items.map(\.id)
        let values = ["album", "album_artist", "artist"].compactMap { field -> String? in
            if case .value(let text) = model.fieldValue(field, ids: ids), !text.isEmpty { return text }
            return nil
        }
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }.prefix(2).joined(separator: " — ")
    }
}

// MARK: File section

struct FileInspector: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model

    /// "MP3 · 320 kbps · 4:12" for one file; count, formats and total time for several.
    static func summary(_ items: [AudioItem]) -> String {
        if items.count == 1, let item = items.first {
            if item.hasError { return "Couldn't be read" }
            return [item.url.pathExtension.uppercased(), item.technical["bitrate"] ?? "", item.technical["duration"] ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
        let formats = Set(items.map { $0.url.pathExtension.uppercased() }).sorted().joined(separator: ", ")
        let seconds = items.reduce(0) { $0 + (Int($1.technical["duration_seconds"] ?? "") ?? 0) }
        return "\(items.count) files · \(formats) · \(MediaTools.formatDuration(Double(seconds)))"
    }

    var body: some View {
        let items = model.items(ids)
        VStack(alignment: .leading, spacing: 14) {
            if items.count == 1, let item = items.first {
                if item.hasError {
                    Label(item.error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                        .textSelection(.enabled)
                }
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    info("Name", item.url.lastPathComponent)
                    info("Folder", item.url.deletingLastPathComponent().path)
                    info("Format", item.technical["format"] ?? "")
                    info("Codec", item.technical["codec"] ?? "")
                    info("Bitrate", item.technical["bitrate"] ?? "")
                    info("Sample rate", item.technical["sample_rate"] ?? "")
                    info("Channels", item.technical["channels"] ?? "")
                    info("Duration", item.technical["duration"] ?? "")
                    info("Size", item.technical["file_size"] ?? "")
                    info("Modified", item.technical["modified"] ?? "")
                    info("Artwork", item.technical["cover_info"] ?? "None")
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    info("Files", "\(items.count)")
                    info("Formats", Set(items.map { $0.url.pathExtension.uppercased() }).sorted().joined(separator: ", "))
                    info("Duration", MediaTools.formatDuration(Double(items.reduce(0) { $0 + (Int($1.technical["duration_seconds"] ?? "") ?? 0) })))
                    info("Unsaved", "\(items.filter(\.isDirty).count)")
                    info("Unreadable", "\(items.filter(\.hasError).count)")
                }
            }
            HStack {
                Button("Reveal in Finder") { model.reveal(ids) }
                Button("Quick Look") { model.toggleQuickLook() }
            }
            Menu("Convert To") {
                ForEach(AudioConversionFormat.allCases) { format in
                    Button(format.rawValue) { model.confirmConvert(ids, to: format) }
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private func info(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value.isEmpty ? "—" : value)
                .textSelection(.enabled)
                .lineLimit(4)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .help(value)
        }
    }
}

// MARK: Artwork views

struct ArtworkImage: View {
    let item: AudioItem
    var thumbnail = true
    var keepAspect = true
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .help("The artwork couldn't be read")
            } else if let image {
                if keepAspect {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: image).resizable().interpolation(.high)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(item.id)-\(item.artworkRevision)-\(thumbnail)") {
            failed = false
            image = ArtworkCache.shared.cachedImage(for: item, thumbnail: thumbnail)
            guard image == nil else { return }
            let loaded = await ArtworkCache.shared.image(for: item, thumbnail: thumbnail)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

struct ArtworkThumbnail: View {
    let item: AudioItem?
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 5

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius).fill(.quaternary)
            if let item, item.hasCover {
                ArtworkImage(item: item, thumbnail: true, keepAspect: false)
                    .aspectRatio(1, contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}
