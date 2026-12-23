import Foundation

// Minimal test runner for the Core sources (no Xcode/XCTest needed).
// Run with scripts/test_native.sh.

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0

func expect(_ actual: String, _ expected: String, _ label: String, line: Int = #line) {
    checks += 1
    if actual != expected {
        failures += 1
        print("FAIL [\(label)] line \(line): got \"\(actual)\", expected \"\(expected)\"")
    }
}

func expectTrue(_ condition: Bool, _ label: String, line: Int = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL [\(label)] line \(line)")
    }
}

@main
struct CoreTests {
    static func main() {
        // Title case
        expect(smartTitleCase("back in black by ac/dc"), "Back in Black by Ac/Dc", "lowercase slashed word is capitalised per part")
        expect(smartTitleCase("highway to hell AC/DC"), "Highway to Hell AC/DC", "all-caps word kept")
        expect(smartTitleCase("live and let die - paul mccartney"), "Live and Let Die - Paul McCartney", "Mc prefix")
        expect(smartTitleCase("Paul McCartney"), "Paul McCartney", "existing mixed case kept")
        expect(smartTitleCase("old macdonald had a farm"), "Old MacDonald Had a Farm", "listed Mac name")
        expect(smartTitleCase("the machine"), "The Machine", "Mac rule not applied to machine")
        expect(smartTitleCase("song (feat. jay-z)"), "Song (feat. Jay-Z)", "feat. lowercase, hyphen parts")
        expect(smartTitleCase("SONG FT. SOMEONE"), "SONG FT. SOMEONE", "all caps words untouched")
        expect(smartTitleCase("song ft someone"), "Song ft. Someone", "ft normalised")
        expect(smartTitleCase("the end of the world"), "The End of the World", "small words")
        expect(smartTitleCase("what it is to burn"), "What It Is to Burn", "small word in middle")
        expect(smartTitleCase("a day in the life"), "A Day in the Life", "small word first")
        expect(smartTitleCase("rocky ii: the return of"), "Rocky II: The Return Of", "roman numeral, after colon, last word")
        expect(smartTitleCase("don't stop me now"), "Don't Stop Me Now", "apostrophe in word")
        expect(smartTitleCase("o'neil's song"), "O'Neil's Song", "O' prefix")
        expect(smartTitleCase("the 2nd time"), "The 2nd Time", "ordinal")
        expect(smartTitleCase("iPhone in   the rain"), "iPhone in   the Rain", "spacing preserved and iPhone kept")
        expect(smartTitleCase(""), "", "empty")

        // Formatting
        let tags = ["artist": "Miles Davis", "album": "kind of blue", "track": "7/9", "title": "So What"]
        expect(renderFormat("%artist%/$title(%album%)/$num(%track%,3)", tags: tags), "Miles Davis/Kind of Blue/007", "render format")
        expect(renderFormat("%track% of %tracktotal%", tags: tags), "7 of 9", "track totals")
        let item = AudioItem(url: URL(fileURLWithPath: "/tmp/source.mp3"), tags: ["artist": "AC/DC", "album": "A:B", "track": "1", "title": "T/1"], technical: [:], hasCover: false)
        let plan = renamePlan(item: item, format: "%artist%/%album%/$num(%track%,2) - %title%")
        expect(plan.destination.path, "/tmp/AC_DC/A_B/01 - T_1.mp3", "rename sanitises parts")
        expectTrue(plan.replacedInvalidCharacters, "rename flags invalid characters")
        let parsed = tagsFromFilename(stem: "Miles Davis - Kind of Blue - 01 - So What", pattern: "%artist% - %album% - %track% - %title%")
        expect(parsed["artist"] ?? "", "Miles Davis", "filename artist")
        expect(parsed["title"] ?? "", "So What", "filename title")
        expectTrue(tagsFromFilename(stem: "nomatch", pattern: "%artist% - %title%").isEmpty, "non-matching filename")
        expect(safeFilename("  a:b?  "), "a_b_", "safe filename")
        expect(joinNumberPair(number: "3", total: "12"), "3/12", "join pair")
        expect(splitNumberPair("3/12").total, "12", "split pair")
        expectTrue(FieldValue.combine(["a", "a"]) == .value("a"), "combine same")
        expectTrue(FieldValue.combine(["a", "b"]) == .mixed, "combine mixed")
        expectTrue(FieldValue.combine([String]()) == .value(""), "combine empty")

        // Album grouping and health
        func track(_ n: String, album: String = "LP", albumArtist: String = "Band", folder: String = "/m/Band/LP", cover: Bool = true) -> AudioItem {
            var tags = Dictionary(uniqueKeysWithValues: commonFields.map { ($0, "") })
            tags["album"] = album
            tags["album_artist"] = albumArtist
            tags["artist"] = "Band"
            tags["track"] = n
            return AudioItem(url: URL(fileURLWithPath: "\(folder)/\(n.replacingOccurrences(of: "/", with: "-")).mp3"), tags: tags, technical: [:], hasCover: cover)
        }
        let groups = groupAlbums([track("1/3"), track("2/3", albumArtist: "Band & Co"), track("3/3", cover: false), track("1", album: "Other", folder: "/m/Band/Other")])
        expectTrue(groups.count == 2, "two albums")
        let lp = groups.first { $0.title == "LP" }
        expectTrue(lp?.itemIDs.count == 3, "LP has three tracks despite differing album artist")
        let issues = lp.map { albumHealth($0) } ?? []
        expectTrue(issues.contains { if case .inconsistentField(let f, let v, _) = $0.kind { return f == "album_artist" && v == "Band" } else { return false } }, "inconsistent album artist suggests majority")
        expectTrue(issues.contains { if case .missingArtwork = $0.kind { return true } else { return false } }, "missing artwork found")
        let gapGroup = groupAlbums([track("1"), track("2"), track("4")]).first!
        expectTrue(albumHealth(gapGroup).contains { if case .trackNumbering = $0.kind { return true } else { return false } }, "track gap found")
        let noTotals = groupAlbums([track("1"), track("2"), track("3")]).first!
        expectTrue(albumHealth(noTotals).contains { if case .missingTotals = $0.kind { return true } else { return false } }, "missing totals found")

        runArtworkTests()
        runRegressionTests()
        runRoundTripTests()

        print("\(checks - failures)/\(checks) checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
