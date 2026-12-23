import Foundation

/// Bugs that were found and fixed, kept from coming back.
func runRegressionTests() {
    // Letters that become two when capitalised used to crash.
    expect(smartTitleCase("ßeta test"), "Sseta Test", "title case with a letter that grows")
    expectTrue(!smartTitleCase("ﬁre walk with me").isEmpty, "title case with a ligature")

    // Tag values containing the pattern language's own punctuation.
    let tags = ["artist": "Tyler, The Creator", "title": "don't stop (live), y'all", "album": ""]
    expect(renderFormat("$upper(%artist%)", tags: tags), "TYLER, THE CREATOR", "comma in a function argument")
    expect(renderFormat("$title($lower(%artist%))", tags: tags), "Tyler, the Creator", "nested functions")
    expect(renderFormat("$title(%title%)", tags: tags), "Don't Stop (Live), Y'all", "brackets and quotes in a function argument")
    expect(renderFormat("$if(%album%,%album%,No album)", tags: tags), "No album", "empty values are still empty")
    expect(renderFormat("$left(%artist%,5) - %title%", tags: tags), "Tyler - don't stop (live), y'all", "functions beside plain fields")

    // A date in the track number used to freeze the app.
    let items = ["1", "20240115"].enumerated().map { index, track in
        AudioItem(url: URL(fileURLWithPath: "/Show/\(index).mp3"), tags: ["track": track, "album": "Show", "title": "T"], technical: [:], hasCover: true)
    }
    let started = Date()
    _ = groupAlbums(items).map { albumHealth($0) }
    expectTrue(Date().timeIntervalSince(started) < 0.5, "huge track numbers are quick to check")

    // An extra track on the release shifts every number. Titles win over numbers.
    let titles = ["Alpha", "Beta", "Gamma"]
    var files: [AudioItem] = []
    for (index, title) in titles.enumerated() {
        files.append(AudioItem(url: URL(fileURLWithPath: "/a/\(index).mp3"), tags: ["track": String(index + 1), "title": title], technical: [:], hasCover: false))
    }
    var tracks: [ReleaseTrack] = []
    for (index, title) in (["Intro"] + titles).enumerated() {
        tracks.append(ReleaseTrack(disc: 1, number: index + 1, title: title, artist: "", seconds: nil))
    }
    expectTrue(matchFilesToTracks(files: files, tracks: tracks).map(\.trackIndex) == [1, 2, 3], "titles win over shifted track numbers")

    // ffmpeg 9 and older versions name ID3 comments differently.
    expect(fieldName(forTag: "comment-eng"), "comment", "comment with a language")
    expect(fieldName(forTag: "comment-iTunNORM-eng"), fieldName(forTag: "iTunNORM"), "named comment with a language")
    expect(fieldName(forTag: "comment-iTunNORM"), fieldName(forTag: "iTunNORM"), "named comment without a language")
    expect(fieldName(forTag: "comment-Well-known-eng"), "well_known", "comment name with a hyphen")
    expect(fieldName(forTag: "comment"), "comment", "plain comment")

    runPlaylistTests()
}

private func runPlaylistTests() {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tagwave-playlists-\(UUID().uuidString)")
    let sub = folder.appendingPathComponent("My Music")
    try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let song = sub.appendingPathComponent("A Song.mp3")
    try! Data().write(to: song)

    let entries = [
        "relative path": "My Music/A Song.mp3",
        "absolute path": song.path,
        "file link": song.absoluteString,
        "percent encoding": "My%20Music/A%20Song.mp3",
        "Windows separators": "My Music\\A Song.mp3"
    ]
    for (label, line) in entries {
        for encoding in [String.Encoding.utf8, .utf16] {
            let playlist = folder.appendingPathComponent("list.m3u")
            try! "#EXTM3U\r\n\(line)\r\n".data(using: encoding)!.write(to: playlist)
            expectTrue(readPlaylist(playlist).map(\.path) == [song.standardizedFileURL.path], "playlist with \(label)")
        }
    }
    let streams = folder.appendingPathComponent("streams.m3u")
    try! "http://example.com/radio.mp3\nC:\\Music\\a.mp3\n".write(to: streams, atomically: true, encoding: .utf8)
    expectTrue(readPlaylist(streams).isEmpty, "streams and Windows drives are left out")
}
