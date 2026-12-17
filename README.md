<p align="center">
  <img src="assets/app-icon.png" alt="Minidisc app icon" width="128" height="128">
</p>

<h1 align="center">Minidisc</h1>

<p align="center">
  An opinionated music player for iOS that brings your local files and self-hosted music together in one library.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MPL--2.0-brightgreen.svg" alt="License: MPL 2.0"></a>
  <a href="#requirements"><img src="https://img.shields.io/badge/platform-iOS%2026.1%2B-blue.svg" alt="Platform: iOS 26.1+"></a>
  <a href="https://swift.org"><img src="https://img.shields.io/badge/Swift-6-orange.svg" alt="Swift 6"></a>
</p>

<p align="center">
  <a href="https://apps.apple.com/app/id6794636813">App Store</a> ·
  <a href="https://github.com/Loriage/Minidisc/releases">Releases</a> ·
  <a href="#installation">Installation</a>
</p>

## Screenshots

| Home | Discover | Player | Album | Lidarr |
| :---: | :---: | :---: | :---: | :---: |
| <img src="assets/screenshots/home.jpeg" width="150"> | <img src="assets/screenshots/discover.jpeg" width="150"> | <img src="assets/screenshots/player.jpeg" width="150"> | <img src="assets/screenshots/album.jpeg" width="150"> | <img src="assets/screenshots/lidarr-album.jpeg" width="150"> |

## What is Minidisc?

Minidisc is a native iOS music player written in Swift and SwiftUI, inspired by Apple Music and designed for people who own their music.

