import SwiftUI

struct LibraryOptions: View {
    @AppStorage("leftGesture") var left = "Play next"
    @AppStorage("rightGesture") var right = "Playlist"
    @AppStorage("radioMeter") var radioMeter = false
    @AppStorage("songMeter") var songMeter = false
    @AppStorage("lyricsOnCover") var cover = false
    @AppStorage("showInfo") var info = true
    @AppStorage("showStars") var stars = false
    @AppStorage("hideExplicit") var clean = false
    @AppStorage("showRecent") var recent = true
    @AppStorage("showPopular") var popular = true
    @AppStorage("showAdded") var added = true
    private func picker(_ title:String,_ binding:Binding<String>) -> some View {
        Picker(title,selection:binding) {
            ForEach(["Off","Play next","Queue","Playlist","Download","Track tools"],id:\.self) { Text($0) }
        }
    }
    var body:some View {
        List {
            Section("Library song rows") {
                picker("Swipe left",$left)
                picker("Swipe right",$right)
            }
            Section("Library sidebar") {
                Toggle("Recently played",isOn:$recent)
                Toggle("Recently added",isOn:$added)
                Toggle("Most played",isOn:$popular)
            }
            Section("Now playing") {
                Toggle("Radio visualizer",isOn:$radioMeter)
                Toggle("Song visualizer instead of artwork",isOn:$songMeter)
                Toggle("Show song details",isOn:$info)
                Toggle("Show rating stars",isOn:$stars)
                Toggle("Show server lyrics instead of artwork",isOn:$cover)
            }
            Section {
                Toggle("Hide explicit tracks in library",isOn:$clean)
            } footer: { Text("Uses the server’s explicitStatus tag in the library table. Untagged tracks, queues, radio and playlists can still contain explicit material.") }
        }.navigationTitle("Library & gestures").keepNavigationBarVisible()
    }
}

struct CoverLyrics:View {
    @ObservedObject var player:Player
    let server:Server
    let song:Record
    let artwork:URL?
    @State private var value:Reply.Lyrics?
    var body:some View {
        Group {
            if let value,let lines = value.line,!lines.isEmpty {
                let active = Reply.Lyrics.active(lines,seconds:player.seconds,offset:value.offset ?? 0)
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing:8) {
                            ForEach(lines.indices,id:\.self) { i in
                                Text(lines[i].value).bold(active == i).multilineTextAlignment(.center)
                                    .opacity(active == nil || active == i ? 1:0.6).id(i)
                            }
                        }
                    }.onChange(of:active,initial:true) { _,line in if let line { reader.scrollTo(line,anchor:.center) } }
                }
            } else { CachedArtwork(url:artwork) }
        }.task(id:song.id) {
            value = nil
            guard !Options.enabled("localPlayback") else { return }
            let result = try? await server.get("getLyricsBySongId",["id":song.id])
            guard !Task.isCancelled else { return }
            value = result?.lyricsList?.structuredLyrics?.first(where:{ $0.line?.isEmpty == false })
        }
    }
}

struct ServerExtras:View {
    let server:Server
    @ObservedObject var player:Player
    @State private var channels = [Reply.Channel]()
    @State private var links = [Reply.Share]()
    @State private var message = ""
    @State private var busy = false
    @State private var deleting:Reply.Share?
    @Environment(\.dismiss) var dismiss
    func run(_ job:@escaping () async throws -> Void) {
        busy = true; message = ""
        Task {
            defer { busy = false }
            do { try await job() } catch { message = error.localizedDescription }
        }
    }
    var body:some View {
        List {
            Section {
                Button("Load podcasts") {
                    run {
                        channels = try await server.get("getPodcasts",["includeEpisodes":"true"]).podcasts?.channel ?? []
                        if channels.isEmpty { message = "No podcasts available." }
                    }
                }
                ForEach(channels) { channel in
                    DisclosureGroup(channel.title ?? "Podcast") {
                        ForEach(channel.episode ?? []) { episode in
                            Button(episode.title ?? "Episode") {
                                guard let id = episode.streamId else { return }
                                player.start([Record(id:id,title:episode.title,artist:channel.title,duration:episode.duration)],0,server)
                                dismiss()
                            }.disabled(episode.streamId == nil)
                        }
                    }
                }
            } footer: { Text("Requires a server that supports Subsonic podcasts. Only server-downloaded episodes can play.") }
            Section("Shared music") {
                Button("Load existing share links") {
                    run {
                        links = try await server.get("getShares").shares?.share ?? []
                        if links.isEmpty { message = "No shared links." }
                    }
                }
                ForEach(links) { item in
                    if let url = item.link { ShareLink(item:url) { Text(item.description ?? url.absoluteString) } }
                    Button("Revoke link",role:.destructive) { deleting = item }
                }
            }
            if busy { ProgressView() }
            if !message.isEmpty { Text(message).font(.footnote) }
        }.disabled(busy).navigationTitle("Podcasts & shares").keepNavigationBarVisible()
            .confirmationDialog("Revoke this link for everyone?",isPresented:Binding(get:{deleting != nil},set:{if !$0 {deleting = nil}}),presenting:deleting) { item in
                Button("Revoke",role:.destructive) { run {
                    _ = try await server.get("deleteShare",["id":item.id])
                    links.removeAll { $0.id == item.id }
                } }
            }
    }
}
