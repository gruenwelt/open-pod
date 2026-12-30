import SwiftUI
import ShazamKit
import AVFoundation

enum RadioPanel:String, Identifiable {
    case identify, saved
    var id:String { rawValue }
}

struct RadioSyncSettings:View {
    @ObservedObject private var library = RadioFavorites.shared
    var body:some View {
        List {
            Section {
                Toggle("Sync radio with iCloud",isOn:Binding(get:{library.syncing},set:library.setSync))
                if !library.warning.isEmpty { Text(library.warning).foregroundStyle(.secondary) }
            } footer: {
                Text("Enable on both phones for the same Navidrome account. Favorites and saved song details merge across devices. Turning sync off keeps a local copy. No audio or passwords are synced.")
            }
        }.navigationTitle("Radio sync").keepNavigationBarVisible()
    }
}

struct RadioDiscovery:View {
    let panel:RadioPanel
    @ObservedObject var player:Player
    let server:Server
    var verifying:RadioSong? = nil
    @ObservedObject private var library = RadioFavorites.shared
    @Environment(\.dismiss) private var dismiss
    @State private var broadcast:RadioSong?
    @State private var match:RadioSong?
    @State private var item:AVPlayerItem?
    @State private var original:String?
    @State private var working = false
    @State private var message = ""
    @State private var run = 0
    @State private var started = false
    @State private var station = ""
    private var current:Bool {
        player.radio && player.playing && item != nil && player.audio.currentItem === item && player.radioNowPlaying == original
    }
    var body:some View {
        NavigationStack {
            List {
                if panel == .saved {
                    if library.songs.isEmpty {
                        Text("Hold the center button while listening to radio to save a song.")
                    }
                    ForEach(library.songs) { song in
                        NavigationLink {
                            List {
                                RadioSongDetails(song:song,server:server,player:player,canSave:false,close:{dismiss()})
                                if !server.isDemo, !song.shazam, player.radio, player.playing, player.track?.label == song.station,
                                   RadioSong.broadcast(player.radioNowPlaying,station:song.station)?.caption == song.caption {
                                    NavigationLink("Verify with Shazam") {
                                        RadioDiscovery(panel:.identify,player:player,server:server,verifying:song)
                                    }
                                }
                            }.navigationTitle("Saved Song")
                        } label: {
                            VStack(alignment:.leading) {
                                Text(song.caption).font(.headline)
                                Text(song.station + " · " + song.date.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                        }.swipeActions { Button("Delete",role:.destructive) { library.remove(song) } }
                    }
                    if !server.isDemo { NavigationLink("Radio sync") { RadioSyncSettings() } }
                } else {
                    if player.radio,let station = player.track { NavigationLink("Create Siri Shortcut") { ShortcutHelp(kind:"Station",name:station.label) } }
                    if let match {
                        Section("Shazam") {
                            RadioSongDetails(song:match,server:server,player:player,canSave:true,close:{dismiss()})
                        }
                    } else if working {
                        HStack {
                            ProgressView()
                            Text("Identifying with Shazam…").accessibilityIdentifier("RadioListening")
                        }
                    } else if server.isDemo { EmptyView() } else if current {
                        Button(broadcast == nil ? "Identify with Shazam" : "Verify with Shazam") { beginRecognition() }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("RadioIdentify")
                    } else if started { Text("Playback changed. Open this menu again for the current song.") }
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                    if let broadcast, verifying == nil {
                        Section("From the station") {
                            RadioSongDetails(song:broadcast,server:server,player:player,canSave:true,close:{dismiss()})
                        }
                    }
                }
            }
            .navigationTitle(panel == .saved ? "Saved Songs" : "Radio Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear {
            guard !started, panel == .identify else { return }
            started = true
            item = player.audio.currentItem
            original = player.radioNowPlaying
            station = player.track?.label ?? "Radio"
            broadcast = RadioSong.broadcast(original,station:station)
            if broadcast == nil || verifying != nil { beginRecognition() }
        }
        .task(id:run) { if run > 0 { await identify() } }
    }
    private func beginRecognition() {
        guard !server.isDemo, !working else { return }
        message = ""
        working = true
        run += 1
    }
    @MainActor private func identify() async {
        defer { working = false }
        guard current, let item else { return }
        do {
            let result = try await RadioRecognition.identify(item) { current }
            guard current, !Task.isCancelled else { return }
            switch result {
            case .match(let found):
                guard let info = found.mediaItems.first, let title = info.title else { message = "No song title found."; return }
                match = RadioSong(id:verifying?.id ?? UUID(),title:title,artist:info.artist ?? "",station:station,date:verifying?.date ?? Date(),artwork:info.artworkURL,apple:info.appleMusicURL,shazam:true)
            case .noMatch: message = "No match found. Try again during the song."
            case .error(let error,_):
                let failure = error as NSError
                if failure.domain.contains("Shazam") && [102,202].contains(failure.code) {
                    message = "Shazam couldn’t authorize this app. You can still save the station’s song details if available."
                } else { message = error.localizedDescription }
            @unknown default: message = "Recognition unavailable."
            }
        } catch is CancellationError {} catch { message = error.localizedDescription }
    }
}

private struct RadioSongDetails:View {
    let song:RadioSong
    let server:Server
    let player:Player
    let canSave:Bool
    let close:()->Void
    @State private var results = [Record]()
    @State private var status = ""
    @State private var search = 0
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                if let url = song.artwork {
                    AsyncImage(url:url) { image in image.resizable().scaledToFit() } placeholder:{ ProgressView() }
                        .frame(width:64,height:64).clipShape(RoundedRectangle(cornerRadius:7))
                }
                VStack(alignment:.leading) {
                    Text(song.title).font(.headline)
                    if !song.artist.isEmpty { Text(song.artist) }
                    Text(song.station + " · " + (song.shazam ? "Shazam" : "Radio")).font(.caption)
                    Text(song.date.formatted()).font(.caption).foregroundStyle(.secondary)
                }
            }
            if canSave {
                Button("Save Song") { RadioFavorites.shared.save(song); close() }
            }
            if let url = song.apple { Link("Open in Apple Music",destination:url) }
            ShareLink(item:song.caption)
            Button("Search Library") { search += 1 }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            ForEach(results) { record in
                Button { player.start([record],0,server); close() } label:{
                    Label(record.label + " · " + (record.artist ?? ""),systemImage:"play.circle")
                }
            }
        }.buttonStyle(.borderless).task(id:search) {
            do {
                let found = try await server.get("search3",["query":song.title,"artistCount":"0","albumCount":"0","songCount":"25"]).searchResult3?.song ?? []
                try Task.checkCancellation()
                results = search > 0 ? found : found.filter {
                    $0.label.localizedCaseInsensitiveCompare(song.title) == .orderedSame &&
                    (song.artist.isEmpty || $0.artist?.localizedCaseInsensitiveCompare(song.artist) == .orderedSame)
                }
                status = results.isEmpty ? (search > 0 ? "No library results." : "") : "In your library"
            } catch { if search > 0 { status = error.localizedDescription } }
        }
    }
}

