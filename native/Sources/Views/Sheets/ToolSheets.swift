import SwiftUI

// MARK: Rename from tags

struct RenameSheet: View {
    let targets: [AudioItem]
    @Environment(LibraryModel.self) private var model
    @AppStorage(Prefs.renamePattern) private var pattern = Prefs.defaultRenamePattern

    var body: some View {
        let rows = model.renamePreview(pattern: pattern, targets: targets)
        let renamable = rows.filter(\.canRename).count
        let conflicts = rows.filter { $0.problem != nil }.count
        let replaced = rows.contains { $0.replacedCharacters && !$0.unchanged }
        SheetScaffold(
            title: "Rename from Tags",
            subtitle: subtitle(renamable: renamable, conflicts: conflicts, total: rows.count),
            note: conflicts > 0 ? "\(conflicts) \(conflicts == 1 ? "file is" : "files are") skipped because of a conflict." : (replaced ? "Characters like / and : in tags become _." : "Renames can be undone with ⌘Z."),
            noteIsWarning: conflicts > 0,
            primaryTitle: "Rename \(renamable) \(renamable == 1 ? "File" : "Files")",
            primaryDisabled: renamable == 0,
            width: 760
        ) {
            model.performRename(rows)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                PatternField(pattern: $pattern)
                Table(rows) {
                    TableColumn("Current name") { row in
                        Text(row.from.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    }
                    .width(min: 160, ideal: 240)
                    TableColumn("New name") { row in
                        HStack(spacing: 6) {
                            Text(relativePath(row))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(row.unchanged ? .secondary : .primary)
                            if let problem = row.problem {
                                Text("· \(problem)").foregroundStyle(.red).font(.callout.weight(.medium))
                            } else if row.unchanged {
                                Text("· unchanged").foregroundStyle(.secondary).font(.callout)
                            }
                        }
                    }
                }
                .tableStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(height: 300)
            }
        }
    }

    private func subtitle(renamable: Int, conflicts: Int, total: Int) -> String {
        "\(renamable) of \(total) \(total == 1 ? "file" : "files") will be renamed"
    }

    /// New path relative to the file's current folder, so folder patterns read clearly.
    private func relativePath(_ row: RenameRow) -> String {
        let base = row.from.deletingLastPathComponent().path + "/"
        return row.to.path.hasPrefix(base) ? String(row.to.path.dropFirst(base.count)) : row.to.path
    }
}

// MARK: Tags from filename

struct TagsFromFilenameSheet: View {
    let targets: [AudioItem]
    @Environment(LibraryModel.self) private var model
    @AppStorage(Prefs.filenamePattern) private var pattern = Prefs.defaultFilenamePattern

    var body: some View {
        let parsed = targets.map { ($0, tagsFromFilename(stem: $0.url.deletingPathExtension().lastPathComponent, pattern: pattern)) }
        let matched = parsed.filter { !$0.1.isEmpty }.count
        let rows: [ChangeRow] = parsed.flatMap { item, tags -> [ChangeRow] in
            if tags.isEmpty { return [ChangeRow(file: item.shortName, field: "", old: "", new: "", problem: "Filename doesn't match the pattern")] }
            return tags.keys.sorted().compactMap { key in
                let old = LibraryModel.read(key, from: item.tags)
                return old == tags[key] ? nil : ChangeRow(file: item.shortName, field: displayName(key), old: old, new: tags[key] ?? "")
            }
        }
        SheetScaffold(
            title: "Tags from Filename",
            subtitle: "\(matched) of \(targets.count) filenames match",
            note: "Use %dummy% to skip part of a name. Changes are staged until you save.",
            primaryTitle: "Apply to \(matched) \(matched == 1 ? "File" : "Files")",
            primaryDisabled: matched == 0,
            width: 760
        ) {
            model.applyTagsFromFilename(pattern: pattern, targets: targets)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                PatternField(pattern: $pattern, tokens: [("Artist", "%artist%"), ("Album", "%album%"), ("Track", "%track%"), ("Title", "%title%"), ("Year", "%date%"), ("Skip", "%dummy%")])
                if let first = targets.first {
                    Text("Example: \(first.url.deletingPathExtension().lastPathComponent)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                ChangePreview(rows: rows)
            }
        }
    }
}

// MARK: Replace

struct ReplaceSheet: View {
    let targets: [AudioItem]
    let regex: Bool
    @Environment(LibraryModel.self) private var model
    @State private var find = ""
    @State private var replacement = ""
    @State private var caseSensitive = false
    @State private var fields: Set<String> = ["title", "artist", "album"]

