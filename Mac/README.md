# Channel Too

A native macOS app that turns your video collection into a TV channel: point it at one or more folders and it continuously plays random videos from them, complete with a phone-friendly web remote so you can skip around from the couch. Mostly AI-generated, except for the mistakes -- those are mine.

Why is it called Channel Too? It was inspired by my other similar project, [Channel Two](https://github.com/cfinke/Channel-Two), which does a similar thing but inside a Web browser.

## Features

- **Shuffle playback** across any number of folders (scanned recursively). Every video plays once per shuffle pass before anything repeats, and back-to-back repeats are avoided.
- **Browser-style history** — go back to the previous video and forward again, up to 200 entries deep.
- **On-screen overlays** — the current title (bottom-left) and a time-remaining countdown (bottom-right).
- **Web remote** — a mobile-friendly control page served on your LAN at port 8888.
- **Resilient playback** — unplayable or corrupt files are skipped automatically instead of stalling the channel.

## Requirements

- macOS with the system Swift toolchain (`swiftc`) installed — Xcode or the Command Line Tools (`xcode-select --install`). No Xcode project or SwiftPM setup is needed.

## Building

```bash
./build.sh
```

This compiles `src/main.swift` and produces `Channel Too.app` in the `build/` folder, ad-hoc codesigned so folder permissions (security-scoped bookmarks) persist across launches.

## Running

```bash
open "build/Channel Too.app"

1. On first launch, choose one or more folders of videos (**⌘O** to change them later). Your selection is remembered between launches.
2. Playback starts immediately and never stops — when a video ends, a random one from the pool plays next.
3. macOS may ask to allow incoming network connections on first launch — allow this so the web remote works. (If it was silently blocked, enable it under System Settings → Network → Firewall → Options.)

Supported formats (matched by extension): `mp4, m4v, mov, qt, avi, mkv, webm, mpg, mpeg, mts, m2ts, wmv, flv, 3gp`. Hidden files and package contents are skipped.

## Keyboard shortcuts

| Shortcut | Action |
|----------|--------|
| ⌘O | Choose folders… |
| ⌘N | Next random video |
| ⌘⇧N | Previous video |
| Space | Play / Pause |
| ⌘F | Toggle fullscreen |
| ⌘R | Reveal current video in Finder |
| ⌘Q | Quit |

## Web remote

While the app is running, open `http://<your-mac's-hostname>.local:8888` on any phone or computer on the same network (find your hostname in System Settings → General → Sharing → Local Hostname). The page shows the current video's name and has buttons for next, previous, play/pause, and ±60-second seeking.

The underlying endpoints, if you want to script it:

| Method | Path        | Effect |
|--------|-------------|--------|
| GET    | `/`         | The HTML remote page |
| GET    | `/current`  | `{"name": "<filename>"}` |
| POST   | `/next`     | Next video |
| POST   | `/previous` | Previous video |
| POST   | `/playpause`| Toggle play/pause |
| POST   | `/back`     | Seek −60s |
| POST   | `/forward`  | Seek +60s (advances to the next video if seeking past the end) |

> **Note:** The remote has no authentication and a deliberately minimal HTTP server — anyone on your LAN can control playback. It's meant for home use; don't expose port 8888 to the internet.

## Project layout

All application code lives in a single file, `src/main.swift` — an HTTP server class (`WebRemote`), the app delegate that owns the player window and playback logic, and the app entrypoint. See `CLAUDE.md` for a more detailed architecture walkthrough.
