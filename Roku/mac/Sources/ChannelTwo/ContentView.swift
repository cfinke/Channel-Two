import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var broadcaster: Broadcaster

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            playlist
            Divider()
            playlistBar
            Divider()
            rokuBar
        }
        .frame(minWidth: 620, minHeight: 440)
        .onAppear { broadcaster.searchForRokus() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(broadcaster.isBroadcasting ? Color.red : Color.secondary.opacity(0.4))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(broadcaster.status)
                    .font(.headline)
                    .lineLimit(2)
                if broadcaster.isBroadcasting {
                    Text(broadcaster.streamURL)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("Remote: \(broadcaster.remoteURL)")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .help("Open this on a phone to control the broadcast")
                }
            }
            Spacer()
            if broadcaster.isBroadcasting {
                Button("Skip") { broadcaster.skip() }
                    .disabled(broadcaster.playlist.count < 2)
                    .help(broadcaster.playlist.count < 2
                          ? "Add another file to have something to skip to"
                          : "Move on to the next file")
            }
            Button(broadcaster.isBroadcasting ? "Stop" : "Start Broadcasting") {
                if broadcaster.isBroadcasting {
                    broadcaster.stop()
                } else {
                    broadcaster.start()
                }
            }
            .keyboardShortcut(.defaultAction)
            .controlSize(.large)
        }
        .padding(14)
    }

    // MARK: - Playlist

    private var playlist: some View {
        List(selection: $broadcaster.selection) {
            ForEach(broadcaster.playlist) { item in
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .foregroundStyle(.red)
                        .opacity(item.id == broadcaster.currentID ? 1 : 0)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.url.lastPathComponent)
                            .lineLimit(1)
                        Text(item.url.deletingLastPathComponent().path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .padding(.vertical, 2)
            }
            .onMove { broadcaster.playlist.move(fromOffsets: $0, toOffset: $1) }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if !ids.isEmpty {
                if ids.count == 1, let id = ids.first {
                    Button(broadcaster.isBroadcasting ? "Play Now" : "Start From Here") { broadcaster.jump(to: id) }
                }
                Button("Remove") { remove(ids) }
            }
        } primaryAction: { ids in
            if let id = ids.first { broadcaster.jump(to: id) }
        }
        .onDeleteCommand { remove(broadcaster.selection) }
        .dropDestination(for: URL.self) { urls, _ in
            broadcaster.add(urls)
            return true
        }
        .overlay {
            if broadcaster.playlist.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 36))
                    Text("Drop video files or folders here")
                        .font(.title3)
                    Text("They play in order, on a loop, as a live channel.")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
            }
        }
    }

    private var playlistBar: some View {
        HStack(spacing: 10) {
            Button { chooseFiles() } label: { Image(systemName: "plus") }
                .help("Add video files or folders")
            Button { remove(broadcaster.selection) } label: { Image(systemName: "minus") }
                .disabled(broadcaster.selection.isEmpty)
                .help("Remove the selected files")
            Text("\(broadcaster.playlist.count) file\(broadcaster.playlist.count == 1 ? "" : "s")")
                .foregroundStyle(.secondary)
            Toggle("Shuffle", isOn: $broadcaster.shuffle)
                .help("Play in a random order, reshuffled each time the playlist has played through")
            Spacer()
            Text("Port")
            TextField("Port", value: $broadcaster.port, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                .disabled(broadcaster.isBroadcasting)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Roku

    private var rokuBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Roku")
                TextField("IP address", text: $broadcaster.rokuAddress)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                Menu {
                    ForEach(broadcaster.rokus) { device in
                        Button("\(device.name) (\(device.host))") { broadcaster.rokuAddress = device.host }
                    }
                    if broadcaster.rokus.isEmpty {
                        Text(broadcaster.isSearching ? "Searching…" : "No Roku devices found")
                    }
                    Divider()
                    Button("Search Again") { broadcaster.searchForRokus() }
                        .disabled(broadcaster.isSearching)
                } label: {
                    Text(broadcaster.isSearching ? "Searching…" : "Find")
                }
                .fixedSize()
                Button("Tune In") { broadcaster.tune() }
                    .disabled(!broadcaster.isBroadcasting)
                    .help("Open the Channel Two app on the Roku and start watching")
                Spacer()
                Toggle("Tune in when broadcasting starts", isOn: $broadcaster.autoTune)
            }
            if !broadcaster.rokuMessage.isEmpty {
                Text(broadcaster.rokuMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Actions

    private func remove(_ ids: Set<UUID>) {
        broadcaster.remove(ids)
        broadcaster.selection.subtract(ids)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "Choose video files or folders to broadcast"
        panel.prompt = "Add"
        if panel.runModal() == .OK {
            broadcaster.add(panel.urls)
        }
    }
}
