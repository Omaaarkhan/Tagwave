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
            Button {
                model.findArtwork(for: ids)
            } label: {
                if compact {
                    Image(systemName: "magnifyingglass")
                } else {
                    Text("Find…").fixedSize()
                }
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
    var count: Int
    var bytes: Int?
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
            groups[index].group.count += 1
        } else {
            groups.append((facts?.hash, key, CoverGroup(representative: item, count: 1, bytes: facts?.bytes)))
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
                guard let image = urls.first(where: { url in
                    LibraryModel.imageTypes.contains { UTType(filenameExtension: url.pathExtension)?.conforms(to: $0) ?? false }
                }) else { return false }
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
            } else if groups.count > 1 {
                fannedStack
                caption("\(groups.count) different covers" + (missing > 0 ? " · \(missing) \(missing == 1 ? "file has" : "files have") none" : ""))
                useForAll(count: items.count)
            } else if let front = withArt.first {
                cover(front)
                caption(coverCaption(front, bytes: groups.first?.bytes))
                if missing > 0 {
                    caption("\(missing) of \(items.count) files have no artwork")
                    useForAll(count: items.count)
                } else if items.count > 1 {
                    caption("Same cover on all \(items.count) files")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: withArt.map { "\($0.id)-\($0.artworkRevision)" }.joined()) {
            groups = await coverGroups(for: withArt)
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

    /// Up to three distinct covers, fanned out with the most common in front.
    private var fannedStack: some View {
        let shown = Array(groups.prefix(3))
        let angles: [Double] = [-7, 7, 0]
        let offsets: [CGFloat] = [-22, 22, 0]
        return ZStack {
            ForEach(Array(shown.enumerated().reversed()), id: \.element.id) { index, group in
                let slot = shown.count == 1 ? 2 : (index == 0 ? 2 : index - 1)
                ArtworkImage(item: group.representative, thumbnail: true, keepAspect: false)
                    .aspectRatio(1, contentMode: .fill)
                    .frame(width: 150, height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                    .rotationEffect(.degrees(angles[slot]))
                    .offset(x: offsets[slot])
            }
        }
        .frame(height: 175)
        .frame(maxWidth: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(targeted ? Color.accentColor : .clear, lineWidth: 3)
        }
        .focusable()
        .artworkDropTarget(ids: ids, targeted: $targeted)
        .contextMenu { ArtworkMenuItems(model: model, ids: ids) }
        .accessibilityElement()
        .accessibilityLabel("\(groups.count) different covers")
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

    private func useForAll(count: Int) -> some View {
        Button {
            guard let front = groups.first?.representative ?? model.items(ids).first(where: \.hasCover) else { return }
            model.copyArtwork(from: front.id, to: ids, actionName: "Use Cover for All")
        } label: {
            Text("Use This Cover for All \(count)")
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .help("Write the front cover into every selected file. You can undo this.")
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
