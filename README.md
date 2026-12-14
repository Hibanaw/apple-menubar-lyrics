# Apple Menubar Lyrics

[English](README.md) | [简体中文](README.zh-CN.md)

An unofficial macOS menu bar app that shows word-by-word synchronized lyrics for
the current track in Music.app, right in the menu bar. It reads Apple Music's
existing on-disk cache and does not contact a third-party lyrics service.

Forked from [Takpap/apple-music-lyrics](https://github.com/Takpap/apple-music-lyrics)
and reduced to the menu bar: the floating lyrics window, global shortcuts and
the built-in updater were removed.

> [!IMPORTANT]
> This project relies on a private Music.app cache format. It can stop working
> after a macOS update and is not suitable for App Store distribution without
> replacing the data source.

## Features

- Native AppKit menu bar app with no Dock icon
- Word-timed karaoke highlighting from Apple Music TTML, rendered as Core
  Animation layers in step with the display refresh, so playing lyrics cost
  only a few percent of one CPU core
- Apple Music–style motion: Chinese and Japanese text rises one character at a
  time as it is sung (other languages word by word) behind a soft sweep edge;
  long held words swell, spread, glow and arc up letter by letter
- Constant status item width while a track is loaded, sized for MacBooks and
  notched displays or set by hand; long lines scroll inside the item
- Lines change on time (with an adjustable lead) and can blur, fade or slide
  into the next one
- Optional pronunciation (transliteration) row above or below the lyric, either
  laid out on its own or aligned so each syllable sits with its character and
  lights up with it
- Default lyric colors follow the menu bar's light or dark look; custom colors
  can be picked in Settings
- Optional simulated word sweep for lyrics that only have line timing
- Popover with a mini player (artwork, previous / play-pause / next, seek bar)
  and the full lyrics: the current line lights up word by word, the others are
  dimmed and blurred by distance, and clicking a line seeks to it
- Automatic cache rescanning after track changes
- No third-party packages, analytics, account-token extraction, update checks,
  or lyrics requests

Apple Music supplies timed `<span>` elements that may contain one or more
characters. Highlighting inside a multi-character span is interpolated by this
app; Apple does not necessarily provide a separate timestamp for every character.

The word motion follows the parameters of
[AMLL (applemusic-like-lyrics)](https://github.com/amll-dev/applemusic-like-lyrics),
an open-source study of Apple Music's lyrics view. This app reimplements the
behavior natively and contains none of AMLL's code.

## How It Works

```text
Music.app --AppleScript--> track metadata and playback position
    |
    +--local CFNetwork cache--> Apple catalog JSON + word-timed TTML
                                      |
                                      v
                              menu bar karaoke lyrics
```

The cache reader looks under:

```text
~/Library/Caches/com.apple.Music/Cache.db
~/Library/Caches/com.apple.Music/fsCachedData/
```

It matches responses using the track title, artist, album, and duration. The
cache database is opened read-only. If its schema is unavailable, the app falls
back to scanning recent cache files.

## Compatibility

- macOS 12 or later
- Music.app
- Apple Music catalog tracks whose lyrics response has been cached by Music.app

Arbitrary imported local files are not guaranteed to work. A local track only
works when Music.app has also cached a matching Apple catalog `syllable-lyrics`
response. Cache entries may be evicted by macOS at any time.

Building from source additionally requires Swift 5.9 or Xcode 15 or later.

## Build And Run

Run directly from the Swift package:

```bash
./scripts/run.sh
```

Create a locally signed application bundle:

```bash
./scripts/package-app.sh
open "dist/Apple Menubar Lyrics.app"
```

Install the generated bundle for the current machine:

```bash
ditto "dist/Apple Menubar Lyrics.app" "/Applications/Apple Menubar Lyrics.app"
```

The app does not check for updates. To update, rebuild and reinstall, or
download a newer build from this repository's GitHub Releases.

### If The Downloaded App Will Not Open

Release builds use ad-hoc signing and are not notarized by Apple. After a
browser download, macOS may report that the app cannot be verified or is
damaged. First confirm that the app came from this project's GitHub Release,
then follow these steps:

1. Try to open `Apple Menubar Lyrics.app` once and dismiss the warning.
2. Open **System Settings > Privacy & Security**.
3. Scroll down to **Security** and find the message saying that
   `Apple Menubar Lyrics.app` was blocked.
4. Click **Open Anyway**, then confirm **Open** when prompted. macOS may ask for
   Touch ID or the administrator password.

![Open the app from Privacy & Security](static/gatekeeper-open-anyway.png)

If **Open Anyway** does not appear or the app still will not open, remove its
quarantine attribute in Terminal and try again:

```bash
xattr -dr com.apple.quarantine "/Applications/Apple Menubar Lyrics.app"
```

You can also Control-click the app in Finder and choose **Open**. Do not run the
Terminal command above on an app obtained from an untrusted source.

## Releases

Pushing a semantic-version tag runs the GitHub Actions release workflow:

```bash
git tag -a v1.0.0 -m "Release v1.0.0"
git push origin v1.0.0
```

The workflow runs the test suite, builds an `arm64` + `x86_64` universal app,
and publishes these assets to a GitHub Release:

- `Apple-Menubar-Lyrics-<version>-macos-universal.zip`
- `Apple-Menubar-Lyrics-<version>-macos-universal.dmg`
- `SHA256SUMS.txt`

Release builds are ad-hoc signed unless `CODESIGN_IDENTITY` is supplied to the
packaging script.

## Permissions

On first launch, allow Apple Menubar Lyrics to control **Music** under:

```text
System Settings > Privacy & Security > Automation
```

The app uses the macOS process API to determine whether Music.app is running,
so it does not need permission to control **System Events**. It also does not
require Full Disk Access or read Apple account credentials.

### Error While Music Is Playing

If the permission prompt does not appear, or the menu bar shows Error while a
song is playing, check:

```text
System Settings > Privacy & Security > Automation > Apple Menubar Lyrics > Music
```

If the app is missing from the Automation list, quit it, run the following
commands in Terminal, and choose **Allow** when macOS asks again:

```bash
tccutil reset AppleEvents local.applemenubarlyrics
open "/Applications/Apple Menubar Lyrics.app"
```

An ad-hoc signed build may require renewed permission after it is reinstalled.

## Menu Bar Popover

Click the lyrics in the menu bar to open the popover:

| Control | Description |
| --- | --- |
| Artwork | Open Music.app |
| Previous / Play-Pause / Next, seek bar | Control playback in Music.app |
| Lyrics | Click a line to seek to it; scrolling pauses auto-follow for a few seconds |
| Refresh | Rescan Music.app's local lyrics cache |
| Phonetic | Show or hide the pronunciation, when the song has one |
| Settings | One page: width, line change, pronunciation (position, alignment), colors, word effects, language, diagnostic log |
| Quit | Exit the app |

## Diagnostic Log

The app records local diagnostics for the lyrics cache and parsing pipeline at:

```text
~/Library/Logs/Apple Menubar Lyrics/diagnostic.log
```

At 512 KB, the existing log is rotated to `diagnostic.previous.log`. The log
includes the app and macOS versions, cache candidate counts, parsing results,
and current song and artist metadata needed for troubleshooting. It never
includes lyrics text. Open **Settings > Diagnostics** to view, copy, or reveal
the log in Finder. Review the contents before sharing.

## Testing

Run deterministic parser and provider tests:

```bash
swift test
```

An opt-in integration test checks the current Music.app track against the real
local cache. Start a cached catalog track first, then run:

```bash
APPLE_MUSIC_CACHE_INTEGRATION=1 \
  swift test --filter AppleMusicCacheIntegrationTests
```

No copyrighted lyrics are stored in the test fixtures.

## Project Layout

```text
Sources/AppleMenubarLyrics/
  AppMain.swift                         App entry point
  AppDelegate.swift                     Playback polling and app state
  PlaybackMonitor.swift                 Playback sampling via the helper process
  NowPlayingService.swift               Music.app AppleScript integration
  MusicPlaybackController.swift         Play, pause, skip and seek
  AppleMusicCacheLyricsProvider.swift   Cache index and track matching
  AppleTTMLParser.swift                 TTML line and word timing parser
  LyricsService.swift                   Apple-only lyrics service
  MenuBarController.swift               Status item, width and popover
  Models.swift                          Shared data models
  AppPreferences.swift                  UserDefaults preferences
  DiagnosticLogger.swift                Bounded local troubleshooting log
  AppleScriptRunner.swift               AppleScript execution helper
  UI/MenuBar/KaraokeLayers.swift        Shared layer renderer for karaoke rows
  UI/MenuBar/                           Menu bar title view, popover and glass panel
  UI/Settings/                          Settings window
Sources/PlaybackHelper/                 Helper that reads Music.app playback state

Tests/AppleMenubarLyricsTests/          Unit and opt-in integration tests
Resources/                              App icon and DMG install guide
scripts/run.sh                          Release build and direct launch
scripts/package-app.sh                  Local app bundle packaging
scripts/create-release-artifacts.sh     Universal ZIP and DMG creation
.github/workflows/release.yml           Tag-triggered GitHub Release workflow
```

## Known Limitations

- Apple does not provide lyrics content through a supported public MusicKit API.
- The private cache schema and JSON fields may change without notice.
- Lyrics cannot appear until Music.app has downloaded the matching response.
- A cache miss is not automatically fetched by this app; it only rescans locally.
- Status bar items cannot use the application-menu area to the left of a MacBook
  notch; with many menu bar icons, macOS may hide the lyrics item behind the notch
  or move it into the menu bar's overflow.
- Aligned pronunciation only applies when a line has one syllable per sung
  character or word; other lines fall back to a separate row.
- The app bundle is ad-hoc signed for local use, not notarized for distribution.

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md)
for development and test expectations.

## License And Disclaimer

The source code is available under the [MIT License](LICENSE).

Lyrics and related metadata remain the property of their respective rights
holders and are not licensed by this repository. This project is not affiliated
with, endorsed by, or sponsored by Apple Inc. Apple Music is a trademark of
Apple Inc.
