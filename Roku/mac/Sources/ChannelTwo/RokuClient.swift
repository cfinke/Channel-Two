import Foundation

struct RokuDevice: Identifiable, Hashable {
    let host: String
    let name: String
    var id: String { host }
}

/// Finds Roku devices (SSDP) and tells them to tune in (External Control Protocol, port 8060).
enum RokuClient {
    static func discover(timeout: TimeInterval = 2.5, completion: @escaping ([RokuDevice]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let devices = findHosts(timeout: timeout).map { RokuDevice(host: $0, name: deviceName(host: $0)) }
            DispatchQueue.main.async { completion(devices) }
        }
    }

    /// Launches the sideloaded ("dev") app on the Roku, pointing it at `streamURL`.
    static func launch(host: String, streamURL: String, completion: @escaping (String) -> Void) {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = streamURL.addingPercentEncoding(withAllowedCharacters: allowed) ?? streamURL
        guard let url = URL(string: "http://\(host):8060/launch/dev?streamUrl=\(encoded)") else {
            completion("That doesn't look like a valid Roku address.")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        URLSession.shared.dataTask(with: request) { _, response, error in
            let message: String
            if let error {
                message = "Couldn't reach the Roku: \(error.localizedDescription)"
            } else if let code = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
                message = "The Roku answered HTTP \(code). Is the Channel Two app installed on it, "
                    + "and is Settings › System › Advanced system settings › Control by mobile apps enabled?"
            } else {
                message = "Roku tuned in."
            }
            DispatchQueue.main.async { completion(message) }
        }.resume()
    }

    private static func findHosts(timeout: TimeInterval) -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0, let destination = Net.address("239.255.255.250", port: 1900) else { return [] }
        defer { close(fd) }

        var receiveTimeout = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))

        let search = "M-SEARCH * HTTP/1.1\r\nHost: 239.255.255.250:1900\r\nMan: \"ssdp:discover\"\r\nST: roku:ecp\r\nMX: 2\r\n\r\n"
        Net.send(fd, search, to: destination)
        Net.send(fd, search, to: destination)

        var hosts: [String] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { continue }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            for line in text.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("location:") {
                let value = line.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                if let host = URL(string: value)?.host, !hosts.contains(host) {
                    hosts.append(host)
                }
            }
        }
        return hosts
    }

    private static func deviceName(host: String) -> String {
        guard let url = URL(string: "http://\(host):8060/query/device-info") else { return host }
        var xml = ""
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 3)) { data, _, _ in
            if let data { xml = String(decoding: data, as: UTF8.self) }
            done.signal()
        }.resume()
        done.wait()
        for tag in ["user-device-name", "friendly-device-name", "model-name"] {
            if let start = xml.range(of: "<\(tag)>"),
               let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex) {
                let value = String(xml[start.upperBound..<end.lowerBound])
                if !value.isEmpty { return value }
            }
        }
        return host
    }
}
