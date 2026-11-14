# Channel Two

A private TV channel for your home network.

- **`mac/`** – a Mac app that plays a list of video files, in order and on a loop, as a
  live stream on a port you choose.
- **`roku/`** – a Roku app that tunes in to that stream automatically.

## Mac app

Requires ffmpeg (`brew install ffmpeg`) and the Swift toolchain (Xcode or the Command Line Tools).

```sh
mac/build.sh
open "mac/build/Channel Two.app"
```

Drop video files or folders into the window and click **Start Broadcasting**. The stream is
served at `http://<your-mac>:8765/stream.m3u8` (HLS; the port is configurable). Double-click
a file to jump to it; drag to reorder.

The app remembers which file was playing and how far into it, and picks up from there the
next time you start broadcasting, including after quitting and reopening it. Double-click a
file before starting to begin with that one, from its beginning, instead.

Tick **Shuffle** to play in a random order instead: the playlist is shuffled in place and
plays through in that order, then is shuffled again each time it reaches the end. If you
tick it during a broadcast, the file that's playing moves to the top and the shuffled files
follow it. Untick it to put the playlist back in its original order.

The first time, macOS asks whether to allow local network access and incoming connections.
Allow both, or the Roku can't reach the stream.

There is also a windowless mode:

```sh
"mac/build/Channel Two.app/Contents/MacOS/ChannelTwo" --headless [--port 8765] [--roku 192.168.1.50] [--shuffle] file-or-folder…
```

## Web remote

While it's broadcasting, the Mac app also serves a phone-friendly remote on the same port:
open `http://<your-mac>:8765/` (the address is shown in the window as **Remote**) on any
device on your network. It shows what's playing and has buttons for next, previous,
and ±1 minute. The remote controls the broadcast itself, so every viewer sees the change.

When the broadcast jumps somewhere else (next, previous, ±1 minute), the Roku app notices
within a second or so and tunes in afresh, rather than playing out what was left of the old
stream. (Other HLS players just follow the stream, and catch up some seconds later.)

The endpoints, if you want to script it:

| Method | Path         | Effect |
|--------|--------------|--------|
| GET    | `/`          | The remote page |
| GET    | `/current`   | `{"name": "<filename>", "title": "<filename without extension>", "position": 83, "duration": 1320, "epoch": 1794622001, "audio": []}` (times in seconds; `audio` names the audio tracks when there's a choice; `epoch` changes whenever the broadcast jumps) |
| POST   | `/next`      | Next file |
| POST   | `/previous`  | Previous file in the playlist |
| POST   | `/back`      | Seek −60s (stops at the start of the file) |
| POST   | `/forward`   | Seek +60s (moves on to the next file if that's past the end) |

There's no authentication: anyone on your network can use the remote, so don't expose the
port to the internet.

## Roku app

1. Put the Roku in developer mode: on the remote press Home ×3, Up ×2, Right, Left, Right,
   Left, Right, then follow the prompts and choose a password.
2. Install the app:

   ```sh
   roku/deploy.sh <roku-ip> <developer-password>
   ```

"Channel Two" then appears on the Roku home screen.

Press **OK**, an arrow, play/pause, fast-forward or rewind on the Roku remote while watching to see the title of what's playing and a
progress bar, with the time elapsed and the time remaining, for a few seconds.

### Audio tracks

When a file has more than one audio track (a film with a commentary, say), the Mac app
broadcasts all of them and each Roku chooses its own. The bar that **OK** brings up shows the
current track, like `Audio:  <  English  >`; while it's up, press left or right to switch.
(**\*** also lists the tracks: pick one with up/down and press **OK**.)
Tracks are named by their title in the file, or failing that their language; tracks that
would share a name are numbered ("English #1", "English #2"). If the file's name includes
"(Commentary)" and its second track has no title of its own (or just the same one as the
first track), that track is named "Commentary".

The choice lasts for that video (including through skips within it), and every new video
starts on its default track. To make sure of that, and because the tracks on offer are fixed
while a player stays tuned in, the Roku tunes in afresh, with a few seconds' pause, at the
start of any video with a choice of tracks and when leaving one; ordinary one-track videos
still follow each other without a break.

## How the Roku finds the stream

- **Opened on the Roku:** the app asks the network where the broadcast is (UDP port 48765)
  and the Mac app answers with the stream URL. If nothing is broadcasting yet it keeps
  looking, and it starts playing as soon as a broadcast begins.
- **From the Mac:** **Tune In** (or "Tune in when broadcasting starts") opens the app on the
  Roku and points it straight at the stream, using the Roku's External Control Protocol.

Every file is converted on the fly to 1080p H.264 with stereo AAC audio, so mixed formats
play back as one continuous stream. Viewers are a few seconds behind the Mac.
