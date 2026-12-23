import SwiftUI
import UniformTypeIdentifiers

// MARK: Sections

enum InspectorSectionID: String, CaseIterable {
    case artwork, tags, file

    var title: String { rawValue.capitalized }
    var storageKey: String { "inspector.\(rawValue)Expanded" }
}

/// A collapsible inspector section: hairline separator, uppercase secondary header with a disclosure
/// chevron, optional header accessories, and a one-line summary shown while collapsed.
struct InspectorSection<Accessory: View, Collapsed: View, Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var collapsed: Collapsed
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button(action: toggle) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)
                        Text(title.uppercased())
                            .font(.caption.weight(.semibold))
                            .tracking(0.5)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .accessibilityAddTraits(.isHeader)
                .help(isExpanded ? "Collapse \(title)" : "Expand \(title)")
                accessory
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)

            Group {
                if isExpanded {
                    content
                } else {
                    collapsed
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            isExpanded.toggle()
        }
    }
}

/// View ▸ Inspector Sections toggles, mirroring the section headers in the menu bar.
struct InspectorSectionToggles: View {
    @AppStorage(InspectorSectionID.artwork.storageKey) private var artwork = true
    @AppStorage(InspectorSectionID.tags.storageKey) private var tags = true
    @AppStorage(InspectorSectionID.file.storageKey) private var file = false

    var body: some View {
        Toggle("Artwork", isOn: $artwork)
        Toggle("Tags", isOn: $tags)
        Toggle("File Info", isOn: $file)
    }
}

// MARK: Artwork section

/// Header buttons for the Artwork section: "Find…" and a ⋯ menu, icon-only while collapsed.
struct ArtworkHeaderActions: View {
    let ids: [UUID]
    let compact: Bool
    @Environment(LibraryModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            // Icon-only so it never truncates in a narrow inspector; the tooltip and VoiceOver carry the name.
            Button {
                model.findArtwork(for: ids)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Find artwork online (⇧⌘A)")
            .accessibilityLabel("Find Artwork Online")

            ArtworkActionsMenu(ids: ids)
        }
        .controlSize(.small)
    }
}

/// The ⋯ menu: everything you can do with the selection's artwork.
struct ArtworkActionsMenu: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @AppStorage("artworkKeepAspect") private var keepAspect = true

    var body: some View {
        let hasArtwork = model.items(ids).contains(where: \.hasCover)
        Menu {
            Button("Find Artwork Online…") { model.findArtwork(for: ids) }
            Button("Choose File…") { model.chooseArtwork(for: ids) }
            Button("Paste") { model.pasteArtwork(ids) }
                .disabled(!model.pasteboardHasImage)
            Divider()
            Button("Copy") { model.copyArtworkToPasteboard(ids.first { model.item($0)?.hasCover == true }) }
                .disabled(!hasArtwork)
            Button("Export…") { model.saveArtwork(ids) }
                .disabled(!hasArtwork)
            Button("Resize or Convert…") {
                model.selection = Set(ids)
                model.activeSheet = .adjustArtwork
            }
            .disabled(!hasArtwork)
            Button("Remove", role: .destructive) { model.removeArtwork(ids) }
                .disabled(!hasArtwork)
            Divider()
            Toggle("Keep Aspect Ratio", isOn: $keepAspect)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More artwork actions")
        .accessibilityLabel("Artwork Actions")
    }
}

/// Distinct covers in a selection, grouped by a perceptual hash so re-encoded copies count as one.
struct CoverGroup: Identifiable {
    var representative: AudioItem
    var ids: [UUID]
    var bytes: Int?
    var count: Int { ids.count }
    var id: UUID { representative.id }
}

