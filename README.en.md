# Kinora

[日本語](README.md) | **English**

A free, open-source SwiftUI video player for macOS 26 and iOS 26 that combines VLC-like format versatility (AVFoundation + libVLC) with a Roon-inspired library browsing experience. Both the iPhone and Mac apps live in a single Xcode project.

Kinora aims to be a **free, open-source (MIT) alternative to Infuse** — VLC-level playback paired with the browsable movie library VLC lacks:

- **No media server required** — builds a library directly from local folders, external drives, and NAS shares (SMB / WebDAV / UPnP), without setting up Plex or Jellyfin
- **Plays almost anything** — falls back to libVLC for formats AVFoundation struggles with, such as MKV and AV1, with support for external SRT / ASS subtitles
- **A library worth browsing** — posters, synopses, cast, and genres from TMDB, browsable by title
- **Free, no ads, no subscription** — all source code is public

> **Note**: This project is currently under active development. No prebuilt binaries (`.dmg` or App Store releases) are provided yet — please build from source.

## Screenshots

| Home (macOS) | Player (macOS) |
| :---: | :---: |
| ![Kinora Home](docs/screenshot-home.png) | ![Kinora Player](docs/screenshot-player.png) |

## Requirements

- **Xcode 26 or later** (uses Liquid Glass APIs)
- **macOS app**: macOS 26 or later
- **iOS app**: iOS 26 or later
- **Internet connection**: The first build downloads `VLCKit` via Swift Package Manager (`tylerjonesio/vlckit-spm` 3.6.0, **~780 MB**).
- **For AV1 videos on macOS**: `ffmpeg` (`brew install ffmpeg`) is required to generate thumbnails for AV1 files.

## Build & Run

### Using Xcode
1. Open `Kinora.xcodeproj` in Xcode.
2. Select the `KinoraMac` (macOS) or `Kinora` (iOS) scheme.
3. Build and run (⌘R).

### Using the Command Line

```bash
# macOS (Release build)
xcodebuild -project Kinora.xcodeproj -scheme KinoraMac -configuration Release \
  -destination 'platform=macOS' \
  -clonedSourcePackagesDirPath .spm -derivedDataPath .build build
open .build/Build/Products/Release/Kinora.app

# iOS (Simulator — check available devices with `xcrun simctl list devices available`)
xcodebuild -project Kinora.xcodeproj -scheme Kinora \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -clonedSourcePackagesDirPath .spm -derivedDataPath .build build

# Unit tests (FilenameParser / MKVReader / Subtitles / Codable backward compatibility)
./Tests/run.sh
```

### Code Signing for Personal Devices

- **macOS**: Configured with ad-hoc signing (`CODE_SIGN_IDENTITY = "-"`) and App Sandbox disabled so it can read local folders, external drives, and NAS mounts directly. You can build and run locally as-is. For distribution, sign with a Developer ID and notarize.
- **iOS Device**: Simulator builds work out of the box. To install on a physical iPhone, open **Signing & Capabilities** for the `Kinora` target in Xcode and update:
  1. **Team** to your Apple ID / Developer team
  2. **Bundle Identifier** (default `com.example.kinora`) to a unique ID of your own (e.g., `com.yourname.kinora`)

## Metadata Setup (TMDB)

To automatically fetch posters, synopses, cast, and genres, you need an API key or Read Access Token from [The Movie Database (TMDB)](https://www.themoviedb.org/settings/api).

1. Sign in to TMDB and obtain an API key (or Read Access Token) from the [API Settings](https://www.themoviedb.org/settings/api) page.
2. Open **Settings → Metadata** in Kinora and enter the key (stored securely in Keychain).
3. Click **Fetch Metadata Now** to enrich movies and TV shows in your library.

## Key Features (macOS)

- **Automatic Folder & Volume Watching**: Add folders (⇧⌘O, defaults to `~/Movies`) to monitor via FSEvents for additions and removals. When an external drive is disconnected, items stay in the library marked as offline (preserving manual metadata edits) and automatically come back online when reconnected.
- **Flexible File Opening**: Supports ⌘O, Finder's "Open With", and drag-and-drop onto the Dock icon or window. Multiple files play sequentially, dropped folders are added to the library, and dropped subtitle files attach to the currently playing video.
- **Network Playback**: Open stream URLs with ⌘N, or add WebDAV, SMB, and UPnP shares in **Folders & Network** (credentials stored in Keychain).
- **Standalone Player & Mini Player**: The player window automatically adapts to the video's aspect ratio, while a mini player bar appears at the bottom of the library window.
- **Signal Path (`I` key)**: Inspect the full playback pipeline — Source → Decode → HDR Tone Mapping → Scaling → Display (EDR / ProMotion) and Audio → Output Device (Core Audio: built-in speakers, USB DAC, HDMI, etc.).

### Keyboard Shortcuts (macOS)

| Key | Action |
| --- | --- |
| Space | Play / Pause |
| ← / → | Seek backward / forward 10s (hold ⇧ for 1 min) |
| ↑ / ↓ | Volume |
| F / ⌘F / Double-click | Toggle Full Screen |
| M | Mute |
| V / B | Cycle subtitle / audio track |
| G / H | Subtitle delay earlier / later |
| J / K | Audio delay earlier / later |
| `[` / `]` / `=` | Slower / Faster / Normal speed |
| A | Aspect / Fit mode (Fit / Fill / Stretch) |
| L | A-B Repeat |
| N | Next episode / file |
| I | Signal Path |
| S | Snapshot (`~/Pictures/Kinora`) |
| Esc | Exit Full Screen / Close panel |

Vertical trackpad scrolling adjusts volume; horizontal scrolling seeks in 5-second increments.

## Project Structure

- `Shared/` — Code shared between iOS and macOS
  - `Models/` — Media models, format badges, and formatters
  - `Library/` — Library store, FSEvents watcher, filename parser, MKV reader, TMDB client, Focus filters, and image cache
  - `Sources/` — WebDAV, SMB, UPnP discovery, and Keychain wrapper
  - `Player/` — Playback engines (AVFoundation / libVLC with auto-selection & fallback), subtitle parsers, and signal path diagnostics
  - `Platform/` — UIKit / AppKit abstractions
  - `Views/` — Home, Library, Detail, Sources, Search, Settings, and Player panels
- `Kinora/` — iOS app entry point and iOS player view
- `KinoraMac/` — macOS app entry point (menus & shortcuts), main window, and player window
- `Tests/` — Unit tests for parsers and Codable backward compatibility (`./Tests/run.sh`)

## Known Limitations

- The in-app UI supports **Japanese and English** (follows system language by default, or switchable in **Settings → General → App Language**). Other languages are not yet supported.
- **AV1 thumbnail generation** on macOS requires `ffmpeg` (VLCKit 3.6's `VLCMediaThumbnailer` times out on AV1, so Kinora falls back to `ffmpeg`).
- Real-world HDR10 / Dolby Vision movies and very large libraries (thousands of items) have not been extensively tested yet.

## License & Credits

- **Kinora**: [MIT License](LICENSE)
- **VLCKit**: [LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html) (integrated via `tylerjonesio/vlckit-spm`)
- **TMDB**: This product uses the TMDB API but is not endorsed or certified by TMDB.
