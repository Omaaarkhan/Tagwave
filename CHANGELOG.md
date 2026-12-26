# Changelog

All notable changes to Tagwave are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.1.0] - 2026-12-26

### Fixed

- Crash when searching, filtering or sorting the file list, or removing files from it.
- Saving no longer loses data that ffmpeg can't write: tags and artwork in AIFF files, BPM, sort fields and custom fields in M4A, extra fields in WAV, and ID3 frames Tagwave doesn't show, such as ratings, lyrics and extra pictures. Only the fields you changed are written, and each file is read back before it replaces the original.
- Edits to Ogg and Opus files are saved. Before, they were dropped without a message.
- Text you're still typing in a cell or the inspector is kept when you save, quit, search or select another file.
- Undo while an inspector field has focus is no longer reversed when you leave the field.
- Saving, artwork changes, renames and undo wait for each other, so quick actions in a row can't overwrite one another.
- Quitting offers Save, Don't Save and Cancel when there are unsaved changes, and waits for files being written.
- Release lookup adds artwork only to files that have none, unless all of them already have some, and uses a 1200 px image instead of 500 px.
- Release lookup matches tracks by title before number, so an extra intro track no longer shifts every title. Slow answers can't replace newer results.
- Format strings handle commas, quotes and brackets in tag values.
- Playlists with file links, percent-encoded names, backslashes or UTF-16 text open correctly.
- A playlist that lists a file twice no longer opens it twice.
- Crash when changing the case of some ligatures, and a freeze on albums with a date in the track number.
- Number Tracks no longer writes disc numbers such as 2/1.
- The Discogs token is sent only to Discogs. A Keychain permission prompt no longer freezes the window.
- Case-only renames work, saved artwork never overwrites an existing file, and undoing a rename removes the folders it created.
- Conversions keep tags, unsaved edits, artwork and 24-bit audio.
- ffmpeg 9: comments in MP3 and AIFF files show up again.
- Saving Ogg files no longer adds a few milliseconds of silence at the end.

### Added

- Edit ▸ Find (⌘F) and File ▸ Close Window (⌘W).
- "No results" screens with a button to clear the search, in both Files and Albums.
- Artwork type and description changes can be undone.
- A warning before removing files with unsaved changes from the list.
- A message naming any fields a format couldn't store.

### Changed

- Smart filters in Albums view show whole albums, so health checks don't report hidden tracks as missing.
- Patterns typed in a tool sheet become the default only when you use them, and size filters in Find Artwork no longer change Settings.
- DSF and Musepack files are read-only, because ffmpeg can't write them.

## [1.0.0] - 2026-10-22

The first public release: a native SwiftUI rewrite of the earlier TagForge prototype.

### Added

- Files view: a sortable, customizable table with in-place editing, search, and sidebar smart filters (Unsaved Changes, Missing Artwork, No Track Number, Couldn't Read).
- Inspector: one scrolling panel with collapsible Artwork, Tags and File sections. Multi-selection shows "Multiple values", and you can browse differing covers and apply one to every file.
- Albums view: tracks grouped into albums, with health checks and one-click fixes.
- Tag tools with live previews: Rename from Tags, Tags from Filename, Copy Between Fields, Number Tracks, Replace (text or regular expression), and Change Case with smart title case.
- Online lookups: MusicBrainz and Discogs release matching with a field-by-field preview.
- Find Artwork: ranked high-resolution cover search across Apple Music, Deezer, the Cover Art Archive, Last.fm and Discogs, plus a batch mode for every album missing artwork.
- A shared Spotify artwork profile for everything Tagwave embeds: square, sRGB, baseline JPEG, 1400 px by default, never enlarged, with a warning under 640 px.
- Undo for every tag and artwork change until you save.
- Audio conversion to MP3, WAV, M4A, FLAC, AIFF, Ogg and Opus copies.
- Export to CSV, JSON and HTML, and M3U playlists.
- Double-clicking empty title bar space follows the system "Double-click a window's title bar" setting.
- Settings for patterns, ffmpeg paths, artwork size, and Last.fm and Discogs keys (stored in the Keychain).

[Unreleased]: https://github.com/Omaaarkhan/Tagwave/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/Omaaarkhan/Tagwave/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/Omaaarkhan/Tagwave/releases/tag/v1.0.0