It supports the Subsonic and OpenSubsonic APIs and works with [Navidrome](https://www.navidrome.org), [Aurral](https://aurral.org) and other compatible servers.

You can also use Minidisc with local music folders, either on their own or alongside your server library. Both sources share the same interface, search and playback queue.

Minidisc doesn't require an account or a subscription and doesn't track your listening activity.

## An opinionated fork

Minidisc is a fork of [Cassette](https://github.com/CassetteLab/cassette), an open-source music player for iOS and macOS developed by Mathieu Dubart.

While both projects share the same foundations, Minidisc takes a slightly different approach.

- **iOS only.** Development focuses exclusively on the iPhone and its native UI conventions.
- **Opinionated.** Fewer settings, sensible defaults and consistent behavior throughout the app.
- **Smooth first.** Playback, navigation and transitions take priority over adding new features.
- **Familiar.** The interface follows many of the conventions found in Apple Music, from the mini-player to the way you browse your library.

If you're looking for a client that also supports macOS, I'd recommend taking a look at Cassette.

## Features

**Native iOS experience**

- Native iOS 26 interface with Liquid Glass.
- Full-screen player with artwork-based backgrounds.
- Mini-player integrated into the tab bar.
- Personalized Home screen with top picks, recently played music and genre shelves.
- Background playback with Lock Screen and Control Center controls.
- AirPlay and CarPlay support.
- Siri and Shortcuts integration.

**Playback**

- Gapless playback and crossfade.
- ReplayGain support.
- Lossless streaming and Ogg Opus support.
- Lyrics, shuffle, repeat and queue management.
- Animated album artwork in the player and on the Lock Screen when supported by your server.
- Automatic restoration of the playback queue and position.

**Your library**

- Browse artists, albums, songs, playlists and favorites.
- Local music folders alongside your server collection.
- Unified search across local and server music.
- Download albums, playlists and individual tracks for offline playback.
- Manage favorites offline and sync changes when you reconnect.
- Smart Shuffle and personalized recommendations.
- **Wrapped**, a yearly summary of your listening history.

**Integrations**

- **ListenBrainz** for scrobbling and personalized recommendations.
- **Last.fm** for scrobbling and Now Playing. Both can be enabled independently.
- **AudioMuse-AI** for weekly mood playlists generated from the audio analysis of your library.
- **Lidarr** for managing artists, monitoring albums, searching for releases, tracking downloads and handling manual imports.
- **Aurral** for requesting music, following releases and managing Flows.

> [!NOTE]
> Some features, including Aurral, Last.fm and animated artwork, are currently available in the beta builds.

**Privacy**

- No advertising, analytics or tracking.
- Direct communication between your device and your music server.
- Credentials stored in the iOS Keychain.
- Optional third-party integrations.
- LRCLIB receives song metadata when used for lyrics, but never your server credentials.

See the [privacy policy](https://minidisc.dev/privacy) for more information.

## Installation

### App Store

The official release of Minidisc is available on the [App Store](https://apps.apple.com/app/id6794636813). If you'd like to try upcoming features and provide feedback, you can join the [TestFlight beta](https://testflight.apple.com/join/WvfJraEE).

### Sideloading

1. Download `Minidisc.ipa` from the [Releases](https://github.com/Loriage/Minidisc/releases) page.
2. Install it using AltStore, Sideloadly or your preferred sideloading tool.

Beta builds are also available on the Releases page.

### Build from source

Prerequisites:

- Xcode 26 or later on a compatible Mac.
- An Apple Developer account for signing builds on a physical device.

Clone the repository and open the Xcode project.

```bash
git clone https://github.com/Loriage/Minidisc.git
cd Minidisc
open Minidisc.xcodeproj
```

Swift Package Manager will automatically resolve SwiftSonic, the Minidisc AudioStreaming fork and its codec dependencies.

1. Select your development team under **Signing & Capabilities**.
2. Configure Siri and CarPlay for your App ID. CarPlay requires a [specific entitlement from Apple](https://developer.apple.com/carplay/).
3. Select an iPhone or simulator running iOS 26.1 or later.
4. Press **⌘R** to build and run.

## Requirements

- iOS 26.1 or later.
- Local music files, a Subsonic-compatible server, or both.

On first launch, you can select a local music folder or connect to a server. Additional sources can be configured later in Settings.

If your server is behind a reverse proxy such as Cloudflare Access or Authelia, custom HTTP headers can be configured under **Advanced**.

## Server compatibility

Minidisc supports the Subsonic and OpenSubsonic APIs.

[Navidrome](https://www.navidrome.org) is the recommended server and the one Minidisc is primarily tested against. Some features may vary depending on your server implementation.

If you encounter a compatibility issue, please [open an issue](https://github.com/Loriage/Minidisc/issues) with your server name and version.

## Architecture

- **UI.** SwiftUI views with `@Observable` and `@MainActor` view models.
- **Services.** Swift actors such as `PlayerService` and `LibraryService`, independent of SwiftUI and UIKit.
- **Playback.** `AudioStreamingEngine` uses a custom [AudioStreaming fork](https://github.com/Loriage/AudioStreaming) with support for gapless playback, crossfade, ReplayGain and Opus decoding.
- **System integration.** `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` for system playback controls.
- **Subsonic API.** [SwiftSonic](https://github.com/CassetteLab/swiftsonic) handles Subsonic and OpenSubsonic requests.
- **Integrations.** Dedicated clients for ListenBrainz, Last.fm, AudioMuse-AI, Lidarr and Aurral.
- **Persistence.** SwiftData for application data and Keychain for credentials.
- **Concurrency.** Swift 6 with strict concurrency enabled.
- **Dependencies.** SwiftSonic and AudioStreaming, including Ogg, Vorbis and Opus codec packages.

## License

Minidisc is licensed under the [Mozilla Public License 2.0](LICENSE).

[SwiftSonic](https://github.com/CassetteLab/swiftsonic) and [AudioStreaming](https://github.com/Loriage/AudioStreaming) are distributed under the MIT license. The Ogg, Vorbis and Opus dependencies use BSD-style licenses.

See [NOTICE](NOTICE) and [COPYRIGHT](COPYRIGHT) for additional attribution.

## Acknowledgments

- [Cassette](https://github.com/CassetteLab/cassette) by Mathieu Dubart, the original project Minidisc is based on.
- [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) by Dimitris C., powering playback through a [custom fork](https://github.com/Loriage/AudioStreaming).
- The [Navidrome](https://www.navidrome.org) team for their self-hosted music server.
- The [OpenSubsonic](https://opensubsonic.netlify.app) community for extending the Subsonic API.
