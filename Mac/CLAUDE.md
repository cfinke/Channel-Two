# Channel Too

A native macOS app that continuously plays random videos from one or more chosen folders, with a phone-friendly web remote.

## Build & run

```bash
./build.sh                    # produces "Channel Too.app" in build/ (gitignored)
open "build/Channel Too.app"
```

Builds with the system Swift toolchain (`swiftc`, no Xcode project, no SwiftPM). Ad-hoc codesigned at the end of `build.sh` so security-scoped bookmarks work.

- Executable name: `ChannelToo` (no space)
- Bundle: `Channel Too.app` (with space — Finder display)
- Bundle id: `com.local.channeltoo`
- All Swift code lives in a single file: `src/main.swift`

## Architecture

`src/main.swift` contains two classes plus the app entrypoint:

- `WebRemote` — HTTP server on port 8888 built on `Network.framework` (`NWListener`). Hand-parses minimal HTTP request headers, serves a single HTML page plus JSON endpoints. Callbacks (`onNext`, `onPrevious`, `onTogglePlay`, `onSeek`, `currentName`) are wired by the app delegate.
- `AppDelegate` — owns the `NSWindow`, `AVPlayer`/`AVPlayerView`, menu bar, badge overlays, folder list, shuffle queue, and playback history. Periodic time observer drives the countdown.
- Entry point at bottom of file constructs `NSApplication.shared`, sets the delegate, and runs the app loop.

### Folder selection
Multi-folder picker (`NSOpenPanel` with `allowsMultipleSelection = true`). Each chosen folder is stored as a security-scoped bookmark in `UserDefaults` under the key `folderBookmarks` (array of `Data`). On launch, bookmarks are resolved and `startAccessingSecurityScopedResource()` is called on each before scanning.

### Playback model
- `videoFiles`: pooled, de-duplicated list across all folders.
- `shuffleQueue`: current shuffle pass; refills from `videoFiles.shuffled()` when empty, with a swap to avoid immediate repeats.
- `history` + `historyIndex`: 200-entry browser-style back/forward stack. `nextVideo()` advances through forward history first if present, otherwise pulls from `shuffleQueue` and appends. `previousVideo()` walks `historyIndex` backward; beeps at start.
- `play(url:)` is the single place that swaps the `AVPlayerItem`, updates the window title, the bottom-left title badge, and clears the time badge. It also KVO-observes the new item's `status` and starts a 10s readiness watchdog timer.
- Failure handling: unplayable files (unknown format, malformed, or never become ready) are skipped via `skipUnplayableVideo()` — triggered by item `status == .failed`, the watchdog timeout, or `AVPlayerItemFailedToPlayToEndTime`. Skips happen after a 0.3s delay; `pendingSkip` dedupes multiple failure signals for the same item. A consecutive-failure counter (reset on `.readyToPlay`) stops with an alert instead of looping forever if every video in the pool fails.

### Overlays
Two rounded translucent badges added as siblings of the `AVPlayerView` inside `contentView`, positioned with Auto Layout:
- Bottom-right: countdown like `-1:23` or `-1:02:45` (monospaced digits, updates every 0.5s via `addPeriodicTimeObserver`).
- Bottom-left: title from `displayTitle(for:)` — filename minus extension, with `\s*\([^)]*\)` stripped (parenthesized metadata) and whitespace collapsed. Truncates with ellipsis if it would meet the countdown.

### Web remote endpoints (port 8888)

| Method | Path        | Effect |
|--------|-------------|--------|
| GET    | `/`         | Mobile-friendly HTML remote |
| GET    | `/current`  | `{"name": "<filename>"}` (raw filename, not stripped) |
| POST   | `/next`     | Next video |
| POST   | `/previous` | Previous video |
| POST   | `/playpause`| Toggle play/pause |
| POST   | `/forward`  | Seek +60s; advances to next video if past end |
| POST   | `/back`     | Seek −60s; clamps at 0 |

The HTML page polls `/current` every 3s and after each action.

## Keyboard shortcuts

| Shortcut | Action |
|----------|--------|
| ⌘O | Choose folders… |
| ⌘N | Next random video |
| ⌘⇧N | Previous video |
| Space | Play / Pause |
| ⌘F | Toggle fullscreen |
| ⌘R | Reveal current in Finder |
| ⌘Q | Quit |

## Operational notes

- **Bonjour hostname**: as of the last session this machine's `LocalHostName` was `BlackMac`, so the remote URL is `http://blackmac.local:8888`. The user wanted `mediaserver.local:8888`; they need to either set it in System Settings → General → Sharing → Local Hostname, or run `sudo scutil --set LocalHostName mediaserver`. Not yet done.
- **Firewall**: first launch typically prompts to allow incoming connections — required for the web remote. If silently blocked, allow in System Settings → Network → Firewall → Options.
- **Supported extensions**: `mp4, m4v, mov, qt, avi, mkv, webm, mpg, mpeg, mts, m2ts, wmv, flv, 3gp` (folder scan is recursive, skips hidden files and package descendants).
- **Bookmark format**: stored as an array under `folderBookmarks`. Older single-bookmark format under `folderBookmark` is not migrated.
- **No App Sandbox / entitlements file** — keeps things simple but means the app can't be distributed via the Mac App Store as-is.

## Things deliberately not built

- No persistent playback position across launches.
- No video transcoding / format detection beyond extension matching.
- No authentication on the web remote — anyone on the LAN can advance videos.
- HTTP parser is intentionally minimal (no `Content-Length` handling for request bodies, no keep-alive). Adequate for LAN remote use; don't expose to the public internet.