@MainActor enum RadioRecognition {
    static func identify(_ item:AVPlayerItem, current:() -> Bool) async throws -> SHSession.Result {
        let capture = (item.asset as? AVURLAsset).map { StationSample.shared.begin($0.url) }
        defer { if let capture { StationSample.shared.end(capture) } }
        for _ in 0..<12 {
            if !PodReadLevels(item).isEmpty { break }
            try await Task.sleep(for:.milliseconds(200))
        }
        guard current() else { throw CancellationError() }
        PodListen(item,true)
        defer { PodListen(item,false) }
        for tick in 1...52 {
            try await Task.sleep(for:.milliseconds(250))
            guard current() else { throw CancellationError() }
            var sample = PodSample(item)
            if sample == nil, tick >= 32, tick % 8 == 0, let capture {
                let bytes = StationSample.shared.snapshot(capture)
                sample = await Task.detached { PodDecodeRadio(bytes) }.value
            }
            guard let pcm = sample else { continue }
            guard current(), !Task.isCancelled else { throw CancellationError() }
            let generator = SHSignatureGenerator()
            try generator.append(pcm,at:nil)
            let session = SHSession()
            let signature = generator.signature()
            let result = await session.result(from:signature)
            if case .error(let error,_) = result,
               (error as NSError).domain.contains("Shazam"), (error as NSError).code == 102 {
                try await Task.sleep(for:.seconds(1))
                guard current() else { throw CancellationError() }
                return await SHSession().result(from:signature)
            }
            return result
        }
        throw ConnectionIssue("No audio available for recognition on this stream.")
    }
}
