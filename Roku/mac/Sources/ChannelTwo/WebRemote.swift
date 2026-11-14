import Foundation

/// A phone-friendly remote control for the broadcast, served from the same port as the stream.
///
/// | Method | Path         | Effect                                              |
/// |--------|--------------|-----------------------------------------------------|
/// | GET    | `/`          | The remote page                                     |
/// | GET    | `/current`   | `{"name", "title", "position", "duration", "epoch", "video", "audio"}` |
/// | POST   | `/next`      | Next file                                           |
/// | POST   | `/previous`  | Previous file                                       |
/// | POST   | `/forward`   | Seek +60s (moves on to the next file past the end)  |
/// | POST   | `/back`      | Seek −60s (stops at the start)                      |
///
/// The Roku app polls `/current` too: it re-tunes whenever `epoch` changes (which happens on
/// every jump or seek), and shows `title` when OK is pressed on the Roku remote.
enum WebRemote {
    typealias Response = (status: String, type: String, body: Data)

    /// Returns nil for paths that aren't part of the remote. Called off the main thread.
    static func respond(method: String, path: String, broadcaster: Broadcaster) -> Response? {
        let actions: [String: (Broadcaster) -> Void] = [
            "/next": { $0.skip() },
            "/previous": { $0.previous() },
            "/forward": { $0.seek(by: 60) },
            "/back": { $0.seek(by: -60) },
        ]

        switch path {
        case "/", "/index.html":
            guard method == "GET" || method == "HEAD" else { return nil }
            return ("200 OK", "text/html; charset=utf-8", method == "HEAD" ? Data() : Data(page.utf8))
        case "/current":
            guard method == "GET" else { return nil }
            let state: [String: Any] = DispatchQueue.main.sync {
                var state: [String: Any] = [
                    "name": broadcaster.currentName ?? "",
                    "title": ((broadcaster.currentName ?? "") as NSString).deletingPathExtension,
                    "epoch": broadcaster.epoch,
                    "video": broadcaster.videoNumber,
                    "audio": broadcaster.audioTrackNames,
                    "position": broadcaster.position.rounded(),
                ]
                if let duration = broadcaster.duration { state["duration"] = duration.rounded() }
                return state
            }
            return ("200 OK", "application/json", (try? JSONSerialization.data(withJSONObject: state)) ?? Data("{}".utf8))
        default:
            guard let action = actions[path] else { return nil }
            guard method == "POST" else {
                return ("405 Method Not Allowed", "text/plain", Data("Use POST\n".utf8))
            }
            DispatchQueue.main.sync { action(broadcaster) }
            return ("200 OK", "application/json", Data("{\"ok\":true}".utf8))
        }
    }

    private static let page = """
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, user-scalable=no">
<meta name="apple-mobile-web-app-capable" content="yes">
<title>Channel Two Remote</title>
<style>
  :root { color-scheme: dark; }
  * { box-sizing: border-box; }
  html, body { height: 100%; margin: 0; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
    background: #0b0b10; color: #eaeaf0;
    display: flex; flex-direction: column; align-items: center; justify-content: center;
    padding: 24px; gap: 28px;
    -webkit-user-select: none; user-select: none;
  }
  h1 { font-size: 0.95rem; font-weight: 500; letter-spacing: .08em;
       text-transform: uppercase; opacity: .55; margin: 0; }
  #now { text-align: center; max-width: 28rem; }
  #current { font-size: 1.05rem; line-height: 1.4; opacity: .85; word-break: break-all; min-height: 1.5em; }
  #time { font-size: .9rem; opacity: .5; margin-top: 6px; min-height: 1.3em; font-variant-numeric: tabular-nums; }
  .row { display: flex; gap: 14px; flex-wrap: wrap; justify-content: center; }
  button {
    font: inherit; font-size: 1.3rem; font-weight: 600;
    padding: 22px 36px; min-width: 180px;
    border: none; border-radius: 18px; cursor: pointer;
    color: white; background: #2563eb;
    -webkit-tap-highlight-color: transparent;
    transition: transform .08s ease, background .15s ease, opacity .15s ease;
  }
  button.secondary { background: #2a2a35; }
  button:active { transform: scale(0.96); }
  button:disabled { opacity: .5; }
  footer { font-size: .75rem; opacity: .35; text-align: center; min-height: 1.2em; }
</style>
</head>
<body>
  <h1>Channel Two</h1>
  <div id="now">
    <div id="current">…</div>
    <div id="time"></div>
  </div>
  <div class="row">
    <button id="back" class="secondary">−1 min</button>
    <button id="fwd" class="secondary">+1 min</button>
  </div>
  <div class="row">
    <button id="prev">Previous Video</button>
    <button id="next">Next Video</button>
  </div>
  <footer id="status"></footer>
<script>
  const $ = id => document.getElementById(id);
  const hint = 'Changes take a few seconds to reach the TV.';

  function clock(s) {
    s = Math.max(0, Math.round(s));
    const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), sec = String(s % 60).padStart(2, '0');
    return h ? h + ':' + String(m).padStart(2, '0') + ':' + sec : m + ':' + sec;
  }
  async function refresh() {
    try {
      const r = await fetch('/current', { cache: 'no-store' });
      const j = await r.json();
      $('current').textContent = j.name || '—';
      $('time').textContent = !j.name ? '' :
        clock(j.position) + (j.duration ? ' / ' + clock(j.duration) : '');
      $('status').textContent = hint;
    } catch (e) {
      $('status').textContent = 'Not broadcasting';
    }
  }
  async function hit(path, btn) {
    btn.disabled = true;
    try {
      await fetch(path, { method: 'POST', cache: 'no-store' });
      setTimeout(refresh, 250);
    } catch (e) {
      $('status').textContent = 'Failed';
    } finally {
      setTimeout(() => btn.disabled = false, 200);
    }
  }
  for (const [id, path] of [['next', '/next'], ['prev', '/previous'], ['back', '/back'], ['fwd', '/forward']]) {
    $(id).addEventListener('click', () => hit(path, $(id)));
  }
  refresh();
  setInterval(refresh, 3000);
</script>
</body>
</html>
"""
}
