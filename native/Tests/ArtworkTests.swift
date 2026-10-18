import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Canned responses keyed by URL substring; records every request.
final class MockArtworkHTTP: ArtworkHTTP, @unchecked Sendable {
    var responses: [(match: String, body: String)] = []
    var sizes: [String: (Int, Int)] = [:]
    private(set) var requested: [URL] = []
    private let lock = NSLock()

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        lock.withLock { requested.append(url) }
        guard let hit = responses.first(where: { url.absoluteString.contains($0.match) }) else {
            throw ArtworkSearchError.http(host: url.host ?? "", status: 404)
        }
        return Data(hit.body.utf8)
    }

    func imageSize(_ url: URL) async -> (width: Int, height: Int)? {
        sizes.first { url.absoluteString.contains($0.key) }.map { ($0.value.0, $0.value.1) }
    }
}

private func syncAwait<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: T?
    Task.detached {
        result = await work()
        semaphore.signal()
    }
    semaphore.wait()
    return result!
}

private func makeImage(width: Int, height: Int, type: UTType, pattern: Int = 0) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.2, alpha: 1))
    if pattern == 0 {
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
    } else {
        context.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        context.fill(CGRect(x: width * 3 / 4, y: 0, width: width / 4, height: height))
    }
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return output as Data
}