    var body: some View {
        let (changes, error) = compute()
        let fileCount = Set(changes.keys).count
        SheetScaffold(
            title: regex ? "Replace with Regular Expression" : "Replace",
            subtitle: "\(targets.count) \(targets.count == 1 ? "file" : "files")",
            note: error ?? (regex ? "Use $1, $2… in the replacement to insert captured groups." : "Changes are staged until you save."),
            noteIsWarning: error != nil,
            primaryTitle: "Replace in \(fileCount) \(fileCount == 1 ? "File" : "Files")",
            primaryDisabled: fileCount == 0,
            width: 760
        ) {
            model.applyChanges(regex ? "Regex Replace" : "Replace", changes.mapValues { $0.mapValues { Optional($0) } })
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Find").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        TextField(regex ? "Regular expression" : "Text", text: $find)
                            .textFieldStyle(.roundedBorder)
                            .font(regex ? .system(.body, design: .monospaced) : .body)
                    }
                    GridRow {
                        Text("Replace with").foregroundStyle(.secondary)
                        TextField("Replacement", text: $replacement)
                            .textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Toggle("Match case", isOn: $caseSensitive).toggleStyle(.checkbox)
                    }
                }
                Text("In fields").font(.callout).foregroundStyle(.secondary)
                FieldPicker(selected: $fields)
                ChangePreview(rows: previewRows(changes), emptyText: find.isEmpty ? "Type something to find." : "No matches.")
            }
        }
    }

    private func compute() -> ([UUID: [String: String]], String?) {
        guard !find.isEmpty else { return ([:], nil) }
        var expression: NSRegularExpression?
        if regex {
            do {
                expression = try NSRegularExpression(pattern: find, options: caseSensitive ? [] : [.caseInsensitive])
            } catch {
                return ([:], "That isn't a valid regular expression.")
            }
        }
        var changes: [UUID: [String: String]] = [:]
        for item in targets {
            for field in fields {
                let old = item.tags[field] ?? ""
                let new: String
                if let expression {
                    new = expression.stringByReplacingMatches(in: old, range: NSRange(old.startIndex..., in: old), withTemplate: replacement)
                } else {
                    new = old.replacingOccurrences(of: find, with: replacement, options: caseSensitive ? [] : [.caseInsensitive])
                }
                if new != old { changes[item.id, default: [:]][field] = new }
            }
        }
        return (changes, nil)
    }

    private func previewRows(_ changes: [UUID: [String: String]]) -> [ChangeRow] {
        targets.flatMap { item in
            (changes[item.id] ?? [:]).sorted { $0.key < $1.key }.map {
                ChangeRow(file: item.shortName, field: displayName($0.key), old: item.tags[$0.key] ?? "", new: $0.value)
            }
        }
    }
}

// MARK: Case conversion

struct CaseSheet: View {
    let targets: [AudioItem]
    @Environment(LibraryModel.self) private var model
    @State private var mode: CaseMode = .title
    @State private var fields: Set<String> = ["title", "artist", "album"]