@MainActor
func coverGroups(for items: [AudioItem]) async -> [CoverGroup] {
    var groups: [(hash: UInt64?, key: String, group: CoverGroup)] = []
    for item in items.filter(\.hasCover).prefix(60) {
        let facts = await ArtworkCache.shared.coverFacts(for: item)
        let key = (item.technical["cover_info"] ?? "") + "-\(facts?.bytes ?? 0)"
        if let index = groups.firstIndex(where: { existing in
            if let a = facts?.hash, let b = existing.hash { return hammingDistance(a, b) <= 5 }
            return existing.key == key
        }) {
            groups[index].group.ids.append(item.id)
        } else {
            groups.append((facts?.hash, key, CoverGroup(representative: item, ids: [item.id], bytes: facts?.bytes)))
        }
    }
    return groups.map(\.group).sorted { $0.count > $1.count }
}

/// Accepts dropped image files, and pasted images while focused.
private struct ArtworkDropTarget: ViewModifier {
    let ids: [UUID]
    @Binding var targeted: Bool
    @Environment(LibraryModel.self) private var model

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                guard let image = LibraryModel.firstImage(in: urls) else { return false }
                model.setArtwork(from: image, for: ids)
                return true
            } isTargeted: { targeted = $0 }
            .onPasteCommand(of: [.image, .png, .jpeg, .tiff]) { _ in model.pasteArtwork(ids) }
    }
}

extension View {
    fileprivate func artworkDropTarget(ids: [UUID], targeted: Binding<Bool>) -> some View {
        modifier(ArtworkDropTarget(ids: ids, targeted: targeted))
    }
}

private func byteText(_ bytes: Int?) -> String? {
    bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
}

/// Expanded Artwork section: one cover, a fanned stack for mixed covers, or a drop strip when there's none.
struct ArtworkInspector: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @AppStorage("artworkKeepAspect") private var keepAspect = true
    @State private var groups: [CoverGroup] = []
    @State private var targeted = false

    var body: some View {
        let items = model.items(ids)
        let withArt = items.filter(\.hasCover)
        let missing = items.count - withArt.count
        VStack(spacing: 8) {
            if withArt.isEmpty {
                emptyState(count: items.count)
            } else if !groups.isEmpty && (groups.count > 1 || (missing > 0 && items.count > 1)) {
                CoverBrowser(ids: ids, groups: groups, missingIDs: items.filter { !$0.hasCover }.map(\.id))
            } else if let front = withArt.first {
                cover(front)
                caption(coverCaption(front, bytes: groups.first?.bytes))
                SpotifySizeWarning(item: front)
                if items.count > 1 && groups.count == 1 && groups[0].count == items.count {
                    caption("Same cover on all \(items.count) files")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: withArt.map { "\($0.id)-\($0.artworkRevision)" }.joined()) {
            // Don't keep offering the previous selection's covers while this one's are read.
            groups = []
            let found = await coverGroups(for: withArt)
            if !Task.isCancelled { groups = found }
        }
    }

    private func cover(_ item: AudioItem) -> some View {
        ArtworkImage(item: item, thumbnail: false, keepAspect: keepAspect)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 240)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(targeted ? Color.accentColor : .clear, lineWidth: 3)
            }
            .frame(maxWidth: .infinity)
            .focusable()
            .artworkDropTarget(ids: ids, targeted: $targeted)
            .contextMenu {
                ArtworkMenuItems(model: model, ids: ids)
                Divider()
                Toggle("Keep Aspect Ratio", isOn: $keepAspect)
            }
            .accessibilityElement()
            .accessibilityLabel("Artwork, \(item.technical["cover_info"] ?? "")")
            .accessibilityHint("Drop or paste an image to replace it")
    }

    private func emptyState(count: Int) -> some View {
        VStack(spacing: 8) {
            VStack(spacing: 4) {
                Image(systemName: "photo.badge.plus")
                    .font(.title2)
                Text("Drop an image here")
                    .font(.callout)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 90)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.5),
                                  style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: targeted ? [] : [5, 4]))
            }
            .contentShape(Rectangle())
            .focusable()
            .artworkDropTarget(ids: ids, targeted: $targeted)
            .contextMenu { ArtworkMenuItems(model: model, ids: ids) }
            .accessibilityElement()
            .accessibilityLabel("No artwork")
            .accessibilityHint("Drop or paste an image to add artwork")

            Button {
                model.findArtwork(for: ids)
            } label: {
                Label("Find Artwork…", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .help("Search online for high-resolution artwork (⇧⌘A)")

            Button("Choose File…") { model.chooseArtwork(for: ids) }
                .buttonStyle(.link)
                .font(.callout)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }
}

