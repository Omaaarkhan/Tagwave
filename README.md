# TagForge

TagForge is a local macOS audio metadata editor built to cover the main MP3Tag-style workflows without copying MP3Tag branding, code, or assets.

## Run

From this folder:

```sh
./scripts/build_app.sh
open ./TagForge.app
```

To install it like a normal Mac app:

```sh
./scripts/install_app.sh
open /Applications/TagForge.app
```

The app window is implemented as a native SwiftUI macOS app. The Python package in this repository is retained for tests and reusable metadata helpers, but the installed `.app` bundle does not depend on this source folder or on Tkinter.

TagForge uses `ffmpeg` and `ffprobe` for reading/writing media metadata. This Mac already has them at `/opt/homebrew/bin/ffmpeg` and `/opt/homebrew/bin/ffprobe`; if you move the app to another Mac, install ffmpeg first.

## Implemented Workflows

- Open folders, files, and M3U playlists.
- Recursive folder loading and filtering/searching in the file list.
- Batch edit common tags through a side tag panel.
- Direct file-list editing by double-clicking common tag cells.
- Read/write common tags for ffmpeg-supported audio/video containers.
- Import tags from filenames using `%field%` patterns.
- Rename files from tags using `%field%` placeholders and simple functions such as `$num()`, `$title()`, `$upper()`, `$lower()`, and `$replace()`.
- Copy/compose tag values with Tag -> Tag.
- Auto-number track and disc fields.
- Replace text, regex replace, and case conversion across selected fields.
- Extended custom tag editing as `key=value` text.
- Right-click selected files and use Convert Audio To to create MP3, WAV, M4A, FLAC, AIFF, OGG, or OPUS copies next to the original files.
- Preview the selected file's cover art with an Mp3tag-style right-click cover menu: add, remove, replace, extract, adjust size/format/quality, manage covers, set cover type/description, cut/copy/paste, and correct-aspect-ratio display.
- Search and import release data from MusicBrainz, including optional Cover Art Archive images.
- Search/import Discogs releases when a personal Discogs token is configured; otherwise opens a Discogs browser search.
- Export CSV, JSON, and HTML.
- Generate M3U playlists.
- Reusable action groups stored in `~/Library/Application Support/TagForge/actions.json`.
- Customizable file-list columns stored in `~/Library/Application Support/TagForge/settings.json`.

## Verify

```sh
env PYTHONPYCACHEPREFIX=.pycache python3 -m unittest discover -s tests
env PYTHONPYCACHEPREFIX=.pycache python3 scripts/smoke_test.py
```
