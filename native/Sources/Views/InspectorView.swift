import SwiftUI
import UniformTypeIdentifiers

struct InspectorView: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let ids = model.selectedIDs
        VStack(spacing: 0) {
            Picker("Inspector", selection: $model.inspectorTab) {
                ForEach(InspectorTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if ids.isEmpty {
                ContentUnavailableView("No Selection", systemImage: "music.note",
                                       description: Text(model.items.isEmpty ? "Open some music to edit its tags." : "Select one or more files to edit their tags."))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    Group {
                        switch model.inspectorTab {
                        case .tags: TagsInspector(ids: ids)
                        case .artwork: ArtworkInspector(ids: ids)
                        case .file: FileInspector(ids: ids)
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}

// MARK: Fields

/// A text field bound to one tag across several files. Shows "Mixed" when they differ.
/// Edits are staged (undoably) when the field loses focus or Return is pressed, to the files
/// that were selected when editing began.
struct InspectorField: View {
    let field: String
    let ids: [UUID]
    var placeholder = ""

    @Environment(LibraryModel.self) private var model
    @State private var draft = ""
    @State private var editingIDs: [UUID]?
    @FocusState private var focused: Bool

    var body: some View {
        let value = model.fieldValue(field, ids: ids)
        TextField(displayName(field), text: $draft, prompt: Text(value.isMixed ? "Mixed" : placeholder))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { draft = value.text }
            .onChange(of: value) { _, newValue in
                if !focused { draft = newValue.text }
            }
            .onChange(of: ids) { _, newIDs in
                if !focused { draft = model.fieldValue(field, ids: newIDs).text }
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused {
                    editingIDs = ids
                } else {
                    commit()
                }
            }
            .onSubmit(commit)
            .contextMenu {
                Button("Clear for \(ids.count == 1 ? "This File" : "All \(ids.count) Files")") {
                    model.setField(field, value: "", ids: ids)
                    draft = ""
                }
            }
    }

    private func commit() {
        let target = editingIDs ?? ids
        editingIDs = nil
        let current = model.fieldValue(field, ids: target)
        if current.isMixed && draft.isEmpty { return }
        if case .value(let existing) = current, existing == draft { return }
        model.setField(field, value: draft, ids: target)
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

// MARK: Tags tab

struct TagsInspector: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @AppStorage("inspectorShowMore") private var showMore = false
    @State private var addingField = false
    @State private var newFieldName = ""

    var body: some View {
        let items = model.items(ids)
        let extraKeys = Set(items.flatMap { $0.tags.keys }).subtracting(commonFields).union(model.extraInspectorFields).sorted()
        VStack(alignment: .leading, spacing: 14) {
            SelectionHeader(items: items)

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 7) {
                ForEach(primaryFields, id: \.self) { field in
                    FormRow(label: displayName(field)) { InspectorField(field: field, ids: ids) }
                }
                FormRow(label: "Track") {
                    HStack(spacing: 6) {
                        InspectorField(field: "track.number", ids: ids)
                        Text("of").foregroundStyle(.secondary)
                        InspectorField(field: "track.total", ids: ids)
                    }
                }
                FormRow(label: "Disc") {
                    HStack(spacing: 6) {
                        InspectorField(field: "disc.number", ids: ids)
                        Text("of").foregroundStyle(.secondary)
                        InspectorField(field: "disc.total", ids: ids)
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

struct SelectionHeader: View {
    let items: [AudioItem]

    var body: some View {
        HStack(spacing: 10) {
            ArtworkThumbnail(item: items.first { $0.hasCover }, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                if items.count == 1, let item = items.first {
                    Text(item.tags["title"].flatMap { $0.isEmpty ? nil : $0 } ?? item.url.deletingPathExtension().lastPathComponent)
                        .font(.headline)
                        .lineLimit(2)
                    Text(item.url.lastPathComponent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("\(items.count) files selected").font(.headline)
                    Text(artworkSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var artworkSummary: String {
        let withArt = items.filter(\.hasCover).count
        if withArt == 0 { return "No artwork" }
        if withArt == items.count { return "All have artwork" }
        return "\(withArt) of \(items.count) have artwork"
    }
}

// MARK: Artwork tab

struct ArtworkInspector: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @AppStorage("artworkKeepAspect") private var keepAspect = true
    @State private var dropTargeted = false

    var body: some View {
        let items = model.items(ids)
        let shown = items.first { $0.hasCover }
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary.opacity(0.5))
                if let shown {
                    ArtworkImage(item: shown, thumbnail: false, keepAspect: keepAspect)
                        .padding(6)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.badge.plus").font(.largeTitle)
                        Text("Drop an image here").font(.callout)
                    }
                    .foregroundStyle(.secondary)
                }
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .dropDestination(for: URL.self) { urls, _ in
                guard let image = urls.first(where: { url in LibraryModel.imageTypes.contains { UTType(filenameExtension: url.pathExtension)?.conforms(to: $0) ?? false } }) else { return false }
                model.setArtwork(from: image, for: ids)
                return true
            } isTargeted: { dropTargeted = $0 }
            .contextMenu {
                ArtworkMenuItems(model: model, ids: ids)
                Divider()
                Toggle("Keep Aspect Ratio", isOn: $keepAspect)
            }

            Text(artworkCaption(items: items, shown: shown))
                .font(.callout)
                .foregroundStyle(.secondary)

            // Full labels, never "Cho…": the main action gets its own row, and the rest stack when the
            // inspector is too narrow to fit them side by side.
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    model.findArtwork(for: ids)
                } label: {
                    Label("Find Artwork Online…", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .help("Search Apple Music, Deezer, the Cover Art Archive and more for high-resolution artwork (⇧⌘A)")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { secondaryButtons }
                    VStack(alignment: .leading, spacing: 6) { secondaryButtons }
                }
            }
            .controlSize(.regular)
        }
    }

    @ViewBuilder
    private var secondaryButtons: some View {
        Button {
            model.chooseArtwork(for: ids)
        } label: {
            Text("Choose…").fixedSize().frame(maxWidth: .infinity)
        }
        .help("Choose an image file")
        Button {
            model.pasteArtwork(ids)
        } label: {
            Text("Paste").fixedSize().frame(maxWidth: .infinity)
        }
        .help("Use the image on the clipboard")
        Menu {
            ArtworkMenuItems(model: model, ids: ids)
            Divider()
            Toggle("Keep Aspect Ratio", isOn: $keepAspect)
        } label: {
            Text("More")
        }
        .fixedSize()
        .help("Copy, save, resize or remove artwork")
    }

    private func artworkCaption(items: [AudioItem], shown: AudioItem?) -> String {
        let withArt = items.filter(\.hasCover).count
        let info = shown?.technical["cover_info"] ?? ""
        if items.count == 1 { return shown == nil ? "No artwork" : info }
        if withArt == 0 { return "None of the \(items.count) files have artwork" }
        return "\(withArt) of \(items.count) files have artwork" + (info.isEmpty ? "" : " · showing \(info)")
    }
}

// MARK: File tab

struct FileInspector: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model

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
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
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
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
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
                .lineLimit(3)
                .truncationMode(.middle)
        }
    }
}

// MARK: Artwork views

struct ArtworkImage: View {
    let item: AudioItem
    var thumbnail = true
    var keepAspect = true
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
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
            image = ArtworkCache.shared.cachedImage(for: item, thumbnail: thumbnail)
            if image == nil { image = await ArtworkCache.shared.image(for: item, thumbnail: thumbnail) }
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
