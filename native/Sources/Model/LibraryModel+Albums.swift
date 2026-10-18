import Foundation

extension LibraryModel {
    /// One-click fixes for album health issues. Tag fixes are undoable; artwork fixes write files.
    func fix(_ issue: HealthIssue, in album: AlbumGroup) {
        switch issue.kind {
        case .inconsistentField(let field, let suggested, _):
            mutateTags("Use \"\(suggested)\" for \(displayName(field))", ids: album.itemIDs) { tags, _ in
                tags[field] = suggested
            }
        case .missingAlbumArtist(let suggested):
            mutateTags("Set Album Artist", ids: album.itemIDs) { tags, _ in
                tags["album_artist"] = suggested
            }
        case .missingArtwork(let sourceID, _):
            let missing = album.items.filter { !$0.hasCover }.map(\.id)
            if let sourceID {
                confirmation = PendingConfirmation(
                    title: "Copy artwork to \(missing.count) \(missing.count == 1 ? "track" : "tracks")?",
                    message: "The artwork from \(item(sourceID)?.url.lastPathComponent ?? "another track") is written into the files now.",
                    actionTitle: "Copy Artwork", isDestructive: false
                ) { [weak self] in self?.copyArtwork(from: sourceID, to: missing) }
            } else {
                findArtwork(for: album.itemIDs)
            }
        case .lowResArtwork:
            findArtwork(for: album.itemIDs)
        case .trackNumbering:
            numberByFilename(album)
        case .missingTotals:
            addTotals(album)
        case .unreadable:
            break
        }
    }

    /// Numbers each disc's tracks 1…n in filename order and sets totals.
    func numberByFilename(_ album: AlbumGroup) {
        let byDisc = Dictionary(grouping: album.items) { $0.discNumber ?? 1 }
        let discCount = byDisc.count
        var plan: [UUID: (track: String, disc: String?)] = [:]
        for (disc, tracks) in byDisc {
            let ordered = tracks.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
            for (offset, item) in ordered.enumerated() {
                plan[item.id] = (joinNumberPair(number: String(offset + 1), total: String(ordered.count)),
                                 discCount > 1 ? joinNumberPair(number: String(disc), total: String(discCount)) : nil)
            }
        }
        mutateTags("Number by Filename", ids: plan.keys) { tags, item in
            guard let entry = plan[item.id] else { return }
            tags["track"] = entry.track
            if let disc = entry.disc { tags["disc"] = disc }
        }
    }

    func addTotals(_ album: AlbumGroup) {
        let byDisc = Dictionary(grouping: album.items) { $0.discNumber ?? 1 }
        mutateTags("Add Track Totals", ids: album.itemIDs) { tags, item in
            let count = byDisc[item.discNumber ?? 1]?.count ?? 0
            let pair = splitNumberPair(tags["track"] ?? "")
            guard !pair.number.isEmpty else { return }
            tags["track"] = joinNumberPair(number: pair.number, total: String(count))
            if byDisc.count > 1 {
                let disc = splitNumberPair(tags["disc"] ?? "")
                if !disc.number.isEmpty { tags["disc"] = joinNumberPair(number: disc.number, total: String(byDisc.count)) }
            }
        }
    }

    /// Opens the album in the Albums view.
    func showAlbum(containing id: UUID) {
        guard let album = albums.first(where: { $0.itemIDs.contains(id) }) else { return }
        viewMode = .albums
        selectedAlbumID = album.id
    }
}