    var body: some View {
        var changes: [UUID: [String: String?]] = [:]
        var rows: [ChangeRow] = []
        for item in targets {
            for field in fields.sorted() {
                let old = item.tags[field] ?? ""
                let new = mode.apply(old)
                if new != old {
                    changes[item.id, default: [:]][field] = new
                    rows.append(ChangeRow(file: item.shortName, field: displayName(field), old: old, new: new))
                }
            }
        }
        let count = changes.count
        return SheetScaffold(
            title: "Change Case",
            subtitle: "\(targets.count) \(targets.count == 1 ? "file" : "files")",
            note: mode == .title ? "Words already in capitals (AC/DC) and names like McCartney are kept; small words stay lowercase." : "Changes are staged until you save.",
            primaryTitle: "Change \(count) \(count == 1 ? "File" : "Files")",
            primaryDisabled: count == 0,
            width: 760
        ) {
            model.applyChanges("Change Case", changes)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Case", selection: $mode) {
                    ForEach(CaseMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                FieldPicker(selected: $fields)
                ChangePreview(rows: rows)
            }
        }
    }
}

// MARK: Auto number

struct AutoNumberSheet: View {
    let targets: [AudioItem]
    @Environment(LibraryModel.self) private var model
    @State private var start = 1
    @State private var padding = 2
    @State private var includeTotal = true
    @State private var restartPerFolder = true
    @State private var setDisc = false
    @State private var discNumber = 1
    @State private var discTotal = 1

    var body: some View {
        let plan = makePlan()
        let rows = targets.compactMap { item -> ChangeRow? in
            guard let entry = plan[item.id] else { return nil }
            let newTrack = entry.track + (entry.disc.map { "  (disc \($0))" } ?? "")
            let oldTrack = (item.tags["track"] ?? "") + (setDisc ? "  (disc \(item.tags["disc"] ?? "—"))" : "")
            return ChangeRow(file: item.shortName, field: "Track", old: oldTrack, new: newTrack)
        }
        SheetScaffold(
            title: "Number Tracks",
            subtitle: "\(targets.count) \(targets.count == 1 ? "file" : "files"), numbered in the order shown in the list",
            note: "Sort the list first to change the order. Changes are staged until you save.",
            primaryTitle: "Number \(targets.count) \(targets.count == 1 ? "File" : "Files")",
            primaryDisabled: targets.isEmpty,
            width: 700
        ) {
            model.applyAutoNumber(plan)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Start at").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Stepper(value: $start, in: 0...999) { Text("\(start)").monospacedDigit() }
                        Text("Digits").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Stepper(value: $padding, in: 1...3) { Text(padding == 1 ? "1 (no padding)" : "\(padding)").monospacedDigit() }
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Toggle("Add totals (3/12)", isOn: $includeTotal).toggleStyle(.checkbox)
                        Color.clear.frame(width: 1, height: 1)
                        Toggle("Restart in each folder", isOn: $restartPerFolder).toggleStyle(.checkbox)
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Toggle("Set disc number", isOn: $setDisc).toggleStyle(.checkbox)
                        Color.clear.frame(width: 1, height: 1)
                        HStack {
                            Stepper(value: $discNumber, in: 1...99) { Text("Disc \(discNumber)").monospacedDigit() }
                            Stepper(value: $discTotal, in: 1...99) { Text("of \(discTotal)").monospacedDigit() }
                        }
                        .disabled(!setDisc)
                    }
                }
                ChangePreview(rows: rows)
            }
        }
    }

    private func makePlan() -> [UUID: (track: String, disc: String?)] {
        let groups: [[AudioItem]]
        if restartPerFolder {
            var order: [URL] = []
            var byFolder: [URL: [AudioItem]] = [:]
            for item in targets {
                let folder = item.url.deletingLastPathComponent()
                if byFolder[folder] == nil { order.append(folder) }
                byFolder[folder, default: []].append(item)
            }
            groups = order.map { byFolder[$0]! }
        } else {
            groups = [targets]
        }
        var plan: [UUID: (track: String, disc: String?)] = [:]
        for group in groups {
            let total = start + group.count - 1
            for (offset, item) in group.enumerated() {
                let number = String(format: "%0\(padding)d", start + offset)
                let track = includeTotal ? joinNumberPair(number: number, total: String(total)) : number
                let disc = setDisc ? joinNumberPair(number: String(discNumber), total: discTotal > 1 || discNumber > 1 ? String(discTotal) : "") : nil
                plan[item.id] = (track, disc)
            }
        }
        return plan
    }
}

