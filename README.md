# TagForge

TagForge is a native macOS editor for audio metadata. Open a folder of music, fix tags in a sortable table or the inspector, check albums for problems, pull release data from MusicBrainz or Discogs, and save. It's written in SwiftUI and uses ffmpeg to read and write tags.

## Requirements

- macOS 14 Sonoma or later on Apple silicon
- [ffmpeg](https://ffmpeg.org) (which includes `ffprobe`), installed separately:

  ```sh
  brew install ffmpeg
  ```

  TagForge looks for it on `$PATH`, `/opt/homebrew/bin`, `/usr/local/bin` and `/opt/local/bin`. You can set explicit paths in Settings.

- To build: the Xcode Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

## Build and install

```sh
./scripts/build_app.sh            # optimized build, writes ./TagForge.app
./scripts/build_app.sh --debug    # unoptimized build with debug info
open ./TagForge.app
```

To build and copy it to `/Applications`:

```sh
./scripts/install_app.sh
```

The app is ad-hoc signed, so it runs on the Mac that built it. With only the Command Line Tools installed, the build script uses the newest macOS SDK whose SwiftUI doesn't need Xcode's macro plugins.

To regenerate the icon from `assets/icon/*.svg`, run `./scripts/make_icon.sh`.

## Features

- **Files view.** A sortable table with columns you can show, hide and reorder. Double-click a cell to edit it in place.
- **Inspector.** Tags, Artwork and File tabs. When you select several files, fields that differ show as *Mixed*, and anything you type applies to all of them.
- **Sidebar.** Open folders, plus smart filters for Unsaved Changes, Missing Artwork, No Track Number and Couldn't Read.
- **Albums view.** Tracks grouped into albums, with health checks (album, album artist, year or genre that differ between tracks; missing album artist or artwork; gaps in track numbers; missing totals) and one-click fixes.
- **Online lookup.** Match a release on MusicBrainz or Discogs, preview the changes field by field, and apply them.
- **Tag tools.** These sheets show a live preview before you apply anything:
  - Rename from Tags
  - Tags from Filename
  - Copy Between Fields
  - Number Tracks
  - Replace (plain text or regular expression)
  - Change Case, including smart title case
- **Artwork.** Add artwork by dropping, pasting or choosing an image. You can also copy, save, resize, convert or remove it.
- **Conversion.** Make MP3, WAV, M4A, FLAC, AIFF, OGG or Opus copies next to the originals. The originals aren't changed.
- **Export and playlists.** Export the list as CSV, JSON or HTML, or save it as an M3U playlist.
- **Undo.** Every edit can be undone until you save. The Activity window keeps a log of operations and errors.

Supported containers are whatever your ffmpeg build handles, including MP3, M4A/MP4, FLAC, Ogg, Opus, AIFF, WAV, DSF, WavPack, Musepack, Matroska/WebM and WMA.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Open Folder / Open Files | ⌘O / ⇧⌘O |
| Save changed files / Save selected | ⌘S / ⌥⌘S |
| Undo / Redo | ⌘Z / ⇧⌘Z |
| Files view / Albums view | ⌘1 / ⌘2 |
| Show or hide the inspector | ⌥⌘I |
| Edit all tags in the inspector | ⌥⌘E |
| Rename from Tags / Tags from Filename | ⌥⌘1 / ⌥⌘2 |
| Copy Between Fields / Number Tracks | ⌥⌘3 / ⌥⌘4 |
| Replace / Change Case | ⌥⌘F / ⌥⌘K |
| Look up on MusicBrainz | ⌘L |
| Invert selection | ⌥⌘A |
| Reveal in Finder | ⇧⌘R |
| Quick Look | Space |
| Edit the selected row's title | Return |
| Remove from list (files stay on disk) | Delete |

## Settings and data

- Preferences live in the app's standard user defaults.
- The Discogs personal access token is stored in your login Keychain.
- MusicBrainz needs no account. Requests send an identifying user agent.

## Tests

```sh
./scripts/test_native.sh                                       # Swift core tests
env PYTHONPYCACHEPREFIX=.pycache python3 -m unittest discover -s tests
env PYTHONPYCACHEPREFIX=.pycache python3 scripts/smoke_test.py
```

`tagforge/` holds the original Python implementation. The app doesn't use it, but its helpers and tests are kept as a reference for tag behavior.

## License

TagForge is released under the [MIT License](LICENSE).

### Third-party software and data

- **ffmpeg** isn't bundled. You install it separately, and it's licensed under the LGPL 2.1 or later, or the GPL 2 or later depending on how it was built. See [ffmpeg.org/legal.html](https://ffmpeg.org/legal.html).
- **MusicBrainz** core data is in the public domain under [CC0](https://creativecommons.org/publicdomain/zero/1.0/). Please follow the [MusicBrainz API rate limits](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting).
- **Discogs** data is used under the [Discogs API Terms of Use](https://support.discogs.com/hc/articles/360009334593-API-Terms-of-Use). You need your own personal access token.
- TagForge isn't affiliated with Mp3tag, MusicBrainz, Discogs or the FFmpeg project.
