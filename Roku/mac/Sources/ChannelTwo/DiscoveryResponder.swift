import Foundation

/// Answers "where is the broadcast?" queries from the Roku app.
///
/// The Roku app sends the text `CHANNELTWO-DISCOVER` over UDP to port 48765
/// (both as a LAN broadcast and to a multicast group). While a broadcast is
/// running, we reply with JSON containing the stream URL.
final class DiscoveryResponder {
    static let port: UInt16 = 48765
    static let multicastGroup = "239.255.76.67"
    static let query = "CHANNELTWO-DISCOVER"

    private final class Token { var cancelled = false }

    private let lock = NSLock()
    private var _streamPort: Int?
    private var token: Token?
    private let playlistName: String

    init(playlistName: String) {
        self.playlistName = playlistName
    }

    /// The HTTP port of the running broadcast, or nil when not broadcasting.
    var streamPort: Int? {
        get { lock.lock(); defer { lock.unlock() }; return _streamPort }
        set { lock.lock(); _streamPort = newValue; lock.unlock() }
    }

    func start() {
        stop()
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }

        var yes: Int32 = 1
        let intSize = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, intSize)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, intSize)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var bindAddress = sockaddr_in()
        bindAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddress.sin_family = sa_family_t(AF_INET)
        bindAddress.sin_port = Self.port.bigEndian
        bindAddress.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &bindAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { close(fd); return }

        // Multicast is a bonus on top of plain broadcast; ignore failure.
        var membership = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr(Self.multicastGroup)),
                                 imr_interface: in_addr(s_addr: INADDR_ANY))
        setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout<ip_mreq>.size))

        let token = Token()
        self.token = token
        let thread = Thread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 1024)
            while !token.cancelled {
                var sender = sockaddr_in()
                var senderLength = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLength)
                    }
                }
                guard count > 0, !token.cancelled, let self else { continue }
                let text = String(decoding: buffer[0..<count], as: UTF8.self)
                guard text.hasPrefix(Self.query), let reply = self.reply(for: sender) else { continue }
                Net.send(fd, reply, to: sender)
            }
            close(fd)
        }
        thread.name = "channeltwo.discovery"
        thread.start()
    }

    func stop() {
        token?.cancelled = true
        token = nil
    }

    private func reply(for sender: sockaddr_in) -> String? {
        guard let port = streamPort,
              let localIP = Net.localAddress(toReach: Net.string(sender.sin_addr)) else { return nil }
        let payload: [String: Any] = [
            "service": "channel-two",
            "name": Host.current().localizedName ?? "Mac",
            "url": "http://\(localIP):\(port)/\(playlistName)",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