// MARK: Copy between fields (tag to tag)

struct TagToTagSheet: View {
    let targets: [AudioItem]
    @Environment(LibraryModel.self) private var model
    @AppStorage(Prefs.tagToTagFormat) private var format = Prefs.defaultTagToTagFormat
    @State private var destination = "comment"

    var body: some View {
        let field = normalizeKey(destination)
        var changes: [UUID: [String: String?]] = [:]
        var rows: [ChangeRow] = []
        if !field.isEmpty {
            for item in targets {
                let new = renderFormat(format, tags: item.tags, url: item.url)
                let old = item.tags[field] ?? ""
                if new != old {
                    changes[item.id] = [field: new]
                    rows.append(ChangeRow(file: item.shortName, field: displayName(field), old: old, new: new))
                }
            }
        }
        let count = changes.count
        return SheetScaffold(
            title: "Copy Between Fields",
            subtitle: "Fill one field from a pattern built from other fields",
            note: "Changes are staged until you save.",
            primaryTitle: "Update \(count) \(count == 1 ? "File" : "Files")",
            primaryDisabled: count == 0,
            width: 760
        ) {
            model.applyChanges("Copy Between Fields", changes)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Set").foregroundStyle(.secondary)
                    Picker("Field", selection: $destination) {
                        ForEach(commonFields.filter { $0 != "track" && $0 != "disc" }, id: \.self) { Text(displayName($0)).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                    Text("to").foregroundStyle(.secondary)
                }
                PatternField(pattern: $format)
                ChangePreview(rows: rows)
            }
        }
    }
}

// MARK: Artwork sheets

struct AdjustArtworkSheet: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @State private var options = CoverAdjustment()

    var body: some View {
        let count = model.items(ids).filter(\.hasCover).count
        SheetScaffold(
            title: "Resize or Convert Artwork",
            subtitle: "\(count) \(count == 1 ? "file has" : "files have") artwork",
            note: "This rewrites the files now and can't be undone.",
            noteIsWarning: true,
            primaryTitle: "Adjust \(count) \(count == 1 ? "File" : "Files")",
            primaryDisabled: count == 0,
            width: 460
        ) {
            model.adjustArtwork(options, ids: ids)
        } content: {
            Form {
                Picker("Format", selection: $options.format) {
                    ForEach(CoverImageFormat.allCases) { Text($0.rawValue).tag($0) }
                }
                if options.format != .png {
                    LabeledContent("JPEG quality") {
                        HStack {
                            Slider(value: Binding(get: { Double(options.quality) }, set: { options.quality = Int($0) }), in: 40...100, step: 5)
                            Text("\(options.quality)").monospacedDigit().frame(width: 30)
                        }
                    }
                }
                Toggle("Resize", isOn: $options.resize)
                if options.resize {
                    Picker("Method", selection: $options.strategy) {
                        ForEach(CoverResizeStrategy.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Stepper(value: $options.size, in: 100...4000, step: 100) {
                        LabeledContent("Size", value: "\(options.size) px")
                    }
                }
            }
        }
    }
}

struct ArtworkDescriptionSheet: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @State private var text = ""

    var body: some View {
        let count = model.items(ids).filter(\.hasCover).count
        SheetScaffold(
            title: "Artwork Description",
            subtitle: "\(count) \(count == 1 ? "file" : "files") with artwork",
            note: "This rewrites the files now.",
            primaryTitle: "Set Description",
            primaryDisabled: count == 0,
            width: 420
        ) {
            model.setArtworkDescription(text, ids: ids)
        } content: {
            TextField("Description", text: $text)
                .textFieldStyle(.roundedBorder)
        }
    }
}
