# Changelog

All notable changes to Tagwave are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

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

[1.0.0]: https://github.com/Omaaarkhan/Tagwave/releases/tag/v1.0.0
