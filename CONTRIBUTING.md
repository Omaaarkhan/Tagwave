# Contributing to Tagwave

Thanks for helping. This page covers how to build, test and send changes.

## Getting set up

You need macOS 14 or later on Apple silicon, Xcode or the Xcode Command Line Tools, and ffmpeg (`brew install ffmpeg`).

```sh
git clone https://github.com/Omaaarkhan/Tagwave.git
cd Tagwave
./scripts/build_app.sh --debug   # builds ./Tagwave.app
open ./Tagwave.app
```

There's no Xcode project: `scripts/build_app.sh` compiles everything under `native/Sources` with `swiftc`. Open the folder in Xcode or any editor you like.

## Project layout

| Path | What's there |
| --- | --- |
| `native/Sources/Core` | Tag reading and writing (through ffmpeg), formatting, title case, album grouping and health checks, online lookups, artwork search and the Spotify artwork profile. No UI code, so it's covered by the test runner. |
| `native/Sources/Model` | `LibraryModel` (the app state, undo, file operations) and helpers such as `ArtworkFinder`. |
| `native/Sources/Views` | SwiftUI views: file table, albums, inspector, sheets, settings. |
| `native/Sources/App` | App entry point, menus and AppKit glue. |
| `native/Tests` | A small test runner for `Core` that doesn't need XCTest. |
| `tagforge/`, `tests/` | The original Python implementation, kept as a reference for tag behavior. The app doesn't use it. |

## Tests

```sh
./scripts/test_native.sh                                          # Swift core tests
env PYTHONPYCACHEPREFIX=.pycache python3 -m unittest discover -s tests
env PYTHONPYCACHEPREFIX=.pycache python3 scripts/smoke_test.py      # needs ffmpeg
```

Network code is tested against canned responses (`MockArtworkHTTP` in `native/Tests/ArtworkTests.swift`), and test images are generated in code. Please don't add real music or commercial cover art to the repository.

## Code style

- Follow the surrounding code: Swift API Design Guidelines naming, 4-space indentation, `// MARK:` sections, and short doc comments that explain *why* rather than *what*.
- Keep UI text sentence case and plain, and make sure labels don't truncate at the inspector's narrowest width.
- Anything that changes files should be undoable where possible (see `LibraryModel.writeCovers` and `mutateTags`).
- Support keyboard and VoiceOver for new controls, and light and dark mode.
- Never commit API keys or tokens. Users enter their own in Settings, and they're stored in the Keychain.

## Optional: secret-guard hook

You can add a local pre-commit hook that refuses commits containing things that look like API keys, for example a 32-character hex string next to `lastfm`, `api_key` or `token`. It isn't part of the repository; put it in `.git/hooks/pre-commit` and make it executable if you want it.

## Pull requests

1. Fork the repo and create a branch from `main`.
2. Keep each pull request to one topic, with a clear description of what changed and how you tested it.
3. Make sure `./scripts/test_native.sh` passes and the app builds with `./scripts/build_app.sh`.
4. Add a line to `CHANGELOG.md` under "Unreleased" for anything users will notice.

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE) and that you'll follow the [Code of Conduct](CODE_OF_CONDUCT.md).
