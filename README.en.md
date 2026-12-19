# Kinora

English | [日本語](README.md)

A SwiftUI video player for macOS and iOS that plays almost anything like VLC and lets you browse your collection like Roon. The iPhone app (iOS 26) and the Mac app (macOS 26) live in a single Xcode project.

> **Note**: This project is under active development. No prebuilt app (`.dmg` / App Store) is provided — please build it from source on your own machine. The app's UI is currently **Japanese only**; UI labels below are quoted in Japanese with an English translation.

## Screenshots

| Home (Mac) | Player (Mac) |
| :---: | :---: |
| ![Kinora home](docs/screenshot-home.png) | ![Kinora player](docs/screenshot-player.png) |

## Requirements

- **Xcode 26 or later** (the UI uses the Liquid Glass APIs)
- **Mac app**: macOS 26 or later
- **iPhone app**: iOS 26 or later
- **Network access**: the first build downloads `VLCKit` as a Swift package (`tylerjonesio/vlckit-spm` 3.6.0, **about 780 MB**).
- **AV1 on the Mac**: generating thumbnails for AV1 videos requires `ffmpeg` (`brew install ffmpeg`).

## Build and run

### From Xcode
1. Open `Kinora.xcodeproj` in Xcode.
2. Choose the `KinoraMac` (Mac) or `Kinora` (iPhone) scheme.
3. Run (⌘R).

### From the command line

```bash
# Mac app (Release build)
xcodebuild -project Kinora.xcodeproj -scheme KinoraMac -configuration Release \
  -destination 'platform=macOS' \
  -clonedSourcePackagesDirPath .spm -derivedDataPath .build build
open .build/Build/Products/Release/Kinora.app

# iPhone app (Simulator — check device names with `xcrun simctl list devices available`)
xcodebuild -project Kinora.xcodeproj -scheme Kinora \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -clonedSourcePackagesDirPath .spm -derivedDataPath .build build

# Unit tests (FilenameParser / MKVReader / Subtitles / backward-compatible Codable)
./Tests/run.sh
```

### Signing for your own Mac or iPhone

- **Mac**: the project is set up for ad-hoc signing (`CODE_SIGN_IDENTITY = "-"`) with the App Sandbox disabled, so it can read local folders, external drives and NAS shares directly. To run it on your own Mac, just build it. To distribute it, sign it with a Developer ID and notarize it.
- **iPhone (device)**: the Simulator works as is. To install on a device, open the **Signing & Capabilities** tab of the `Kinora` target in Xcode and:
  1. set **Team** to your Apple ID / developer team;
  2. change the **Bundle Identifier** (default `com.example.kinora`) to your own, e.g. `com.yourname.kinora`.

## Movie and TV metadata (TMDB)

Posters, synopses, cast and genres come from [The Movie Database (TMDB)](https://www.themoviedb.org/settings/api) and need your own API key or read access token.

1. Sign in to TMDB and get an API key (or a Read Access Token) from the [API settings page](https://www.themoviedb.org/settings/api).
2. In Kinora, open **Settings → 作品情報 (Metadata)** and enter the key. It is stored in the Keychain.
3. Press **作品情報を今すぐ取得 (Fetch metadata now)** to fetch metadata for the movies and TV shows in your library.

## Features (Mac)

- **Watched library folders**: folders added with **ライブラリにフォルダを追加… (Add Folder to Library…)** (⇧⌘O; `~/Movies` by default) are watched with FSEvents, so additions and deletions show up automatically. When an external drive is unplugged, its titles stay in the library marked as offline and come back when the drive is reconnected.
- **Opening files**: ⌘O, Finder's "Open With", or drag and drop onto the Dock icon or a window. Multiple files play in sequence, folders are added to the library, and subtitle files are overlaid on the video that is playing.
- **Network playback**: open a URL with ⌘N. Add WebDAV, SMB and UPnP shares under **フォルダとネットワーク (Folders & Network)**; passwords are stored in the Keychain.
- **Player window and mini player**: the player window resizes to the video's aspect ratio, and a mini player appears at the bottom of the library while something is playing.
- **Signal path (I key)**: shows the video path — source → decode → HDR conversion → scaling → display (EDR / ProMotion) — and the audio path to the output device (Core Audio: built-in speakers, USB DAC, HDMI and so on).

### Keyboard shortcuts (Mac)

| Key | Action |
| --- | --- |
| Space | Play / pause |
| ← / → | Back / forward 10 s (1 min with ⇧) |
| ↑ / ↓ | Volume |
| F / ⌘F / double-click | Full screen |
| M | Mute |
| V / B | Cycle subtitle / audio track |
| G / H | Subtitles earlier / later |
| J / K | Audio earlier / later |
| `[` / `]` / `=` | Slower / faster / normal speed |
| A | Video fit (fit / fill / stretch) |
| L | A-B repeat |
| N | Next |
| I | Signal path |
| S | Snapshot (`~/Pictures/Kinora`) |
| Esc | Exit full screen / close panel |

On a trackpad, scroll vertically to change the volume and horizontally to seek in 5-second steps.

## Project layout

- `Shared/` — code shared by the iPhone and Mac apps
  - `Models/` — media model, format badges, formatting
  - `Library/` — library management, FSEvents watching, filename parsing, MKV parsing, TMDB, Focus filters, image cache
  - `Sources/` — WebDAV, SMB, UPnP discovery, Keychain
  - `Player/` — playback engines (automatic AVFoundation / libVLC switching), subtitle parsers, signal path
  - `Platform/` — UIKit / AppKit differences
  - `Views/` — home, library, detail, sources, search, settings, player panels
- `Kinora/` — iPhone app and player screen
- `KinoraMac/` — Mac app (menus, shortcuts), main window, player window
- `Tests/` — unit tests for the parsers and backward-compatible decoding (`./Tests/run.sh`)

## Known limitations

- The UI and messages are **Japanese only**.
- **Thumbnails for AV1 videos** on the Mac need `ffmpeg`: VLCKit 3.6's `VLCMediaThumbnailer` times out on AV1, so `ffmpeg` is used as a fallback.
- Real HDR10 / Dolby Vision movies and very large libraries (thousands of titles) have not been tested yet.

## License and credits

- **Kinora**: [MIT License](LICENSE)
- **VLCKit**: [LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html) (via `tylerjonesio/vlckit-spm`)
- **TMDB**: This product uses the TMDB API but is not endorsed or certified by TMDB.