func runArtworkTests() {
    // Query normalizer
    expect(cleanArtworkTitle("Blinding Lights (feat. Someone)"), "Blinding Lights", "strip feat in brackets")
    expect(cleanArtworkTitle("Song ft. Other Person"), "Song", "strip trailing ft.")
    expect(cleanArtworkTitle("Album [Explicit]"), "Album", "strip [Explicit]")
    expect(cleanArtworkTitle("Hit Song - Single"), "Hit Song", "strip - Single")
    expect(cleanArtworkTitle("Four Track - EP"), "Four Track", "strip - EP")
    expect(cleanArtworkTitle("Abbey Road (2019 Remaster)"), "Abbey Road", "strip remaster year")
    expect(cleanArtworkTitle("Let It Be - Remastered 2009"), "Let It Be", "strip dash remastered")
    expect(cleanArtworkTitle("Rumours (Super Deluxe Edition) [Explicit]"), "Rumours", "strip edition and explicit")
    expect(cleanArtworkTitle("With Teeth"), "With Teeth", "leading 'With' kept")
    expect(cleanArtworkTitle("(What's the Story) Morning Glory?"), "(What's the Story) Morning Glory?", "real brackets kept")
    expect(cleanArtworkTitle("[Explicit]"), "[Explicit]", "never empties a title")
    expect(cleanArtworkArtist("Drake feat. Rihanna"), "Drake", "artist feat removed")

    let albumQuery = ArtworkQuery.from(tags: [
        ["artist": "Beyoncé feat. Jay-Z", "album_artist": "Beyoncé", "album": "Dangerously in Love (Explicit)", "title": "Crazy in Love"],
        ["artist": "Beyoncé", "album_artist": "Beyoncé", "album": "Dangerously in Love (Explicit)", "title": "Naughty Girl"]
    ])
    expect(albumQuery.artist, "Beyoncé", "query uses album artist")
    expect(albumQuery.album, "Dangerously in Love", "query album cleaned")
    expectTrue(!albumQuery.isTrackSearch, "album query is not a track search")
    let single = ArtworkQuery.from(tags: [["artist": "Unknown Artist ft. Guest", "album": "", "title": "Demo 3 [Explicit]"]])
    expectTrue(single.isTrackSearch, "no album falls back to a track search")
    expect(single.artist, "Unknown Artist", "single artist cleaned")
    expect(single.title, "Demo 3", "single title cleaned")
    let various = ArtworkQuery.from(tags: [["artist": "Solo", "album_artist": "Various Artists", "album": "Hits", "title": "One"]])
    expect(various.artist, "Solo", "one track from a compilation searches by its own artist")

    // Match scorer
    expect(matchKey("The Beatles"), "beatles", "drop leading the")
    expect(matchKey("Simon & Garfunkel"), "simon and garfunkel", "ampersand")
    expect(matchKey("Sigur Rós – Ágætis byrjun!"), "sigur ros agaetis byrjun", "diacritics and punctuation")
    expect(matchKey("The The"), "the the", "band called The The keeps both words")
    expectTrue(nameSimilarity("AC/DC", "ACDC") > 0.9, "AC/DC ≈ ACDC")
    expectTrue(nameSimilarity("Beyonce", "Beyoncé") == 1, "diacritics equal")
    expectTrue(nameSimilarity("Sgt. Pepper's Lonely Hearts Club Band", "Sgt Peppers Lonely Hearts Club Band") > 0.85, "punctuation variants close")
    expectTrue(nameSimilarity("In Rainbows", "OK Computer") < 0.3, "different albums far apart")

    let base = URL(string: "https://example.com/a.jpg")!
    func candidate(_ source: ArtworkSourceKind, _ artist: String, _ album: String, size: Int?, path: String) -> ArtworkCandidate {
        let u = base.deletingLastPathComponent().appendingPathComponent(path)
        return ArtworkCandidate(source: source, artist: artist, album: album, thumbnailURL: u, fullURL: u, width: size, height: size)
    }
    let query = ArtworkQuery(artist: "Radiohead", album: "In Rainbows")
    let ranked = rankArtwork([
        candidate(.lastFM, "Radiohead", "In Rainbows", size: 300, path: "lastfm"),
        candidate(.iTunes, "Radiohead", "OK Computer", size: 3000, path: "okc"),
        candidate(.iTunes, "Radiohead", "In Rainbows", size: 3000, path: "itunes"),
        candidate(.deezer, "Radiohead", "In Rainbows (Disk 2)", size: 1000, path: "disk2"),
        candidate(.deezer, "Radio Head Tribute Band", "In Rainbows", size: 1000, path: "tribute")
    ], query: query)
    expect(ranked.first?.fullURL.lastPathComponent ?? "", "itunes", "exact, large, trusted match ranks first")
    expect(ranked.last?.fullURL.lastPathComponent ?? "", "okc", "wrong album ranks last")
    expectTrue(ranked.first?.isExactMatch == true, "exact match flagged")
    expectTrue((ranked.first { $0.fullURL.lastPathComponent == "tribute" }?.match ?? 1) < 0.8, "wrong artist is not high confidence")
    expectTrue(ranked.firstIndex { $0.fullURL.lastPathComponent == "lastfm" }! < ranked.firstIndex { $0.fullURL.lastPathComponent == "okc" }!,
               "small exact match beats large wrong album")

    // Auto-pick and duplicates
    var a = candidate(.iTunes, "Radiohead", "In Rainbows", size: 3000, path: "a")
    var b = candidate(.coverArtArchive, "Radiohead", "In Rainbows", size: 1200, path: "b")
    a.perceptualHash = 0xF0F0_F0F0_0F0F_0F0F
    b.perceptualHash = 0xF0F0_F0F0_0F0F_0F0E
    let pick = autoPickArtwork(rankArtwork([a, b], query: query), minimumSize: 1000)
    expect(pick?.fullURL.lastPathComponent ?? "none", "a", "same image from two sources still auto-picks")
    var c = b
    c.perceptualHash = 0x0F0F_0F0F_F0F0_F0F0
    expectTrue(autoPickArtwork(rankArtwork([a, c], query: query), minimumSize: 1000) == nil, "two different strong covers need review")
    expectTrue(autoPickArtwork(rankArtwork([b], query: query), minimumSize: 1400) == nil, "below minimum size isn't auto-picked")
    let collapsed = collapseVisualDuplicates(rankArtwork([b, a], query: query))
    expectTrue(collapsed.count == 1 && collapsed[0].shortSide == 3000, "duplicates collapse to the largest")

    // Last.fm original URL
    expect(LastFMArtworkProvider.originalURL(URL(string: "https://lastfm.freetls.fastly.net/i/u/300x300/abc123.png")!).absoluteString,
           "https://lastfm.freetls.fastly.net/i/u/abc123.png", "Last.fm size segment removed")

    // Images
    let png = makeImage(width: 640, height: 480, type: .png)
    let jpeg = makeImage(width: 1600, height: 1600, type: .jpeg)
    expectTrue(imagePixelSize(png).map { $0 == (640, 480) } ?? false, "PNG header size")
    expectTrue(imagePixelSize(jpeg).map { $0 == (1600, 1600) } ?? false, "JPEG header size")
    expectTrue(imagePixelSize(jpeg.prefix(8)) == nil, "truncated header gives nil")
    let resized = try? prepareArtworkJPEG(jpeg, maxSide: 1400, quality: 0.9)
    expectTrue(resized.flatMap(imagePixelSize).map { $0 == (1400, 1400) } ?? false, "resized to 1400")
    expectTrue((try? prepareArtworkJPEG(jpeg, maxSide: nil, quality: 0.9)) == jpeg, "unresized JPEG kept byte for byte")
    let converted = try? prepareArtworkJPEG(png, maxSide: 1400, quality: 0.9)
    expectTrue(converted?.starts(with: [0xFF, 0xD8]) == true, "PNG converted to JPEG")
    expectTrue(converted.flatMap(imagePixelSize).map { $0 == (640, 480) } ?? false, "small image never enlarged")
    let smallCopy = makeImage(width: 300, height: 300, type: .jpeg)
    let other = makeImage(width: 300, height: 300, type: .jpeg, pattern: 1)
    if let h1 = averageHash(jpeg), let h2 = averageHash(smallCopy), let h3 = averageHash(other) {
        expectTrue(hammingDistance(h1, h2) <= 6, "same picture at two sizes hashes alike")
        expectTrue(hammingDistance(h1, h3) > 10, "different picture hashes differently")
    } else {
        expectTrue(false, "average hash computed")
    }

    // Providers against canned responses
    let http = MockArtworkHTTP()
    http.responses = [
        ("itunes.apple.com/search", #"{"results":[{"artistName":"Radiohead","collectionName":"In Rainbows","artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/x/source/100x100bb.jpg"}]}"#),
        ("api.deezer.com/search/album", #"{"data":[{"title":"In Rainbows","artist":{"name":"Radiohead"},"cover_medium":"https://cdn.dz/250.jpg","cover_xl":"https://cdn.dz/1000.jpg"}]}"#),
        ("musicbrainz.org/ws/2/release-group", #"{"release-groups":[{"id":"rg1","score":100,"title":"In Rainbows","primary-type":"Album","artist-credit":[{"name":"Radiohead"}]},{"id":"rg2","score":40,"title":"Other"}]}"#),
        ("coverartarchive.org/release-group/rg1", #"{"images":[{"front":true,"image":"http://coverartarchive.org/release/r/1.jpg","thumbnails":{"500":"http://coverartarchive.org/release/r/1-500.jpg","1200":"http://coverartarchive.org/release/r/1-1200.jpg"}}]}"#),
        ("ws.audioscrobbler.com", ##"{"album":{"name":"In Rainbows","artist":"Radiohead","image":[{"#text":"https://lastfm.freetls.fastly.net/i/u/34s/x.png","size":"small"},{"#text":"https://lastfm.freetls.fastly.net/i/u/300x300/x.png","size":"extralarge"}]}}"##),
        ("api.discogs.com", #"{"results":[{"title":"Radiohead - In Rainbows","master_id":7,"cover_image":"https://i.discogs.com/a.jpeg","thumb":"https://i.discogs.com/t.jpeg","year":"2007","format":["CD"]},{"title":"Radiohead - In Rainbows","master_id":7,"cover_image":"https://i.discogs.com/b.jpeg"}]}"#)
    ]
    http.sizes = ["mzstatic": (3000, 3000), "coverartarchive": (1400, 1400), "lastfm": (600, 600), "discogs": (600, 600)]
    let providers = ArtworkSearch.providers(lastFMKey: "test-key", discogsToken: "test-token")
    expectTrue(providers.count == 5, "all five providers with keys")
    expectTrue(ArtworkSearch.providers(lastFMKey: nil, discogsToken: "").count == 3, "keyless providers only")
    let results = syncAwait { () -> [ArtworkSourceResult] in
        var all: [ArtworkSourceResult] = []
        for await result in ArtworkSearch.run(query, providers: providers, http: http) { all.append(result) }
        return all
    }
    expectTrue(results.count == 5 && results.allSatisfy { $0.error == nil }, "every provider answered")
    func found(_ kind: ArtworkSourceKind) -> [ArtworkCandidate] { results.first { $0.source == kind }?.candidates ?? [] }
    expect(found(.iTunes).first?.fullURL.absoluteString ?? "", "https://is1-ssl.mzstatic.com/image/thumb/x/source/3000x3000bb.jpg", "iTunes URL rewritten to 3000")
    expect(found(.deezer).first?.sizeText ?? "", "1000 × 1000", "Deezer size known")
    expectTrue(found(.coverArtArchive).count == 1, "low-score release groups skipped")
    expect(found(.coverArtArchive).first?.fullURL.scheme ?? "", "https", "CAA upgraded to https")
    expect(found(.lastFM).first?.fullURL.absoluteString ?? "", "https://lastfm.freetls.fastly.net/i/u/x.png", "Last.fm original image")
    expectTrue(found(.discogs).count == 1, "Discogs one result per master")
    expectTrue(http.requested.contains { $0.absoluteString.contains("api_key=test-key") }, "Last.fm key sent")
    let probed = syncAwait { await ArtworkSearch.probeSizes(results.flatMap(\.candidates), http: http) }
    expectTrue(probed.allSatisfy { $0.width != nil }, "sizes probed for every candidate")
    let ordered = rankArtwork(probed, query: query)
    expect(ordered.first?.source.rawValue ?? "", ArtworkSourceKind.iTunes.rawValue, "3000 px exact match first overall")

    let errorHTTP = MockArtworkHTTP()
    errorHTTP.responses = [("ws.audioscrobbler.com", #"{"error":10,"message":"Invalid API key"}"#)]
    let failed = syncAwait { () -> [ArtworkSourceResult] in
        var all: [ArtworkSourceResult] = []
        for await result in ArtworkSearch.run(query, providers: [LastFMArtworkProvider(apiKey: "bad")], http: errorHTTP) { all.append(result) }
        return all
    }
    expectTrue(failed.first?.error?.contains("Invalid API key") == true, "Last.fm error surfaced")

    // Low-res artwork health check
    var tags = Dictionary(uniqueKeysWithValues: commonFields.map { ($0, "") })
    tags["album"] = "LP"
    tags["track"] = "1/1"
    var lowRes = AudioItem(url: URL(fileURLWithPath: "/m/LP/1.mp3"), tags: tags, technical: ["cover_px": "500"], hasCover: true)
    let lowIssues = albumHealth(groupAlbums([lowRes]).first!, minimumArtworkSize: 1000)
    expectTrue(lowIssues.contains { if case .lowResArtwork(500) = $0.kind { return true } else { return false } }, "low-res artwork flagged")
    lowRes.technical["cover_px"] = "1400"
    expectTrue(!albumHealth(groupAlbums([lowRes]).first!, minimumArtworkSize: 1000).contains { if case .lowResArtwork = $0.kind { return true } else { return false } }, "large artwork not flagged")
}
