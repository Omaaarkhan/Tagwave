# Feature Coverage

Research sources used:

- Official MP3Tag for Mac feature list: `https://mp3tag.app/features/`
- Official MP3Tag documentation index: `https://docs.mp3tag.de/`
- Official action type documentation: `https://docs.mp3tag.de/actions/`
- Official online tag source documentation: `https://docs.mp3tag.de/tag-sources/import/`
- Apple App Store listing/version notes: `https://apps.apple.com/us/app/mp3tag/id1532597159`

TagForge intentionally uses its own name and interface. It recreates workflows, not proprietary code, assets, or exact product identity. The current app bundle uses a native SwiftUI interface backed by local `ffmpeg`/`ffprobe` operations.

## Coverage Matrix

| MP3Tag workflow | TagForge status |
| --- | --- |
| Batch tag editing | Implemented for common fields and custom `key=value` fields. Writes through ffmpeg. |
| Many audio formats | Implemented through ffmpeg/ffprobe for MP3, MP4/M4A/M4B/M4V, FLAC, OGG, OPUS, AIF/AIFF, DSF, MPC, WV, WAV, Matroska/WebM, and WMA when the local ffmpeg build supports the container. |
| File-list editing | Implemented by double-clicking editable tag cells. |
| Cover art | Implemented preview for single selected files plus an Mp3tag-style cover context menu for add, remove, replace, extract, adjust size/format/quality, manage covers, set type/description, cut/copy/paste, and correct-aspect-ratio display. Full multi-cover reorder is approximated by single-current-cover workflows because ffmpeg does not expose Mp3tag-style native cover-list editing. Cover rewrites intentionally refuse files with normal video streams to avoid destructive MP4/MKV edits. |
| Audio file conversion | Implemented from the file-list right-click menu via a Convert Audio To submenu. Creates sibling MP3, WAV, M4A, FLAC, AIFF, OGG, or OPUS files with ffmpeg, preserves metadata where the target container supports it, and leaves originals untouched. |
| Rename from tags | Implemented with format strings and filename sanitization. |
| Import tags from filenames | Implemented with `%field%` filename patterns. |
| Tag -> Tag | Implemented with field format dialog and action groups. |
| Track/disc numbering | Implemented with auto-numbering dialog and action. |
| Quick Actions | Implemented for case conversion, replace, regex replace, format value, remove fields, filename import, and auto-number. |
| Action Groups | Implemented as reusable JSON action groups with import/edit/run behavior. |
| Online tag sources | MusicBrainz release search/import implemented. Discogs import implemented when a user token is configured; otherwise browser search fallback. Custom tag-source scripting is not implemented. |
| Custom columns | Implemented through the Custom Columns dialog. |
| Custom tag panel fields | Implemented through Extended Tags. The side panel has fixed common fields. |
| Export | Implemented CSV, JSON, HTML. |
| Playlists | Implemented M3U load and generate. |
| Filter/search | Implemented live text filter across visible columns. |
| Flexible tagging | Implemented via arbitrary normalized key/value tags, subject to ffmpeg/container support. |
| Scripting functions | Partial: placeholders plus `$num`, `$title`, `$upper`, `$lower`, `$replace`. MP3Tag's full scripting language is not fully replicated. |
| Lossless in-place metadata edits | Not guaranteed. ffmpeg rewrites container copies safely via temp files, but this is not identical to MP3Tag's native tag writers. |

## Known Limits

- External databases depend on network availability and third-party API policies.
- Discogs direct import needs a personal token.
- Some containers support only a subset of tag fields through ffmpeg.
- Cover-art handling covers the common attached-picture workflow and exposes type/description updates for selected attached pictures. It does not yet expose true per-image reordering for files with multiple embedded covers.
- The app bundle launches the source tree in this folder, so keep `TagForge.app` next to the `tagforge` package.
