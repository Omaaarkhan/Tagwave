import SwiftUI

struct SheetHost: View {
    let sheet: ActiveSheet
    @Environment(LibraryModel.self) private var model

    var body: some View {
        switch sheet {
        case .renameFromTags: RenameSheet(targets: model.toolTargets())
        case .tagsFromFilename: TagsFromFilenameSheet(targets: model.toolTargets())
        case .replace(let regex): ReplaceSheet(targets: model.toolTargets(), regex: regex)
        case .caseConversion: CaseSheet(targets: model.toolTargets())
        case .autoNumber: AutoNumberSheet(targets: model.orderedTargets())
        case .tagToTag: TagToTagSheet(targets: model.toolTargets())
        case .adjustArtwork: AdjustArtworkSheet(ids: model.selectedIDs)
        case .artworkDescription: ArtworkDescriptionSheet(ids: model.selectedIDs)
        case .lookup(let source, let ids): LookupSheet(source: source, ids: ids)
        case .findArtwork(let ids): FindArtworkSheet(ids: ids, tags: model.items(ids).map(\.tags))
        case .batchArtwork: BatchArtworkSheet()
        }
    }
}

/// Title, content and a Cancel / primary button footer shared by the tool sheets.
struct SheetScaffold<Content: View>: View {
    let title: String
    var subtitle: String = ""
    var note: String = ""
    var noteIsWarning = false
    let primaryTitle: String
    var primaryDisabled = false
    var width: CGFloat = 640
    let primary: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 18)
            .padding(.bottom, 10)

            content
                .padding(.horizontal, 18)

            Divider().padding(.top, 14)
            HStack(spacing: 8) {
                if !note.isEmpty {
                    Label(note, systemImage: noteIsWarning ? "exclamationmark.triangle" : "info.circle")
                        .font(.callout)
                        .foregroundStyle(noteIsWarning ? .orange : .secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(primaryTitle) {
                    primary()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(primaryDisabled)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: width)
    }
}

/// Monospaced pattern field with buttons that insert placeholders at the end.
struct PatternField: View {
    @Binding var pattern: String
    var tokens: [(String, String)] = [
        ("Artist", "%artist%"), ("Album", "%album%"), ("Album artist", "%album_artist%"),
        ("Track", "$num(%track%,2)"), ("Disc", "%disc%"), ("Title", "%title%"), ("Year", "%year%"), ("Genre", "%genre%")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Pattern", text: $pattern)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            HStack(spacing: 6) {
                ForEach(tokens, id: \.0) { token in
                    Button(token.0) { pattern += token.1 }
                        .controlSize(.small)
                }
            }
        }
    }
}

/// Checkbox grid for choosing which fields a tool touches.
struct FieldPicker: View {
    @Binding var selected: Set<String>
    var fields: [String] = editableTextFields

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 5), alignment: .leading, spacing: 6) {
            ForEach(fields, id: \.self) { field in
                Toggle(displayName(field), isOn: Binding(
                    get: { selected.contains(field) },
                    set: { if $0 { selected.insert(field) } else { selected.remove(field) } }
                ))
                .toggleStyle(.checkbox)
            }
        }
    }
}

struct ChangeRow {
    var file: String
    var field: String
    var old: String
    var new: String
    var problem: String?
}

/// Before/after preview table used by the tag tool sheets.
struct ChangePreview: View {
    /// Rows numbered by position, so the table keeps its scroll position when the preview is worked out again.
    private struct NumberedRow: Identifiable {
        let id: Int
        let change: ChangeRow
    }

    let rows: [ChangeRow]
    var showField = true
    var emptyText = "Nothing would change."

    var body: some View {
        Group {
            if rows.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Table(rows.enumerated().map { NumberedRow(id: $0.offset, change: $0.element) }) {
                    TableColumn("File") { Text($0.change.file).lineLimit(1).truncationMode(.middle) }
                        .width(min: 120, ideal: 180)
                    TableColumn("Field") { Text($0.change.field).foregroundStyle(.secondary) }
                        .width(min: 60, ideal: 80, max: 120)
                    TableColumn("Before") { Text($0.change.old.isEmpty ? "—" : $0.change.old).foregroundStyle(.secondary).strikethrough(!$0.change.old.isEmpty) }
                    TableColumn("After") { row in
                        if let problem = row.change.problem {
                            Text(problem).foregroundStyle(.red)
                        } else {
                            Text(row.change.new.isEmpty ? "(empty)" : row.change.new).foregroundStyle(.green)
                        }
                    }
                }
                .tableStyle(.bordered(alternatesRowBackgrounds: true))
            }
        }
        .frame(height: 260)
    }
}

extension AudioItem {
    var shortName: String { url.lastPathComponent }
}
