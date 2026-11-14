import SwiftUI
import AppKit
import Combine

@main
enum Main {
    static func main() {
        // `ChannelTwo --headless [--port N] [--roku IP] [--shuffle] file…` broadcasts without a window.
        if CommandLine.arguments.contains("--headless") {
            Headless.run()
        } else {
            ChannelTwoApp.main()
        }
    }
}

struct ChannelTwoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var broadcaster = Broadcaster.shared

    var body: some Scene {
        Window("Channel Two", id: "main") {
            ContentView()
                .environmentObject(broadcaster)
        }
        .defaultSize(width: 680, height: 520)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        Broadcaster.shared.shutdown()
    }
}

enum Headless {
    private static var subscriptions = Set<AnyCancellable>()
    private static var signalSources: [DispatchSourceSignal] = []

    static func run() {
        var arguments = Array(CommandLine.arguments.dropFirst()).filter { $0 != "--headless" }
        Broadcaster.usesSeparateDefaults = true
        let broadcaster = Broadcaster.shared
        broadcaster.rokuAddress = ""
        broadcaster.shuffle = false
        let shuffle = arguments.contains("--shuffle")
        arguments.removeAll { $0 == "--shuffle" }
        if let flag = arguments.firstIndex(of: "--roku"), flag + 1 < arguments.count {
            broadcaster.rokuAddress = arguments[flag + 1]
            arguments.removeSubrange(flag...(flag + 1))
        }
        if let flag = arguments.firstIndex(of: "--port"), flag + 1 < arguments.count, let port = Int(arguments[flag + 1]) {
            broadcaster.port = port
            arguments.removeSubrange(flag...(flag + 1))
        }
        if !arguments.isEmpty {
            broadcaster.playlist = []
            broadcaster.add(arguments.map { URL(fileURLWithPath: $0) })
            // Files named on the command line play from the top, not from where an earlier run left off.
            if let first = broadcaster.playlist.first { broadcaster.jump(to: first.id) }
        }
        broadcaster.shuffle = shuffle
        broadcaster.autoTune = !broadcaster.rokuAddress.isEmpty
        broadcaster.$rokuMessage.removeDuplicates().filter { !$0.isEmpty }.sink { print($0) }.store(in: &subscriptions)

        broadcaster.$status.removeDuplicates().sink { print($0) }.store(in: &subscriptions)
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                broadcaster.shutdown()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }

        broadcaster.start()
        guard broadcaster.isBroadcasting else { exit(1) }
        print("Stream: \(broadcaster.streamURL)")
        print("Remote: \(broadcaster.remoteURL)")
        setvbuf(stdout, nil, _IOLBF, 0)
        RunLoop.main.run()
    }
}
