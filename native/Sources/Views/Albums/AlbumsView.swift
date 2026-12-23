import SwiftUI

struct AlbumsView: View {
    @Environment(LibraryModel.self) private var model
    @AppStorage("albumShelfWidth") private var shelfWidth = 236.0

    var body: some View {
        // An HStack with a drag handle rather than HSplitView: inside the split view's detail column with an
        // inspector, HSplitView sends AppKit into an endless constraint pass and the app crashes.
        HStack(spacing: 0) {
            AlbumShelf()
                .frame(minWidth: 150, idealWidth: shelfWidth, maxWidth: shelfWidth)
            ResizeHandle(width: $shelfWidth, range: 150...420)
            Group {
                if let album = model.selectedAlbum {
                    AlbumPage(album: album)
                } else if model.albums.isEmpty && !model.isBusy {
                    NoMatchingFilesView(model: model)
                } else {
                    ContentUnavailableView("Choose an Album", systemImage: "square.stack",
                                           description: Text("Albums are grouped by album title within each folder. Badges show how many problems each one has."))
                }
            }
            .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
        // Report no minimum width to the split view. When the window is narrower than the panes' minimums
        // add up to, the split view and its inspector otherwise loop on constraint updates until AppKit
        // raises an exception and the app crashes. The panes clip instead.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if model.selectedAlbum == nil { model.selectedAlbumID = model.albums.first?.id }
        }
        .onChange(of: model.albums.map(\.id)) { _, ids in
            if model.selectedAlbum == nil, let first = ids.first { model.selectedAlbumID = first }
        }
    }
}

/// A one-point divider with a wider invisible grip that resizes the view to its left.
struct ResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var startWidth: Double?

    var body: some View {
        Divider()
            .overlay {
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { value in
                                let start = startWidth ?? width
                                startWidth = start
                                width = min(max(start + value.translation.width, range.lowerBound), range.upperBound)
                            }
                            .onEnded { _ in startWidth = nil }
                    )
            }
    }
}

struct AlbumShelf: View {
    @Environment(LibraryModel.self) private var model
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 14, alignment: .top)]

    var body: some View {
        let selectedID = model.selectedAlbum?.id
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ForEach(model.albums) { album in
                    AlbumCard(album: album, issues: model.health(for: album).count, isSelected: selectedID == album.id)
                        .onTapGesture {
                            model.selectedAlbumID = album.id
                            model.selection = []
                        }
                        .accessibilityAction {
                            model.selectedAlbumID = album.id
                            model.selection = []
                        }
                        .contextMenu {
                            Button("Select Tracks") {
                                model.selectedAlbumID = album.id
                                model.selection = Set(album.itemIDs)
                            }
                            Button("Look Up on MusicBrainz…") { model.activeSheet = .lookup(.musicBrainz, ids: album.itemIDs) }
                            Button("Find Artwork…") { model.findArtwork(for: album.itemIDs) }
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([album.folder]) }
                            Button("Show in File List") {
                                model.selection = Set(album.itemIDs)
                                model.viewMode = .files
                            }
                        }
                }
            }
            .padding(14)
        }
        .background(.background.secondary)
    }
}

struct AlbumCard: View {
    let album: AlbumGroup
    let issues: Int
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ArtworkThumbnail(item: album.coverItem, size: 104, cornerRadius: 6)
                .overlay(alignment: .bottomTrailing) {
                    HealthBadge(issues: issues)
                        .padding(5)
                }
                .overlay(alignment: .topLeading) {
                    if album.isDirty {
                        Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                            .overlay(Circle().stroke(.white, lineWidth: 1.5))
                            .padding(5)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3)
                        .padding(-3)
                }
            Text(album.title)
                .font(.callout.weight(.semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(album.artist.isEmpty ? trackCountText(album.items.count) : album.artist)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 104)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title)\(album.artist.isEmpty ? "" : " by \(album.artist)"), \(trackCountText(album.items.count)), \(problems)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .help("\(album.title) — \(trackCountText(album.items.count)), \(problems)")
    }

    private var problems: String {
        issues == 0 ? "no problems" : "\(issues) \(issues == 1 ? "problem" : "problems")"
    }
}

struct HealthBadge: View {
    let issues: Int

    var body: some View {
        Group {
            if issues == 0 {
                Image(systemName: "checkmark")
            } else {
                Text("\(issues)")
            }
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(issues == 0 ? Color.green : Color.orange, in: Capsule())
    }
}

struct AlbumPage: View {
    let album: AlbumGroup
    @Environment(LibraryModel.self) private var model
    @State private var tint: Color = .clear

    var body: some View {
        let issues = model.health(for: album)
        let ids = album.itemIDs
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero(ids: ids)

                if !issues.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(issues) { issue in
                            HealthRow(issue: issue) { model.fix(issue, in: album) }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 10)
                }