/// Browses the distinct covers in a multi-selection: a large cover with previous/next buttons and ←/→ keys,
/// "Cover 1 of 3 · used by 5 files", a strip of thumbnails (plus "No artwork" when some files have none),
/// and a button that applies the shown cover to every selected file.
struct CoverBrowser: View {
    let ids: [UUID]
    let groups: [CoverGroup]
    let missingIDs: [UUID]
    @Environment(LibraryModel.self) private var model
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("artworkKeepAspect") private var keepAspect = true
    @State private var index = 0
    @State private var hovering = false
    @State private var targeted = false
    @FocusState private var focused: Bool

    /// Distinct covers, then a "No artwork" entry when some files have none.
    private var count: Int { groups.count + (missingIDs.isEmpty ? 0 : 1) }
    private var shownGroup: CoverGroup? { index < groups.count ? groups[index] : nil }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if let group = shownGroup {
                    ArtworkImage(item: group.representative, thumbnail: false, keepAspect: keepAspect)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.quaternary.opacity(0.6))
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            VStack(spacing: 4) {
                                Image(systemName: "photo").font(.title2)
                                Text("No artwork").font(.callout)
                            }
                            .foregroundStyle(.secondary)
                        }
                }
                if count > 1 && (hovering || focused || voiceOver) {
                    HStack {
                        stepButton(-1)
                        Spacer()
                        stepButton(1)
                    }
                    .padding(6)
                }
            }
            .frame(maxWidth: 240)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(targeted ? Color.accentColor : .clear, lineWidth: 3)
            }
            .frame(maxWidth: .infinity)
            .onHover { hovering = $0 }
            .focusable()
            .focused($focused)
            .onKeyPress(.leftArrow) { step(-1); return .handled }
            .onKeyPress(.rightArrow) { step(1); return .handled }
            .artworkDropTarget(ids: ids, targeted: $targeted)
            .contextMenu {
                ArtworkMenuItems(model: model, ids: ids)
                Divider()
                Toggle("Keep Aspect Ratio", isOn: $keepAspect)
            }
            .accessibilityElement()
            .accessibilityLabel(positionText)
            .accessibilityHint("Use the arrow keys or the adjustable action to see the other covers")
            .accessibilityAdjustableAction { direction in
                step(direction == .increment ? 1 : -1)
            }

            Text(positionText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)

            if let group = shownGroup {
                SpotifySizeWarning(item: group.representative)
            }

            thumbnailStrip

            Button(action: applyShown) {
                Text(applyTitle)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            .help(shownGroup == nil
                  ? "Remove the artwork from every selected file. You can undo this."
                  : "Write the shown cover into every selected file. You can undo this.")
        }
        .onChange(of: groups.map(\.id)) { _, _ in index = min(index, max(count - 1, 0)); publish() }
        .onAppear(perform: publish)
        .onDisappear { model.shownCoverSourceID = nil }
    }

    private var positionText: String {
        if let group = shownGroup {
            let size = group.representative.technical["cover_info"].map { " · \($0)" } ?? ""
            // Only so many files are compared. See `coverGroups`.
            let compared = groups.reduce(0) { $0 + $1.count }
            let isPartial = compared < ids.count - missingIDs.count
            let usage = isPartial ? "\(group.count) of the first \(fileCount(compared))" : fileCount(group.count)
            return "Cover \(index + 1) of \(groups.count) · used by \(usage)\(size)"
        }
        return "No artwork · \(missingIDs.count) \(missingIDs.count == 1 ? "file" : "files")"
    }

    private var applyTitle: String {
        shownGroup == nil ? "Remove Artwork from All \(ids.count)" : "Use This Cover for All \(ids.count)"
    }

    private var thumbnailStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { offset, group in
                        thumbnailButton(offset, label: "Cover \(offset + 1), used by \(group.count) \(group.count == 1 ? "file" : "files")") {
                            ArtworkThumbnail(item: group.representative, size: 36, cornerRadius: 4)
                        }
                    }
                    if !missingIDs.isEmpty {
                        thumbnailButton(groups.count, label: "No artwork, \(missingIDs.count) \(missingIDs.count == 1 ? "file" : "files")") {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                .frame(width: 36, height: 36)
                                .overlay { Image(systemName: "photo").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                .padding(4)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: index) { _, newIndex in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(newIndex, anchor: .center) }
            }
        }
    }

    private func thumbnailButton(_ offset: Int, label: String, @ViewBuilder content: () -> some View) -> some View {
        Button {
            select(offset)
        } label: {
            content()
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(offset == index ? Color.accentColor : .clear, lineWidth: 2)
                        .padding(-3)
                }
        }
        .buttonStyle(.plain)
        .id(offset)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(offset == index ? [.isSelected] : [])
    }

    private func stepButton(_ delta: Int) -> some View {
        Button { step(delta) } label: {
            Image(systemName: delta < 0 ? "chevron.left.circle.fill" : "chevron.right.circle.fill")
                .font(.title2)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.45))
        }
        .buttonStyle(.plain)
        .help(delta < 0 ? "Previous cover (←)" : "Next cover (→)")
        .accessibilityLabel(delta < 0 ? "Previous cover" : "Next cover")
    }

    private func step(_ delta: Int) {
        guard count > 1 else { return }
        select((index + delta + count) % count)
    }

    private func select(_ newIndex: Int) {
        index = newIndex
        publish()
    }

    private func publish() {
        model.shownCoverSourceID = shownGroup?.representative.id
    }

    private func applyShown() {
        if let group = shownGroup {
            model.copyArtwork(from: group.representative.id, to: ids, actionName: "Use Cover for All")
        } else {
            model.removeArtwork(ids)
        }
    }
}

