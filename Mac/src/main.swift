import Cocoa
import AVKit
import AVFoundation
import Network

let VIDEO_EXTENSIONS: Set<String> = [
    "mp4", "m4v", "mov", "qt", "avi", "mkv", "webm",
    "mpg", "mpeg", "mts", "m2ts", "wmv", "flv", "3gp"
]

final class WebRemote {
    let port: NWEndpoint.Port
    var listener: NWListener?
    var onNext: () -> Void = {}
    var onPrevious: () -> Void = {}
    var onTogglePlay: () -> Void = {}
    var onSeek: (Double) -> Void = { _ in }
    var currentName: () -> String? = { nil }

    init(port: UInt16) {
        self.port = NWEndpoint.Port(rawValue: port)!
    }

    func start() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params, on: port)
            l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            l.stateUpdateHandler = { state in
                if case .failed(let err) = state {
                    NSLog("WebRemote listener failed: \(err)")
                }
            }
            l.start(queue: .main)
            listener = l
            NSLog("WebRemote listening on port \(port.rawValue)")
        } catch {
            NSLog("WebRemote failed to start on port \(port.rawValue): \(error)")
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .main)
        receive(conn: conn, accumulated: Data())
    }

    private func receive(conn: NWConnection, accumulated: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, _ in
            guard let self else { conn.cancel(); return }
            var buf = accumulated
            if let data = data { buf.append(data) }
            if buf.range(of: Data("\r\n\r\n".utf8)) != nil {
                let head = String(data: buf, encoding: .utf8) ?? ""
                self.respond(to: head, on: conn)
            } else if isComplete || buf.count > 16384 {
                conn.cancel()
            } else {
                self.receive(conn: conn, accumulated: buf)
            }
        }
    }

    private func respond(to request: String, on conn: NWConnection) {
        let firstLine = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        let path = parts.count > 1 ? String(parts[1]) : "/"
        let route = path.split(separator: "?").first.map(String.init) ?? "/"

        var status = "200 OK"
        var contentType = "text/html; charset=utf-8"
        var body = Data()

        switch route {
        case "/", "/index.html":
            body = Data(htmlPage().utf8)
        case "/next":
            DispatchQueue.main.async { self.onNext() }
            contentType = "application/json"
            body = Data("{\"ok\":true}".utf8)
        case "/previous":
            DispatchQueue.main.async { self.onPrevious() }
            contentType = "application/json"
            body = Data("{\"ok\":true}".utf8)
        case "/playpause":
            DispatchQueue.main.async { self.onTogglePlay() }
            contentType = "application/json"
            body = Data("{\"ok\":true}".utf8)
        case "/forward":
            DispatchQueue.main.async { self.onSeek(60) }
            contentType = "application/json"
            body = Data("{\"ok\":true}".utf8)
        case "/back":
            DispatchQueue.main.async { self.onSeek(-60) }
            contentType = "application/json"
            body = Data("{\"ok\":true}".utf8)
        case "/current":
            let raw = currentName() ?? ""
            let escaped = raw
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            contentType = "application/json"
            body = Data("{\"name\":\"\(escaped)\"}".utf8)
        default:
            status = "404 Not Found"
            contentType = "text/plain; charset=utf-8"
            body = Data("Not found".utf8)
        }

        let headers =
            "HTTP/1.1 \(status)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n"
        var response = Data(headers.utf8)
        response.append(body)
        conn.send(content: response, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func htmlPage() -> String {
        return """
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, user-scalable=no">
<meta name="apple-mobile-web-app-capable" content="yes">
<title>Channel Too Remote</title>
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
  #current {
    font-size: 1.05rem; line-height: 1.4; opacity: .85;
    text-align: center; word-break: break-all; min-height: 1.5em;
    max-width: 28rem;
  }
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
  footer { font-size: .75rem; opacity: .35; }
</style>
</head>
<body>
  <h1>Channel Too</h1>
  <div id="current">…</div>
  <div class="row">
    <button id="back" class="secondary">−1 min</button>
    <button id="fwd" class="secondary">+1 min</button>
  </div>
  <div class="row">
    <button id="prev">Previous Video</button>
    <button id="next">Next Video</button>
  </div>
  <div class="row">
    <button id="pp" class="secondary">Play / Pause</button>
  </div>
  <footer id="status"></footer>
<script>
  const cur = document.getElementById('current');
  const status = document.getElementById('status');
  const next = document.getElementById('next');
  const prev = document.getElementById('prev');
  const pp = document.getElementById('pp');
  const back = document.getElementById('back');
  const fwd = document.getElementById('fwd');

  async function refresh() {
    try {
      const r = await fetch('/current', { cache: 'no-store' });
      const j = await r.json();
      cur.textContent = j.name || '—';
      status.textContent = '';
    } catch (e) {
      status.textContent = 'offline';
    }
  }
  async function hit(path, btn) {
    btn.disabled = true;
    try {
      await fetch(path, { method: 'POST', cache: 'no-store' });
      setTimeout(refresh, 250);
    } catch (e) {
      status.textContent = 'failed';
    } finally {
      setTimeout(() => btn.disabled = false, 200);
    }
  }
  next.addEventListener('click', () => hit('/next', next));
  prev.addEventListener('click', () => hit('/previous', prev));
  pp.addEventListener('click', () => hit('/playpause', pp));
  back.addEventListener('click', () => hit('/back', back));
  fwd.addEventListener('click', () => hit('/forward', fwd));
  refresh();
  setInterval(refresh, 3000);
</script>
</body>
</html>
"""
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var playerView: AVPlayerView!
    var player: AVPlayer!
    var videoFiles: [URL] = []
    var shuffleQueue: [URL] = []
    var history: [URL] = []
    var historyIndex: Int = -1
    let maxHistory = 200
    var currentURL: URL?
    var folderURLs: [URL] = []
    var remote: WebRemote?
    var timeLabel: NSTextField!
    var titleLabel: NSTextField!
    var timeObserverToken: Any?
    var statusObservation: NSKeyValueObservation?
    var watchdogTimer: Timer?
    var consecutiveFailures = 0
    var pendingSkip = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        startRemote()

        let bookmarks = UserDefaults.standard.array(forKey: "folderBookmarks") as? [Data] ?? []
        var resolved: [URL] = []
        for data in bookmarks {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), url.startAccessingSecurityScopedResource() {
                resolved.append(url)
            }
        }
        if !resolved.isEmpty {
            loadFolders(resolved)
            return
        }
        DispatchQueue.main.async { self.chooseFolder() }
    }

    func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu(title: "Channel Too")
        appMenu.addItem(withTitle: "About Channel Too",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Hide", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit",
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Choose Folders…",
                         action: #selector(chooseFolder),
                         keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Reveal Current Video in Finder",
                         action: #selector(revealCurrent),
                         keyEquivalent: "r")
        fileItem.submenu = fileMenu

        let playItem = NSMenuItem()
        mainMenu.addItem(playItem)
        let playMenu = NSMenu(title: "Playback")
        playMenu.addItem(withTitle: "Next Random Video",
                         action: #selector(nextVideo),
                         keyEquivalent: "n")
        playMenu.addItem(withTitle: "Previous Video",
                         action: #selector(previousVideo),
                         keyEquivalent: "N")
        playMenu.addItem(withTitle: "Play / Pause",
                         action: #selector(togglePlay),
                         keyEquivalent: " ")
        playMenu.addItem(NSMenuItem.separator())
        playMenu.addItem(withTitle: "Toggle Fullscreen",
                         action: #selector(toggleFullscreen),
                         keyEquivalent: "f")
        playItem.submenu = playMenu

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize",
                           action: #selector(NSWindow.performMiniaturize(_:)),
                           keyEquivalent: "m")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 576),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Channel Too"
        window.center()
        window.setFrameAutosaveName("MainWindow")
        window.collectionBehavior.insert(.fullScreenPrimary)

        player = AVPlayer()
        playerView = AVPlayerView(frame: window.contentView!.bounds)
        playerView.autoresizingMask = [.width, .height]
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.allowsPictureInPicturePlayback = true
        playerView.showsFullScreenToggleButton = true

        window.contentView?.addSubview(playerView)

        func makeBadge() -> NSView {
            let v = NSView()
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            v.layer?.cornerRadius = 8
            v.translatesAutoresizingMaskIntoConstraints = false
            return v
        }
        func makeLabel() -> NSTextField {
            let l = NSTextField(labelWithString: "")
            l.font = NSFont.monospacedDigitSystemFont(ofSize: 18, weight: .semibold)
            l.textColor = .white
            l.translatesAutoresizingMaskIntoConstraints = false
            return l
        }

        let timeBadge = makeBadge()
        timeLabel = makeLabel()
        timeBadge.addSubview(timeLabel)

        let titleBadge = makeBadge()
        titleLabel = makeLabel()
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleBadge.addSubview(titleLabel)

        window.contentView?.addSubview(timeBadge)
        window.contentView?.addSubview(titleBadge)
        guard let content = window.contentView else { return }

        let titleHugging = titleLabel.contentHuggingPriority(for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(titleHugging, for: .horizontal)

        NSLayoutConstraint.activate([
            timeLabel.topAnchor.constraint(equalTo: timeBadge.topAnchor, constant: 6),
            timeLabel.bottomAnchor.constraint(equalTo: timeBadge.bottomAnchor, constant: -6),
            timeLabel.leadingAnchor.constraint(equalTo: timeBadge.leadingAnchor, constant: 12),
            timeLabel.trailingAnchor.constraint(equalTo: timeBadge.trailingAnchor, constant: -12),
            timeBadge.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            timeBadge.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),

            titleLabel.topAnchor.constraint(equalTo: titleBadge.topAnchor, constant: 6),
            titleLabel.bottomAnchor.constraint(equalTo: titleBadge.bottomAnchor, constant: -6),
            titleLabel.leadingAnchor.constraint(equalTo: titleBadge.leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: titleBadge.trailingAnchor, constant: -12),
            titleBadge.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            titleBadge.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            titleBadge.trailingAnchor.constraint(lessThanOrEqualTo: timeBadge.leadingAnchor, constant: -12),
        ])

        let interval = CMTime(value: 1, timescale: 2)
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: interval, queue: .main
        ) { [weak self] _ in
            self?.updateTimeLabel()
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        NotificationCenter.default.addObserver(
            self, selector: #selector(playerDidFinish),
            name: .AVPlayerItemDidPlayToEndTime, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(playerDidFail),
            name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
    }

    @objc func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose one or more folders containing videos (⌘-click to select multiple)"
        panel.prompt = "Use Folders"

        let response = panel.runModal()
        guard response == .OK, !panel.urls.isEmpty else { return }

        var bookmarks: [Data] = []
        for url in panel.urls {
            if let bookmark = try? url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                bookmarks.append(bookmark)
            }
            _ = url.startAccessingSecurityScopedResource()
        }
        UserDefaults.standard.set(bookmarks, forKey: "folderBookmarks")
        loadFolders(panel.urls)
    }

    func loadFolders(_ urls: [URL]) {
        // Release scoped access for any previously held folders we're replacing.
        for old in folderURLs where !urls.contains(old) {
            old.stopAccessingSecurityScopedResource()
        }
        folderURLs = urls

        var seen = Set<URL>()
        var all: [URL] = []
        for folder in urls {
            for file in scanFolder(folder) {
                let resolved = file.resolvingSymlinksInPath()
                if seen.insert(resolved).inserted {
                    all.append(file)
                }
            }
        }
        videoFiles = all
        shuffleQueue.removeAll()
        consecutiveFailures = 0
        pendingSkip = false

        if videoFiles.isEmpty {
            let names = urls.map { "“\($0.lastPathComponent)”" }.joined(separator: ", ")
            let alert = NSAlert()
            alert.messageText = "No videos found"
            alert.informativeText = "\(names) contained no recognized video files. " +
                "Supported extensions: \(VIDEO_EXTENSIONS.sorted().joined(separator: ", "))."
            alert.addButton(withTitle: "Choose Other Folders")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                chooseFolder()
            }
            return
        }
        nextVideo()
    }

    func scanFolder(_ url: URL) -> [URL] {
        var results: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if VIDEO_EXTENSIONS.contains(ext) {
                if let vals = try? fileURL.resourceValues(forKeys: Set(keys)),
                   vals.isRegularFile == true {
                    results.append(fileURL)
                }
            }
        }
        return results
    }

    @objc func nextVideo() {
        guard !videoFiles.isEmpty else { return }

        // If we've gone back in history, "next" replays the forward path first.
        if historyIndex >= 0 && historyIndex < history.count - 1 {
            historyIndex += 1
            play(url: history[historyIndex])
            return
        }

        if shuffleQueue.isEmpty {
            shuffleQueue = videoFiles.shuffled()
            // Avoid immediate repeat when re-shuffling.
            if shuffleQueue.count > 1, let last = currentURL, shuffleQueue.last == last {
                shuffleQueue.swapAt(0, shuffleQueue.count - 1)
            }
        }
        let next = shuffleQueue.removeLast()
        history.append(next)
        if history.count > maxHistory {
            let trim = history.count - maxHistory
            history.removeFirst(trim)
        }
        historyIndex = history.count - 1
        play(url: next)
    }

    @objc func previousVideo() {
        guard historyIndex > 0 else {
            NSSound.beep()
            return
        }
        historyIndex -= 1
        play(url: history[historyIndex])
    }

    func play(url: URL) {
        currentURL = url
        pendingSkip = false
        let item = AVPlayerItem(url: url)

        // Watch the item's status so unknown/malformed files are detected and skipped.
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            DispatchQueue.main.async { self?.itemStatusChanged(item) }
        }

        player.replaceCurrentItem(with: item)
        player.play()
        window.title = url.lastPathComponent
        timeLabel?.stringValue = ""
        titleLabel?.stringValue = displayTitle(for: url)

        // If the item never becomes ready (AVFoundation can stall on a corrupt
        // file without ever reporting failure), skip it after a timeout.
        watchdogTimer?.invalidate()
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self, weak item] _ in
            guard let self, let item,
                  item === self.player.currentItem,
                  item.status != .readyToPlay else { return }
            NSLog("Timed out waiting for \(url.lastPathComponent) to become ready; skipping")
            self.skipUnplayableVideo()
        }
    }

    func itemStatusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            consecutiveFailures = 0
            watchdogTimer?.invalidate()
            watchdogTimer = nil
        case .failed:
            NSLog("Cannot play \(currentURL?.lastPathComponent ?? "?"): " +
                  (item.error?.localizedDescription ?? "unknown error"))
            skipUnplayableVideo()
        default:
            break
        }
    }

    func skipUnplayableVideo() {
        guard !pendingSkip else { return }
        pendingSkip = true
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        statusObservation = nil

        consecutiveFailures += 1
        if consecutiveFailures >= videoFiles.count {
            // Every video in the pool failed in a row — stop instead of looping forever.
            consecutiveFailures = 0
            currentURL = nil
            player.replaceCurrentItem(with: nil)
            window.title = "Channel Too"
            timeLabel?.stringValue = ""
            titleLabel?.stringValue = ""
            let alert = NSAlert()
            alert.messageText = "Playback failed"
            alert.informativeText = "None of the videos could be played. " +
                "They may be in unsupported formats or corrupted."
            alert.addButton(withTitle: "Choose Other Folders")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                chooseFolder()
            }
            return
        }

        // Brief delay to avoid a tight loop on a folder full of broken files.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.nextVideo()
        }
    }

    func displayTitle(for url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let stripped = base.replacingOccurrences(
            of: #"\s*\([^)]*\)"#,
            with: "",
            options: .regularExpression
        )
        let collapsed = stripped.replacingOccurrences(
            of: #"\s{2,}"#,
            with: " ",
            options: .regularExpression
        )
        return collapsed.trimmingCharacters(in: .whitespaces)
    }

    @objc func playerDidFinish() {
        nextVideo()
    }

    @objc func playerDidFail(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem, item === player.currentItem else { return }
        skipUnplayableVideo()
    }

    @objc func togglePlay() {
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            player.play()
        }
    }

    @objc func toggleFullscreen() {
        window.toggleFullScreen(nil)
    }

    @objc func revealCurrent() {
        guard let url = currentURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func updateTimeLabel() {
        guard let item = player.currentItem else {
            timeLabel.stringValue = ""
            return
        }
        let duration = item.duration
        let current = player.currentTime()
        guard duration.isValid, !duration.isIndefinite, current.isValid else {
            timeLabel.stringValue = ""
            return
        }
        let remaining = max(0, duration.seconds - current.seconds)
        let total = Int(remaining.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        timeLabel.stringValue = h > 0
            ? String(format: "-%d:%02d:%02d", h, m, s)
            : String(format: "-%d:%02d", m, s)
    }

    func startRemote() {
        let r = WebRemote(port: 8888)
        r.onNext = { [weak self] in self?.nextVideo() }
        r.onPrevious = { [weak self] in self?.previousVideo() }
        r.onTogglePlay = { [weak self] in self?.togglePlay() }
        r.onSeek = { [weak self] seconds in self?.seek(bySeconds: seconds) }
        r.currentName = { [weak self] in self?.currentURL?.lastPathComponent }
        r.start()
        remote = r
    }

    func seek(bySeconds delta: Double) {
        guard let item = player.currentItem else { return }
        let current = player.currentTime()
        guard current.isValid else { return }
        let target = current.seconds + delta

        if delta > 0 {
            let duration = item.duration
            if duration.isValid, !duration.isIndefinite, target >= duration.seconds {
                nextVideo()
                return
            }
        }
        let clamped = max(0, target)
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        for url in folderURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
