# Third-party notices

Tagwave's own code is under the [MIT License](LICENSE). This page lists software and services Tagwave depends on or talks to. None of them are bundled with Tagwave.

## Software

### FFmpeg (external runtime dependency)

Tagwave reads and writes tags by running the `ffmpeg` and `ffprobe` command-line tools, which you install separately (for example `brew install ffmpeg`). FFmpeg isn't included in or linked into Tagwave. FFmpeg is licensed under the LGPL 2.1 or later, or the GPL 2 or later depending on how it was built. See [ffmpeg.org/legal.html](https://ffmpeg.org/legal.html).

## Online services

Tagwave contacts these services only when you use online lookups or Find Artwork. Each request identifies the app with the User-Agent `Tagwave/<version> (+https://github.com/Omaaarkhan/Tagwave)`, and requests are paced per host to stay within published rate limits. Cover images and metadata belong to their respective owners. Tagwave downloads them at your request, for your own files.

| Service | Used for | Account | Terms and attribution |
| --- | --- | --- | --- |
| [MusicBrainz](https://musicbrainz.org) | Release lookups; finding release groups for artwork | None | Core data is [CC0](https://creativecommons.org/publicdomain/zero/1.0/). The API [requires a meaningful User-Agent](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting) with the app name, version and a contact URL, and allows about one request per second. Tagwave sends both and paces requests. |
| [Cover Art Archive](https://coverartarchive.org) | Cover images for MusicBrainz releases | None | A joint project of MusicBrainz and the Internet Archive. Images keep their owners' copyright. See [coverartarchive.org](https://coverartarchive.org). |
| [iTunes Search API](https://performance-partners.apple.com/search-api) | Cover art search | None | Subject to Apple's terms for the Search API. Apple Music and iTunes are trademarks of Apple Inc. |
| [Deezer API](https://developers.deezer.com/api) | Cover art search | None | Subject to the [Deezer API terms](https://developers.deezer.com/termsofuse). |
| [Last.fm API](https://www.last.fm/api) | Cover art search (optional) | Your own API key | Subject to the [Last.fm API terms](https://www.last.fm/api/tos). Data is attributed to Last.fm. |
| [Discogs API](https://www.discogs.com/developers) | Release lookups and cover art (optional) | Your own personal access token | Subject to the [Discogs API Terms of Use](https://support.discogs.com/hc/articles/360009334593-API-Terms-of-Use). Data provided by Discogs. |

Keys and tokens you enter are stored in your macOS login Keychain and sent only to the service they belong to.

## Trademarks

Tagwave isn't affiliated with or endorsed by Apple, Spotify, Deezer, Last.fm, Discogs, MusicBrainz, the Internet Archive, Mp3tag or the FFmpeg project. Their names are used only to describe compatibility.