                AlbumTrackList(album: album)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
            }
        }
        .task(id: "\(album.coverItem?.id.uuidString ?? "")-\(album.coverItem?.artworkRevision ?? 0)") {
            if let cover = album.coverItem, let color = await ArtworkCache.shared.tint(for: cover) {
                tint = Color(nsColor: color)
            } else {
                tint = .clear
            }
        }
    }

    /// Artwork beside the album fields when there's room, above them when there isn't. The page must be able
    /// to get narrow: if its minimum width plus the sidebar, shelf and inspector exceeds the window, AppKit
    /// loops on constraint updates and the app crashes.
    private func hero(ids: [UUID]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 22) {
                heroArtwork(ids)
                heroDetails(ids)
            }
            VStack(alignment: .leading, spacing: 16) {
                heroArtwork(ids)
                heroDetails(ids)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .background(
            LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0)], startPoint: .top, endPoint: .bottom)
        )
    }

    private func heroArtwork(_ ids: [UUID]) -> some View {
        ArtworkThumbnail(item: album.coverItem, size: 156, cornerRadius: 8)
            .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
            .dropDestination(for: URL.self) { urls, _ in
                if let image = LibraryModel.firstImage(in: urls) {
                    model.setArtwork(from: image, for: ids)
                } else {
                    model.openDropped(urls)
                }
                return !urls.isEmpty
            }
            .contextMenu { ArtworkMenuItems(model: model, ids: ids) }
    }

    private func heroDetails(_ ids: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kicker)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(album.title)
                .font(.system(size: 28, weight: .bold))
                .lineLimit(2)
                .textSelection(.enabled)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    albumField("Album", "album", ids)
                    albumField("Album artist", "album_artist", ids)
                }
                GridRow {
                    albumField("Year", "date", ids)
                    albumField("Genre", "genre", ids)
                }
                GridRow {
                    albumField("Label", "publisher", ids)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Discs").font(.caption).foregroundStyle(.secondary)
                        InspectorField(field: "disc.total", ids: ids, placeholder: "1")
                            .frame(width: 60)
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { heroButtons(ids) }
                VStack(alignment: .leading, spacing: 6) { heroButtons(ids) }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func heroButtons(_ ids: [UUID]) -> some View {
        Button("Match Release…") { model.activeSheet = .lookup(.musicBrainz, ids: ids) }
        Button("Find Artwork…") { model.findArtwork(for: ids) }
        Button("Rename Files…") {
            model.selection = Set(ids)
            model.activeSheet = .renameFromTags
        }
    }

    private func albumField(_ label: String, _ field: String, _ ids: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            InspectorField(field: field, ids: ids)
        }
    }

    private var kicker: String {
        var parts = ["Album", "\(album.items.count) \(album.items.count == 1 ? "track" : "tracks")"]
        if album.totalSeconds > 0 { parts.append(MediaTools.formatDuration(Double(album.totalSeconds))) }
        let formats = Set(album.items.map { $0.url.pathExtension.uppercased() })
        if formats.count == 1, let format = formats.first {
            let bitrates = Set(album.items.compactMap { $0.technical["bitrate"] }.filter { !$0.isEmpty })
            parts.append(bitrates.count == 1 ? "\(format) \(bitrates.first!)" : format)
        }
        if let art = album.coverItem?.technical["cover_info"] { parts.append("Artwork \(art)") }
        return parts.joined(separator: " · ")
    }
}

struct HealthRow: View {
    let issue: HealthIssue
    let fix: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(issue.message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            if let title = issue.fixTitle {
                Button(title, action: fix)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.3)))
    }
}

/// Per-track list on the album page: only fields that vary by track.
struct AlbumTrackList: View {
    let album: AlbumGroup
    @Environment(LibraryModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let albumArtist = album.artist
        let multiDisc = Set(album.items.map { $0.discNumber ?? 1 }).count > 1
        Table(album.items, selection: $model.selection) {
            TableColumn("") { item in StatusGlyph(item: item) }
                .width(14)
            TableColumn("#") { item in
                EditableCell(model: model, item: item, field: "track.number", numeric: true)
            }
            .width(min: 26, ideal: multiDisc ? 44 : 32, max: 60)
            TableColumn("Title") { item in
                EditableCell(model: model, item: item, field: "title", fallback: item.url.deletingPathExtension().lastPathComponent)
            }
            .width(min: 100, ideal: 170)
            TableColumn("Track artist") { item in
                EditableCell(model: model, item: item, field: "artist")
                    .opacity((item.tags["artist"] ?? "") == albumArtist ? 0.45 : 1)
            }
            .width(min: 70, ideal: 110)
            TableColumn("Time") { item in
                Text(item.technical["duration"] ?? "")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 40, ideal: 50, max: 70)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .contextMenu(forSelectionType: UUID.self) { ids in
            FileContextMenu(model: model, ids: Array(ids))
        } primaryAction: { ids in
            // A double-click on the Time column has nothing to edit.
            guard ids.count == 1, let id = ids.first else { return }
            if NSApp.currentEvent?.type == .keyDown {
                model.editingCell = CellRef(id: id, field: "title")
            } else if let cell = model.hoveredCell, cell.id == id {
                model.editingCell = cell
            }
        }
        .onKeyPress(.space) {
            guard model.editingCell == nil else { return .ignored }
            model.toggleQuickLook()
            return .handled
        }
        .frame(height: CGFloat(max(album.items.count, 3)) * 24 + 32)
    }
}
