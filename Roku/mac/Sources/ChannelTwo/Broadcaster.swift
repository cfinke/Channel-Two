import Foundation
import Combine

struct PlaylistItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
}

/// One of a file's audio tracks, as offered to viewers.
struct AudioTrack: Equatable {
    let name: String
    /// The file's language tag for the track ("eng"), if it has one.
    let language: String?
}

/// What ffprobe says about a file.
struct MediaInfo {
    var hasVideo = false
    var audio: [AudioTrack] = []
    var duration: Double?
}

/// Owns the playlist and the broadcast: runs ffmpeg file-by-file into one
/// continuous live HLS stream, and serves it over HTTP.
///
/// All state is touched on the main thread only.
final class Broadcaster: ObservableObject {
    static let shared = Broadcaster()
    static let playlistName = "stream.m3u8"
    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "ts", "m2ts", "mts", "mpg", "mpeg", "wmv", "flv", "3gp",
    ]

    /// The files in the order they play. With shuffle on, this is the shuffled order.
    @Published var playlist: [PlaylistItem] = [] { didSet { playlistChanged() } }
    /// Plays the playlist in a random order, reshuffled each time it has played all the way through.
    @Published var shuffle = false { didSet { shuffleChanged(from: oldValue) } }
    /// The playlist's own order, kept while shuffle is on so it can be put back.
    private var unshuffled: [PlaylistItem] = []
    /// False while saved settings are being read back in, when nothing should react to them changing.
    private var isLoaded = false
    /// Rows selected in the window. (Kept here because SwiftUI's @State needs full Xcode to compile.)
    @Published var selection = Set<UUID>()
    @Published private(set) var currentID: UUID?
    @Published private(set) var isBroadcasting = false
    @Published private(set) var status = "Not broadcasting"
    @Published var port: Int { didSet { defaults.set(port, forKey: "port") } }
    @Published var autoTune: Bool { didSet { defaults.set(autoTune, forKey: "autoTune") } }
    @Published var rokuAddress: String { didSet { defaults.set(rokuAddress, forKey: "rokuAddress") } }
    @Published private(set) var rokus: [RokuDevice] = []
    @Published private(set) var rokuMessage = ""
    @Published private(set) var isSearching = false

    /// Headless runs keep their settings separate so they don't disturb the app's saved playlist.
    static var usesSeparateDefaults = false
    private let defaults: UserDefaults
    private let fileManager = FileManager.default
    private let workDir: URL
    private let hlsDir: URL
    private let logFile: URL
    private let server: HTTPServer
    private let responder = DiscoveryResponder(playlistName: Broadcaster.playlistName)
    private let workQueue = DispatchQueue(label: "channeltwo.ffmpeg")

    private var process: Process?
    /// Every ffmpeg that might still be running. Main thread only.
    private static var launched: [Process] = []
    private var generation = 0
    private var currentIndex = 0
    private var pendingJump: Int?
    private var pendingOffset: Double = 0
    private var skipRequested = false
    /// Identifies one ffmpeg run, so callbacks from a superseded run are ignored.
    private var runID = 0
    /// True from `play` until that run's `itemFinished`.
    private var runActive = false
    /// Where in the current file this run started, and when.
    private var startOffset: Double = 0
    private var startedAt: Date?
    private var runStartedSession = false
    /// Seconds of video ffmpeg reads at full speed when a session starts, so viewers can start sooner.
    private static let initialBurst: Double = 6
    private var currentDuration: Double?
    /// Each remote-control change (jump, seek, resume) starts a new "session": a fresh playlist that
    /// holds only the new material, so viewers that re-tune land on it straight away.
    ///
    /// A session also starts when a file's choice of audio tracks differs from the last one's,
    /// because the tracks on offer are fixed for as long as a viewer stays tuned in.
    private var session = 0
    /// The audio tracks viewers can choose between in this session. Empty for ordinary files with
    /// one track (or none), which are broadcast as a single stream with the sound built in.
    private var sessionAudio: [AudioTrack] = []
    /// Counts the videos played, so viewers can tell a new video from a jump within the same one.
    private(set) var videoNumber = 0
    private var isSeeking = false
    private var startNewSession = true
    private var publishedSession = 0
    /// Changes whenever viewers should re-tune. The Roku app polls for it.
    private(set) var epoch = 0
    /// Roughly how far behind the encoder viewers are, in seconds.
    private static let viewerDelay: Double = 6
    private var consecutiveFailures = 0
    private var janitor: Timer?

    private init() {
        defaults = Self.usesSeparateDefaults ? (UserDefaults(suiteName: "local.channeltwo.headless") ?? .standard) : .standard
        workDir = fileManager.temporaryDirectory.appendingPathComponent("ChannelTwo", isDirectory: true)
        hlsDir = workDir.appendingPathComponent("hls", isDirectory: true)
        logFile = workDir.appendingPathComponent("ffmpeg.log")
        server = HTTPServer(root: hlsDir, playlistName: Self.playlistName)

        let savedPort = defaults.integer(forKey: "port")
        port = savedPort == 0 ? 8765 : savedPort
        autoTune = defaults.object(forKey: "autoTune") as? Bool ?? true
        rokuAddress = defaults.string(forKey: "rokuAddress") ?? ""
        playlist = (defaults.stringArray(forKey: "playlist") ?? []).map { PlaylistItem(url: URL(fileURLWithPath: $0)) }
        currentIndex = defaults.integer(forKey: "currentIndex")
        shuffle = defaults.bool(forKey: "shuffle")
        if shuffle {
            // Line the saved original order up with the (shuffled) playlist's items.
            var remaining = playlist
            for path in defaults.stringArray(forKey: "unshuffledPlaylist") ?? [] {
                if let index = remaining.firstIndex(where: { $0.url.path == path }) {
                    unshuffled.append(remaining.remove(at: index))
                }
            }
            unshuffled += remaining
        }
        isLoaded = true
        server.handler = { [weak self] method, path in
            guard let self else { return nil }
            return WebRemote.respond(method: method, path: path, broadcaster: self)
        }
    }

    // MARK: - Playlist

    /// Adds files; folders are searched recursively for video files.
    func add(_ urls: [URL]) {
        var items: [PlaylistItem] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let files = (fileManager.enumerator(at: url, includingPropertiesForKeys: nil,
                                                    options: [.skipsHiddenFiles])?.allObjects as? [URL]) ?? []
                items += files
                    .filter { Self.videoExtensions.contains($0.pathExtension.lowercased()) }
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                    .map { PlaylistItem(url: $0) }
            } else {
                items.append(PlaylistItem(url: url))
            }
        }
        playlist += items
    }

    func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let removingCurrent = currentID.map(ids.contains) ?? false
        playlist.removeAll { ids.contains($0.id) }
        if isBroadcasting {
            if playlist.isEmpty {
                stop(status: "Stopped: the playlist is empty")
            } else if removingCurrent {
                skip()
            }
        }
    }

    /// Plays this item now (or, when not broadcasting, starts with it next time).
    func jump(to id: UUID) {
        guard let index = playlist.firstIndex(where: { $0.id == id }) else { return }
        if isBroadcasting {
            restart(index: index)
        } else {
            currentIndex = index
            defaults.set(index, forKey: "currentIndex")
            // Chosen by hand, so start it from the beginning rather than where it was left.
            defaults.removeObject(forKey: "resumePath")
        }
    }

    /// Remembers which file is playing and how far in, so the next broadcast (after a quit, say)
    /// can pick up from there.
    private func saveResumePoint() {
        guard isBroadcasting, let id = currentID, let item = playlist.first(where: { $0.id == id }) else { return }
        defaults.set(item.url.path, forKey: "resumePath")
        defaults.set(position, forKey: "resumeOffset")
    }

    /// Moves on to the next file.
    func skip() { advance(by: 1) }

    /// Goes back to the file before the current one.
    func previous() { advance(by: -1) }

    private func advance(by delta: Int) {
        guard isBroadcasting, !playlist.isEmpty else { return }
        let count = playlist.count
        if runActive, let pendingJump {
            // Another change is already on its way; count from where that one is headed.
            restart(index: (pendingJump + delta + count) % count)
        } else if let id = currentID, let index = playlist.firstIndex(where: { $0.id == id }) {
            restart(index: delta > 0 ? self.index(after: index) : (index + delta + count) % count)
        } else {
            // The current item was removed, so its successor moved into its slot.
            restart(index: (currentIndex + min(delta, 0) + count) % count)
        }
    }

    /// Jumps forwards or backwards within the current file. Seeking past the end moves on to the next file.
    func seek(by seconds: Double) {
        guard isBroadcasting, let id = currentID,
              let index = playlist.firstIndex(where: { $0.id == id }) else { return }
        // If a seek is already on its way, build on it rather than on the position it's replacing.
        let target = (runActive && pendingJump == index ? pendingOffset : position) + seconds
        if let currentDuration, target >= currentDuration - 1 {
            skip()
        } else {
            isSeeking = true
            restart(index: index, offset: max(0, target))
        }
    }

    /// About how far into the current file viewers are, in seconds.
    var position: Double {
        // Count from what viewers are seeing, which trails what ffmpeg has encoded.
        return max(startOffset, encodedPosition - Self.viewerDelay)
    }

    /// How far into the current file ffmpeg has encoded.
    private var encodedPosition: Double {
        guard let startedAt else { return startOffset }
        // Reading is in real time, apart from the head start at the beginning of a session.
        let elapsed = startOffset + Date().timeIntervalSince(startedAt) + (runStartedSession ? Self.initialBurst : 0)
        return currentDuration.map { min(elapsed, $0) } ?? elapsed
    }

    var duration: Double? { currentDuration }

    /// The names of the audio tracks viewers can currently choose between, if there's a choice.
    var audioTrackNames: [String] { isBroadcasting ? sessionAudio.map(\.name) : [] }

    var currentName: String? {
        guard let id = currentID else { return nil }
        return playlist.first { $0.id == id }?.url.lastPathComponent
    }

    /// Asks the running ffmpeg to finish up; `itemFinished` follows once it has exited.
    private func endRun() {
        skipRequested = true
        if let process { Self.end(process) }
        process = nil
    }

    /// Stops an ffmpeg process: asks politely, then insists.
    ///
    /// The polite request is only ever sent once, because a second one makes ffmpeg abandon the
    /// playlist it is finishing, which empties the stream for everyone watching. But some ffmpeg
    /// versions (7.0, for one) can ignore the request altogether while reading in real time, so
    /// if it's still running a moment later it is killed outright.
    private static func end(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Switches the broadcast to `index`, starting `offset` seconds in, once the running ffmpeg has exited.
    private func restart(index: Int, offset: Double = 0) {
        guard isBroadcasting else { return }
        startNewSession = true
        if runActive {
            pendingJump = index
            pendingOffset = offset
            endRun()
        } else {
            play(index: index, offset: offset)
        }
    }

    private func playlistChanged() {
        guard isLoaded else { return }
        if shuffle {
            // Mirror additions and removals in the original order. (Reordering by hand while
            // shuffled only rearranges the shuffled order.)
            let present = Set(playlist.map(\.id))
            let known = Set(unshuffled.map(\.id))
            unshuffled.removeAll { !present.contains($0.id) }
            unshuffled += playlist.filter { !known.contains($0.id) }
        }
        savePlaylist()
    }

    private func savePlaylist() {
        defaults.set(playlist.map(\.url.path), forKey: "playlist")
        defaults.set(shuffle ? unshuffled.map(\.url.path) : nil, forKey: "unshuffledPlaylist")
    }

    private func shuffleChanged(from oldValue: Bool) {
        guard isLoaded, shuffle != oldValue else { return }
        defaults.set(shuffle, forKey: "shuffle")
        // Whatever is playing (or lined up to start) keeps its place in the proceedings.
        let current = isBroadcasting
            ? playlist.first { $0.id == currentID }
            : (playlist.indices.contains(currentIndex) ? playlist[currentIndex] : nil)
        if shuffle {
            unshuffled = playlist
            // Start the shuffled order with the current file, so everything else follows it.
            reshuffle(startingWith: isBroadcasting ? current : nil)
            if !isBroadcasting { setStartIndex(0) }
        } else {
            let original = unshuffled
            unshuffled = []
            playlist = original
            if !isBroadcasting {
                setStartIndex(current.flatMap { item in playlist.firstIndex { $0.id == item.id } } ?? 0)
            }
        }
    }

    /// Puts the playlist in a new random order.
    private func reshuffle(startingWith first: PlaylistItem? = nil, notStartingWith last: PlaylistItem? = nil) {
        var items = playlist.shuffled()
        if let first, let index = items.firstIndex(where: { $0.id == first.id }) {
            items.swapAt(0, index)
        } else if let last, items.count > 1, items[0].id == last.id {
            // Don't follow a file with itself.
            items.swapAt(0, Int.random(in: 1..<items.count))
        }
        playlist = items
    }

    private func setStartIndex(_ index: Int) {
        currentIndex = index
        defaults.set(index, forKey: "currentIndex")
    }

    /// The index to play after `index`. Reaching the end of a shuffled playlist reshuffles it.
    private func index(after index: Int) -> Int {
        guard index + 1 >= playlist.count else { return index + 1 }
        if shuffle { reshuffle(notStartingWith: playlist.indices.contains(index) ? playlist[index] : nil) }
        return 0
    }

    // MARK: - Broadcasting

    var streamURL: String { remoteURL + Self.playlistName }

    /// The web remote, for controlling the broadcast from a phone.
    var remoteURL: String {
        let host = Net.localAddress(toReach: rokuAddress) ?? Net.primaryAddress ?? "localhost"
        return "http://\(host):\(port)/"
    }

    func start() {
        guard !isBroadcasting else { return }
        guard !playlist.isEmpty else { status = "Add some video files first"; return }
        guard Self.findTool("ffmpeg") != nil, Self.findTool("ffprobe") != nil else {
            status = "ffmpeg wasn't found. Install it with: brew install ffmpeg"
            return
        }
        guard (1024...65535).contains(port) else { status = "Choose a port between 1024 and 65535"; return }

        do {
            try? fileManager.removeItem(at: hlsDir)
            try fileManager.createDirectory(at: hlsDir, withIntermediateDirectories: true)
            try server.start(port: UInt16(port)) { [weak self] message in
                DispatchQueue.main.async { self?.stop(status: message) }
            }
        } catch {
            server.stop()
            status = "Couldn't start broadcasting: \(error.localizedDescription)"
            return
        }

        responder.streamPort = port
        responder.start()

        generation += 1
        isBroadcasting = true
        runActive = false
        startNewSession = true
        publishedSession = 0
        epoch = Int(Date().timeIntervalSince1970)
        server.servedPlaylist = nil
        consecutiveFailures = 0
        pendingJump = nil
        pendingOffset = 0
        rokuMessage = ""

        janitor = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.removeStaleSegments()
            // Saved as it goes, too, in case the app doesn't get to quit cleanly.
            self?.saveResumePoint()
        }

        // Carry on from where the last broadcast left off, if that file is still the one lined up.
        let first = playlist[currentIndex % playlist.count]
        let resumes = defaults.string(forKey: "resumePath") == first.url.path
        play(index: currentIndex, offset: resumes ? max(0, defaults.double(forKey: "resumeOffset")) : 0)
        if autoTune, !rokuAddress.isEmpty { tuneWhenReady() }
    }

    func stop(status newStatus: String = "Not broadcasting") {
        guard isBroadcasting else { return }
        saveResumePoint()
        generation += 1
        isBroadcasting = false
        runActive = false
        startedAt = nil
        currentDuration = nil
        if let process { Self.end(process) }
        process = nil
        janitor?.invalidate()
        janitor = nil
        responder.streamPort = nil
        responder.stop()
        server.stop()
        currentID = nil
        status = newStatus

        // Give ffmpeg a moment to exit before removing its output.
        let finishedGeneration = generation
        let directory = hlsDir
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.generation == finishedGeneration else { return }
            try? self.fileManager.removeItem(at: directory)
        }
    }

    /// Synchronous teardown for app exit.
    func shutdown() {
        stop()
        // There's no "a moment later" when the app is exiting, so make sure no ffmpeg outlives it.
        for process in Self.launched where process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        try? fileManager.removeItem(at: workDir)
    }

    private func play(index: Int, offset: Double = 0) {
        guard isBroadcasting, !playlist.isEmpty,
              let ffmpeg = Self.findTool("ffmpeg"), let ffprobe = Self.findTool("ffprobe") else { return }
        let index = index % playlist.count
        let item = playlist[index]
        currentIndex = index
        currentID = item.id
        defaults.set(index, forKey: "currentIndex")
        status = "Broadcasting: \(item.url.lastPathComponent)"
        if !isSeeking { videoNumber += 1 }
        isSeeking = false
        skipRequested = false
        pendingJump = nil
        pendingOffset = 0
        runID += 1
        runActive = true
        startOffset = offset
        startedAt = nil
        if offset == 0 { currentDuration = nil }

        defaults.set(item.url.path, forKey: "resumePath")
        defaults.set(offset, forKey: "resumeOffset")

        let myGeneration = generation
        let myRun = runID
        let hlsDir = hlsDir

        workQueue.async { [weak self] in
            let info = Self.probe(item.url, ffprobe: ffprobe)
            guard info.hasVideo else {
                DispatchQueue.main.async {
                    self?.itemFinished(generation: myGeneration, run: myRun, succeeded: false,
                                       error: "\(item.url.lastPathComponent) has no playable video")
                }
                return
            }

            DispatchQueue.main.async {
                guard let self, self.generation == myGeneration, self.runID == myRun, self.isBroadcasting else { return }
                self.currentDuration = info.duration

                // Viewers get a choice of audio only when there is one to make.
                let audio = info.audio.count >= 2 ? Array(info.audio.prefix(Self.maxAudioTracks)) : []
                // A file whose audio tracks differ from the last one's can't simply follow it in the
                // same stream: the tracks on offer are fixed while a viewer stays tuned in.
                let followsOn = !self.startNewSession
                // And a video with a choice of tracks always starts afresh, so that viewers begin it on
                // its default track whatever they chose for the last one.
                let fresh = self.startNewSession || audio != self.sessionAudio || !audio.isEmpty
                self.startNewSession = false
                if fresh {
                    self.session += 1
                    self.sessionAudio = audio
                    if !audio.isEmpty { self.writeMasterPlaylist(session: self.session, audio: audio) }
                }
                self.runStartedSession = fresh
                let mySession = self.session

                let arguments = Self.inputArguments(input: item.url, offset: offset, hasAudio: !info.audio.isEmpty,
                                                    audioTracks: audio.count, startsSession: fresh)
                    + Self.outputArguments(session: mySession, audio: audio, startsSession: fresh, hlsDir: hlsDir)
                let launch = { [weak self] in
                    guard let self, self.generation == myGeneration, self.runID == myRun, self.isBroadcasting else { return }
                    guard !self.skipRequested else {
                        // Skipped before it began.
                        self.itemFinished(generation: myGeneration, run: myRun, succeeded: false, error: "")
                        return
                    }
                    self.workQueue.async {
                        self.launch(ffmpeg: ffmpeg, arguments: arguments, name: item.url.lastPathComponent,
                                    generation: myGeneration, run: myRun, session: mySession)
                    }
                }
                if fresh && followsOn {
                    // The last file ended on its own and viewers are still a few seconds from its end.
                    // They'll tune in afresh for this one, so let them finish that one first.
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.viewerDelay, execute: launch)
                } else {
                    launch()
                }
            }
        }
    }

    /// Writes the playlist viewers tune in to when a session has a choice of audio tracks: it names
    /// each track and points at the separate video and audio playlists ffmpeg writes.
    private func writeMasterPlaylist(session: Int, audio: [AudioTrack]) {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:4"]
        let languages = Self.labelledLanguages(audio)
        for (index, track) in audio.enumerated() {
            var attributes = ["TYPE=AUDIO", "GROUP-ID=\"audio\"", "NAME=\"\(track.name)\""]
            if let language = languages[index] { attributes.append("LANGUAGE=\"\(language)\"") }
            attributes += [index == 0 ? "DEFAULT=YES" : "DEFAULT=NO", "AUTOSELECT=YES",
                           "URI=\"\(Self.playlistFile(session: session, stream: "a\(index)"))\""]
            lines.append("#EXT-X-MEDIA:" + attributes.joined(separator: ","))
        }
        lines.append("#EXT-X-STREAM-INF:BANDWIDTH=7000000,RESOLUTION=1920x1080,"
                     + "CODECS=\"avc1.640028,mp4a.40.2\",AUDIO=\"audio\"")
        lines.append(Self.playlistFile(session: session, stream: "v"))
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(to: hlsDir.appendingPathComponent(Self.masterFile(session: session)), atomically: true, encoding: .utf8)
    }

    /// Starts ffmpeg for one run. Call on `workQueue`; `itemFinished` follows when the run ends.
    private func launch(ffmpeg: String, arguments: [String], name: String, generation myGeneration: Int, run myRun: Int,
                        session mySession: Int) {
        let logFile = logFile
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        FileManager.default.createFile(atPath: logFile.path, contents: nil)
        process.standardError = (try? FileHandle(forWritingTo: logFile)) ?? FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            let ok = finished.terminationStatus == 0
            let log = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
            let lastLine = log.split(separator: "\n").last.map(String.init) ?? "ffmpeg failed"
            DispatchQueue.main.async {
                self?.itemFinished(generation: myGeneration, run: myRun, succeeded: ok, error: "\(name): \(lastLine)")
            }
        }
        do {
            try process.run()
            DispatchQueue.main.async {
                Self.launched.removeAll { !$0.isRunning }
                Self.launched.append(process)
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.itemFinished(generation: myGeneration, run: myRun, succeeded: false,
                                   error: "Couldn't run ffmpeg: \(error.localizedDescription)")
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == myGeneration, self.runID == myRun, self.isBroadcasting else {
                Self.end(process)
                return
            }
            self.process = process
            self.startedAt = Date()
            if self.publishedSession != mySession { self.publishWhenReady(session: mySession) }
            // A skip may have been requested while ffmpeg was still launching.
            if self.skipRequested {
                Self.end(process)
                self.process = nil
            }
        }
    }

    private func itemFinished(generation finishedGeneration: Int, run: Int, succeeded: Bool, error: String) {
        guard finishedGeneration == generation, run == runID, isBroadcasting else { return }
        process = nil
        runActive = false

        let ok = succeeded || skipRequested
        skipRequested = false
        if ok {
            consecutiveFailures = 0
        } else {
            consecutiveFailures += 1
            if consecutiveFailures >= playlist.count {
                stop(status: "Stopped: \(error)")
                return
            }
        }
        guard !playlist.isEmpty else { stop(status: "Stopped: the playlist is empty"); return }

        let next: Int
        if let jump = pendingJump {
            next = jump
        } else if let id = currentID, let index = playlist.firstIndex(where: { $0.id == id }) {
            next = self.index(after: index)
        } else {
            next = currentIndex // The current item was removed, so its successor moved into its slot.
        }
        let offset = pendingJump == nil ? 0 : pendingOffset
        pendingJump = nil
        pendingOffset = 0

        if ok {
            play(index: next, offset: offset)
        } else {
            // Brief pause so a run of unplayable files can't spin.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.generation == finishedGeneration, self.runID == run else { return }
                self.play(index: next)
            }
        }
    }

    /// The language each track is labelled with in the stream: only the first track in each
    /// language gets it. A Roku TV's own * menu lists tracks by language alone, so two English
    /// tracks would both just say "English" there; leaving the language off the later one gives
    /// that menu only the track's name to go on.
    private static func labelledLanguages(_ audio: [AudioTrack]) -> [String?] {
        var seen = Set<String>()
        return audio.map { track in track.language.flatMap { seen.insert($0).inserted ? $0 : nil } }
    }

    /// A session's playlist. With a choice of audio tracks there's one per stream: "v" for the
    /// picture, and "a0", "a1", … for the audio tracks.
    private static func playlistFile(session: Int, stream: String? = nil) -> String {
        stream.map { "live\(session)_\($0).m3u8" } ?? "live\(session).m3u8"
    }

    private static func masterFile(session: Int) -> String { "master\(session).m3u8" }

    /// The playlists ffmpeg is writing for the current session.
    private var sessionPlaylists: [String] {
        sessionAudio.isEmpty
            ? [Self.playlistFile(session: session)]
            : (["v"] + sessionAudio.indices.map { "a\($0)" }).map { Self.playlistFile(session: session, stream: $0) }
    }

    /// Points viewers at a new session's playlist once ffmpeg has written enough of it.
    ///
    /// A player that tunes in to a live playlist holding only a segment or two can stall, so this
    /// waits for three segments (they arrive quickly, thanks to the head start a session gets),
    /// or settles for whatever is there after a few seconds (a very short file may never make three).
    private func publishWhenReady(session mySession: Int, attempt: Int = 0) {
        let myGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.generation == myGeneration, self.isBroadcasting,
                  self.session == mySession, self.publishedSession != mySession else { return }
            let playlists = self.sessionPlaylists
            let segments = playlists.map { name -> Int in
                let text = (try? String(contentsOf: self.hlsDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
                return text.components(separatedBy: ".ts").count - 1
            }.min() ?? 0
            guard segments >= 3 || (segments >= 1 && attempt >= 40) else {
                self.publishWhenReady(session: mySession, attempt: attempt + 1)
                return
            }
            // Viewers tune in to the one playlist, or to the one that lists the audio tracks.
            let entry = self.sessionAudio.isEmpty ? playlists[0] : Self.masterFile(session: mySession)
            self.server.servedPlaylist = entry
            self.publishedSession = mySession
            self.epoch += 1

            // Earlier sessions' playlists are finished with.
            let keep = Set(playlists + [entry])
            let files = (try? self.fileManager.contentsOfDirectory(at: self.hlsDir, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "m3u8" && !keep.contains(file.lastPathComponent) {
                try? self.fileManager.removeItem(at: file)
            }
        }
    }

    /// Removes segments left behind by earlier sessions, or when one run hands over to the next.
    private func removeStaleSegments() {
        guard isBroadcasting,
              let files = try? fileManager.contentsOfDirectory(at: hlsDir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        var live = Set<String>()
        for name in sessionPlaylists {
            guard let text = try? String(contentsOf: hlsDir.appendingPathComponent(name), encoding: .utf8) else { return }
            live.formUnion(text.split(separator: "\n").map(String.init))
        }
        let cutoff = Date().addingTimeInterval(-60)
        for file in files where file.pathExtension == "ts" && !live.contains(file.lastPathComponent) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? fileManager.removeItem(at: file)
            }
        }
    }

    // MARK: - ffmpeg

    static func findTool(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let directories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] + path.split(separator: ":").map(String.init)
        return directories.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// More audio tracks than this in one file aren't offered.
    private static let maxAudioTracks = 8

    /// Whether a file has video, which audio tracks it has, and its length in seconds if known.
    private static func probe(_ url: URL, ffprobe: String) -> MediaInfo {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = ["-v", "error", "-show_entries", "stream=codec_type:stream_tags=language,title:format=duration",
                             "-of", "json", url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return MediaInfo() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return MediaInfo() }

        var info = MediaInfo()
        info.duration = ((json["format"] as? [String: Any])?["duration"] as? String).flatMap(Double.init)
        var titled: [Bool] = []
        for stream in json["streams"] as? [[String: Any]] ?? [] {
            let type = stream["codec_type"] as? String
            if type == "video" { info.hasVideo = true }
            guard type == "audio" else { continue }

            // Tag names vary in case from one kind of file to the next.
            var tags: [String: String] = [:]
            for (key, value) in stream["tags"] as? [String: Any] ?? [:] { tags[key.lowercased()] = value as? String }
            let language = tags["language"].flatMap { $0.isEmpty || $0 == "und" ? nil : $0 }

            // Name it by its title ("Director's Commentary"), failing that its language, failing that "Track".
            var name = (tags["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            titled.append(!name.isEmpty)
            if name.isEmpty { name = language.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? "" }
            if name.isEmpty { name = "Track" }
            // The name goes into a quoted playlist attribute.
            name = name.replacingOccurrences(of: "\"", with: "'").components(separatedBy: .newlines).joined(separator: " ")
            info.audio.append(AudioTrack(name: name, language: language))
        }

        // A file called "… (Commentary)" whose second track doesn't say what it is (it has no title,
        // or only the same one as the first track, like "English" and "English"): it's the commentary.
        let fileName = url.deletingPathExtension().lastPathComponent
        if info.audio.count >= 2, !titled[1] || info.audio[1].name == info.audio[0].name,
           fileName.range(of: #"\([^)]*commentary[^)]*\)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            info.audio[1] = AudioTrack(name: "Commentary", language: info.audio[1].language)
        }

        // Tracks that would otherwise share a name ("English", "English") are numbered: "English #1", "English #2".
        // (Names have to be unique for viewers' players, too.)
        var counts: [String: Int] = [:]
        for track in info.audio { counts[track.name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        var taken = Set(info.audio.map(\.name).filter { counts[$0] == 1 })
        info.audio = info.audio.map { track in
            guard counts[track.name, default: 0] > 1 else { return track }
            var name: String
            repeat {
                seen[track.name, default: 0] += 1
                name = "\(track.name) #\(seen[track.name]!)"
            } while taken.contains(name)
            taken.insert(name)
            return AudioTrack(name: name, language: track.language)
        }
        return info
    }

    /// Reads a file in real time (`-readrate 1`) so the output behaves like a live channel.
    /// `audioTracks` is how many of the file's audio tracks to offer viewers a choice between
    /// (0 for the usual case: just broadcast its first one).
    private static func inputArguments(input: URL, offset: Double, hasAudio: Bool, audioTracks: Int,
                                       startsSession: Bool) -> [String] {
        var args = ["-hide_banner", "-loglevel", "error", "-nostdin", "-readrate", "1"]
        if startsSession {
            // Get the first few segments out quickly so viewers can start sooner.
            args += ["-readrate_initial_burst", String(Int(initialBurst))]
        }
        if offset > 0 {
            args += ["-ss", String(format: "%.3f", offset)]
        }
        args += ["-i", input.path]
        if audioTracks > 0 {
            args += ["-map", "0:v:0"] + (0..<audioTracks).flatMap { ["-map", "0:a:\($0)"] }
        } else if hasAudio {
            args += ["-map", "0:v:0", "-map", "0:a:0"]
        } else {
            args += ["-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000",
                     "-map", "0:v:0", "-map", "1:a:0", "-shortest"]
        }
        return args
    }

    /// Everything is normalised to 1080p H.264 + stereo AAC so the stream stays uniform
    /// from one file to the next.
    ///
    /// With a choice of audio tracks, the picture and each track go out as separate streams, each
    /// with its own playlist, for the viewer's player to combine.
    private static func outputArguments(session: Int, audio: [AudioTrack], startsSession: Bool, hlsDir: URL) -> [String] {
        let audioTracks = audio.count
        var args = [
            // Fit the picture inside 1920x1080 at its display shape. `dar` takes non-square pixels
            // into account (DVD rips, for one), which the file's width and height alone don't.
            "-vf", "scale=w='min(1920,round(1080*dar/2)*2)':h='min(1080,round(1920/dar/2)*2)',setsar=1,"
                + "pad=1920:1080:(ow-iw)/2:(oh-ih)/2,format=yuv420p",
            "-c:v", "h264_videotoolbox", "-b:v", "6M", "-profile:v", "high",
            "-force_key_frames", "expr:gte(t,n_forced*2)",
            "-c:a", "aac", "-b:a", "160k", "-ac", "2", "-ar", "48000",
            "-sn", "-dn", "-max_muxing_queue_size", "1024",
            "-f", "hls", "-hls_time", "2", "-hls_list_size", "8",
        ]
        // Within a session, each run is appended to the same playlist, marked as a discontinuity.
        args += ["-hls_flags", "append_list+omit_endlist+delete_segments+temp_file" + (startsSession ? "" : "+discont_start")]
        if audioTracks > 0 {
            // ffmpeg fills in %v with each stream's name: "v", "a0", "a1", …
            let streams = ["v:0,name:v"] + (0..<audioTracks).map { "a:\($0),name:a\($0)" }
            // The audio streams carry their language too; drop it wherever the playlist does.
            for (index, language) in labelledLanguages(audio).enumerated() where language == nil {
                args += ["-metadata:s:a:\(index)", "language="]
            }
            args += [
                "-var_stream_map", streams.joined(separator: " "),
                "-hls_segment_filename", hlsDir.appendingPathComponent("seg\(session)_%v_%05d.ts").path,
                hlsDir.appendingPathComponent(playlistFile(session: session, stream: "%v")).path,
            ]
        } else {
            if startsSession {
                // Number each session's segments well clear of the last one's, so the numbering only ever goes up.
                args += ["-start_number", String(session * 100_000)]
            }
            args += [
                "-hls_segment_filename", hlsDir.appendingPathComponent("seg%07d.ts").path,
                hlsDir.appendingPathComponent(playlistFile(session: session)).path,
            ]
        }
        return args
    }

    // MARK: - Roku

    func searchForRokus() {
        guard !isSearching else { return }
        isSearching = true
        RokuClient.discover { [weak self] devices in
            guard let self else { return }
            self.isSearching = false
            self.rokus = devices
            if self.rokuAddress.isEmpty, let first = devices.first {
                self.rokuAddress = first.host
            }
        }
    }

    /// Tells the Roku to open the Channel Two app on this broadcast.
    func tune() {
        let host = rokuAddress.trimmingCharacters(in: .whitespaces)
        guard isBroadcasting else { rokuMessage = "Start broadcasting first."; return }
        guard !host.isEmpty else { rokuMessage = "Enter or pick a Roku first."; return }
        guard let localIP = Net.localAddress(toReach: host) else {
            rokuMessage = "Enter the Roku's IP address (for example 192.168.1.50)."
            return
        }
        rokuMessage = "Contacting Roku…"
        RokuClient.launch(host: host, streamURL: "http://\(localIP):\(port)/\(Self.playlistName)") { [weak self] message in
            self?.rokuMessage = message
        }
    }

    /// Waits for the first segments to exist, then tunes the Roku in.
    private func tuneWhenReady(attempt: Int = 0) {
        let myGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.generation == myGeneration, self.isBroadcasting else { return }
            let ready = self.server.servedPlaylist != nil
            if ready || attempt >= 60 {
                self.tune()
            } else {
                self.tuneWhenReady(attempt: attempt + 1)
            }
        }
    }
}
