# Feature Coverage

This table maps common Mp3tag workflows to what Tagwave does today. It's based on Mp3tag's public feature list and documentation ([mp3tag.app/features](https://mp3tag.app/features/), [docs.mp3tag.de](https://docs.mp3tag.de/)). Tagwave has its own name, interface and code. It covers similar workflows but doesn't reuse Mp3tag code or assets.

## Coverage

| Workflow | Status in Tagwave |
| --- | --- |
| Batch tag editing | **Done.** In the inspector, multi-selection shows "Multiple values", and an edit applies to every selected file. Custom fields can be added. |
| Edit in the file list | **Done.** Double-click a cell to edit it in place, or press Return to edit the title. |
| Many audio formats | **Done**, through ffmpeg: MP3, M4A/MP4, FLAC, Ogg, Opus, AIFF, WAV, WavPack, Matroska/WebM and WMA, as far as the local ffmpeg build supports them. DSF and Musepack are read-only. |
| Cover art | **Done for one front cover per file.** Add, paste, drop, copy, save, resize/convert, set the description and remove. Other images embedded in the file are kept. |
| Cover art search | **Done.** Find Artwork searches Apple Music, Deezer, the Cover Art Archive, Last.fm and Discogs. Results are ranked by match, resolution and source, and can be applied to a selection, an album, or every album missing artwork at once. Writes can be undone. |
| Rename from tags | **Done.** Format string with live preview and filename sanitizing. |
| Tags from filename | **Done.** `%field%` patterns with live preview. |
| Tag → Tag | **Done.** Copy Between Fields with format strings. |
| Track and disc numbering | **Done.** Number Tracks, per folder or across the selection. |
| Replace and regex replace | **Done**, with live preview. |
| Case conversion | **Done**, including smart title case that keeps small words lowercase and leaves acronyms alone. |
| Online tag sources | **Done for MusicBrainz and Discogs.** You see a release match with a field-by-field preview before anything is applied. Discogs needs a personal token. Custom tag-source scripts aren't supported. |
| Album view and health checks | **Tagwave only.** Mp3tag doesn't have this. Albums are grouped per folder, and the checks suggest fixes. |
| Customizable columns | **Done.** Show, hide, reorder and resize columns in the table header. |
| Filter and search | **Done.** Live search, plus sidebar smart filters. |
| Undo | **Done.** Undo and redo cover every edit until you save. |
| Export | **Done.** CSV, JSON and HTML. |
| Playlists | **Done.** Open and create M3U playlists. |
| Audio conversion | **Done.** Copies are written next to the originals, and the originals aren't changed. |
| Actions and action groups | **Not yet.** The tag tools cover single steps, but there are no saved multi-step actions. |
| Scripting language | **Partial.** Format strings support `%field%`, `$num()`, `$title()`, `$upper()`, `$lower()` and `$replace()`. |
| In-place tag writing | **Not exactly.** Tagwave writes a new copy of the file, reads it back, then replaces the original. ID3 tags are edited directly and other formats go through ffmpeg. Audio isn't re-encoded, but this isn't byte-identical to a native tag writer. |

## Known limits

- Online lookups depend on network access and on each service's API policies.
- Some containers support only some tag fields through ffmpeg.
- Artwork rewrites refuse files that contain real video streams, so they can't damage video files.
