import Foundation
import Network

/// Minimal static HTTP server that serves the live HLS playlist and its segments.
final class HTTPServer {
    private let root: URL
    private let playlistName: String
    private var listener: NWListener?
    private let lock = NSLock()
    private var _servedPlaylist: String?
    /// The file in `root` currently served as the playlist, or nil when there's nothing to watch yet.
    var servedPlaylist: String? {
        get { lock.lock(); defer { lock.unlock() }; return _servedPlaylist }
        set { lock.lock(); _servedPlaylist = newValue; lock.unlock() }
    }
    /// Answers requests that aren't for the stream itself (the web remote). Called on the server's queue.
    var handler: ((_ method: String, _ path: String) -> (status: String, type: String, body: Data)?)?
    private let queue = DispatchQueue(label: "channeltwo.http")

    init(root: URL, playlistName: String) {
        self.root = root
        self.playlistName = playlistName
    }

    func start(port: UInt16, onFailure: @escaping (String) -> Void) throws {
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "ChannelTwo", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: nwPort)
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                onFailure("Couldn't listen on port \(port): \(error.localizedDescription)")
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, buffer: Data())
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.respond(connection, request: buffer)
            } else if error != nil || isComplete || buffer.count > 16_384 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: Data) {
        let requestLine = String(decoding: request.prefix(2048), as: UTF8.self)
            .components(separatedBy: "\r\n").first ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { connection.cancel(); return }
        let path = String(parts[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        if let response = handler?(String(parts[0]), path) {
            send(connection, status: response.status, type: response.type, body: response.body, cache: "no-store")
            return
        }
        guard parts[0] == "GET" || parts[0] == "HEAD" else {
            send(connection, status: "405 Method Not Allowed", type: "text/plain", body: Data("Method not allowed\n".utf8))
            return
        }
        let headOnly = parts[0] == "HEAD"
        // Only ever serve plain file names from the stream directory.
        let name = (path as NSString).lastPathComponent

        if path == "/" {
            send(connection, status: "200 OK", type: "text/plain",
                 body: Data("Channel Two is broadcasting. Stream: /\(playlistName)\n".utf8), headOnly: headOnly)
            return
        }

        // The stream's address stays the same while the playlist behind it changes; that playlist
        // may in turn point at others (one per audio track), which are served under their own names.
        let isPlaylist = name.hasSuffix(".m3u8")
        let file = name == playlistName ? servedPlaylist : name
        guard isPlaylist || name.hasSuffix(".ts"), let file,
              let body = try? Data(contentsOf: root.appendingPathComponent(file)) else {
            send(connection, status: "404 Not Found", type: "text/plain", body: Data("Not found\n".utf8), headOnly: headOnly)
            return
        }
        send(connection, status: "200 OK",
             type: isPlaylist ? "application/vnd.apple.mpegurl" : "video/mp2t",
             body: body, cache: isPlaylist ? "no-cache, no-store" : "max-age=60", headOnly: headOnly)
    }

    private func send(_ connection: NWConnection, status: String, type: String, body: Data,
                      cache: String = "no-cache", headOnly: Bool = false) {
        let header = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: \(cache)\r\n"
            + "Access-Control-Allow-Origin: *\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        if !headOnly { response.append(body) }
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}