/// "Below Spotify's 640 px minimum", shown under artwork that's too small for Spotify.
struct SpotifySizeWarning: View {
    let item: AudioItem

    var body: some View {
        if let side = item.coverPixels, side < SpotifyArtwork.minimumSide {
            Label("Below Spotify's \(SpotifyArtwork.minimumSide) px minimum", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .help("Spotify accepts artwork from \(SpotifyArtwork.minimumSide) to 10000 px per side. Use Find Artwork to look for a larger version.")
        }
    }
}

/// "1400 × 1400 JPEG · 412 KB"
func coverCaption(_ item: AudioItem, bytes: Int?) -> String {
    [item.technical["cover_info"], byteText(bytes)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
}

/// Collapsed Artwork section: one row with a small cover and its size.
struct ArtworkStrip: View {
    let ids: [UUID]
    @Environment(LibraryModel.self) private var model
    @State private var targeted = false
    @State private var bytes: Int?

    var body: some View {
        let items = model.items(ids)
        let front = items.first(where: \.hasCover)
        HStack(spacing: 10) {
            ArtworkThumbnail(item: front, size: 40, cornerRadius: 5)
            VStack(alignment: .leading, spacing: 1) {
                Text(front == nil ? "No artwork" : "Front cover")
                    .font(.callout)
                Text(detail(items: items, front: front))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(targeted ? Color.accentColor : .clear, lineWidth: 2)
        }
        .contentShape(Rectangle())
        .focusable()
        .artworkDropTarget(ids: ids, targeted: $targeted)
        .contextMenu { ArtworkMenuItems(model: model, ids: ids) }
        .accessibilityElement(children: .combine)
        .task(id: front.map { "\($0.id)-\($0.artworkRevision)" }) {
            bytes = nil
            if let front { bytes = await ArtworkCache.shared.coverFacts(for: front)?.bytes }
        }
    }

    private func detail(items: [AudioItem], front: AudioItem?) -> String {
        guard let front else { return "Drop or paste an image" }
        let missing = items.filter { !$0.hasCover }.count
        var text = coverCaption(front, bytes: bytes)
        if items.count > 1 && missing > 0 { text += " · \(missing) without" }
        return text.isEmpty ? "Embedded" : text
    }
}
