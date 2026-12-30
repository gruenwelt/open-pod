import SwiftUI
import PhotosUI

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
            Section("Swipe a song in the landscape or unfolded library") {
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

struct SharedLinks:View {
    let server:Server
    @State private var links = [Reply.Share]()
    @State private var message = ""
    @State private var busy = false
    @State private var editing:Reply.Share?
    @State private var descriptionText = ""
    @State private var deleting:Reply.Share?
    func run(_ job:@escaping () async throws -> Void) {
        busy = true; message = ""
        Task {
            defer { busy = false }
            do { try await job() } catch { message = error.localizedDescription }
        }
    }
    func reload() { run { links = try await server.get("getShares").shares?.share ?? [] } }
    var body:some View {
        List {
            Section {
                Text("Manage links created on Navidrome. Anyone who can reach your server and has a valid link can listen.")
                    .font(.footnote).foregroundStyle(.secondary)
                if !busy && links.isEmpty && message.isEmpty { Text("No links to manage.") }
                Button("Refresh links") { reload() }
                ForEach(links) { item in
                    if let url = item.link { ShareLink(item:url) { Text(item.description ?? url.absoluteString) } }
                    Button("Edit description") { descriptionText = item.description ?? ""; editing = item }
                    Button("Revoke link",role:.destructive) { deleting = item }
                }
            }
            if busy { ProgressView() }
            if !message.isEmpty { Text(message).font(.footnote) }
        }.task { reload() }.disabled(busy).navigationTitle("Shared links").keepNavigationBarVisible()
            .alert("Edit description",isPresented:Binding(get:{editing != nil},set:{ if !$0 { editing = nil } }),presenting:editing) { item in
                TextField("Description",text:$descriptionText)
                Button("Save") { run {
                    _ = try await server.get("updateShare",["id":item.id,"description":descriptionText])
                    links = try await server.get("getShares").shares?.share ?? []
                } }
                Button("Cancel",role:.cancel) {}
            }
            .confirmationDialog("Revoke this link for everyone?",isPresented:Binding(get:{deleting != nil},set:{if !$0 {deleting = nil}}),presenting:deleting) { item in
                Button("Revoke",role:.destructive) { run {
                    _ = try await server.get("deleteShare",["id":item.id])
                    links.removeAll { $0.id == item.id }
                } }
            }
    }
}

struct CoverThumb:View {
    let server:Server
    let record:Record
    let symbol:String
    @State private var image:UIImage?
    var body:some View {
        Group {
            if let image { Image(uiImage:image).resizable().scaledToFill() }
            else { Image(systemName:symbol) }
        }.frame(width:26,height:26).clipShape(RoundedRectangle(cornerRadius:4))
        .task(id:server.scope+(record.coverArt ?? record.id)) {
            image = ArtworkLoader.shared.cached(record,on:server,size:200)
            if image == nil,record.coverArt != nil,!Options.enabled("localPlayback") {
                let loaded = await ArtworkLoader.shared.image(for:record,on:server,size:200)
                if !Task.isCancelled { image = loaded }
            }
        }
    }
}

struct ExploreLibrary:View {
    let server:Server
    @ObservedObject var player:Player
    @State private var roles:Reply.Roles?
    @State private var capabilities = [String]()
    var body:some View {
        List {
            Section("Library") {
                NavigationLink("Filters & smart mixes") { MixBrowser(server:server,player:player) }
                NavigationLink("Folders") { DirectoryBrowser(server:server,player:player,folder:nil) }
                NavigationLink("Listening now") { DiscoveryList(server:server,player:player,title:"Listening now") {
                    try await server.get("getNowPlaying").nowPlaying?.entry ?? []
                } }
                NavigationLink("Radio stations") { StationManager(server:server,player:player,admin:roles?.adminRole == true) }
            }
            if roles?.adminRole == true || roles?.jukeboxRole == true {
                ServerControls(server:server,player:player,roles:roles)
            }
            if !capabilities.isEmpty {
                DisclosureGroup("Server extensions") {
                    ForEach(capabilities.sorted(),id:\.self) { Text($0).font(.footnote) }
                }
            }
        }.navigationTitle("Explore").keepNavigationBarVisible().task {
            guard !Options.enabled("localPlayback") else { return }
            roles = try? await server.get("getUser",["username":server.user]).user
            capabilities = server.extensions
        }
    }
}

private struct SongRows:View {
    let server:Server
    @ObservedObject var player:Player
    let songs:[Record]
    var body:some View {
        ForEach(songs.indices,id:\.self) { i in
            let song = songs[i]
            Button { player.start(songs,i,server) } label: {
                HStack {
                    CoverThumb(server:server,record:song,symbol:"music.note")
                    VStack(alignment:.leading) {
                        Text(song.label).lineLimit(1)
                        Text([song.artist,song.username].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct DiscoveryList:View {
    let server:Server
    @ObservedObject var player:Player
    let title:String
    let load:() async throws -> [Record]
    @State private var songs = [Record]()
    @State private var message:String?
    var body:some View {
        List {
            if let message { Text(message) }
            else if songs.isEmpty { ProgressView() }
            SongRows(server:server,player:player,songs:songs)
        }.navigationTitle(title).task { await refresh() }.refreshable { await refresh() }
    }
    func refresh() async {
        do {
            songs = try await load()
            message = songs.isEmpty ? "No tracks found." : nil
        } catch { message = error.localizedDescription }
    }
}

private struct DirectoryBrowser:View {
    let server:Server
    @ObservedObject var player:Player
    let folder:Record?
    @State private var children = [Record]()
    @State private var message:String?
    var body:some View {
        List {
            if let message { Text(message) }
            else if children.isEmpty { ProgressView() }
            ForEach(children.filter { $0.isDir == true }) { child in
                NavigationLink { DirectoryBrowser(server:server,player:player,folder:child) } label: {
                    HStack { CoverThumb(server:server,record:child,symbol:"folder"); Text(child.label) }
                }
            }
            SongRows(server:server,player:player,songs:children.filter { $0.isDir != true })
        }.navigationTitle(folder?.label ?? "Folders").task {
            do {
                if let folder {
                    children = try await server.get("getMusicDirectory",["id":folder.id]).directory?.child ?? []
                } else {
                    let root = try await server.get("getIndexes",server.library.isEmpty ? [:] : ["musicFolderId":server.library]).indexes
                    var folders = root?.index?.flatMap { $0.artist ?? [] } ?? []
                    for i in folders.indices { folders[i].isDir = true }
                    children = folders + (root?.child ?? [])
                }
                if children.isEmpty { message = "This folder is empty." }
            } catch { message = error.localizedDescription }
        }
    }
}

private struct MixBrowser:View {
    let server:Server
    @ObservedObject var player:Player
    @State private var songs = [Record]()
    @State private var rules = MixRules()
    @State private var mixes = [MixRules]()
    @State private var message = ""
    @State private var loading = true
    @State private var exporting = false
    var key:String { "mixes."+server.scope+"."+server.library }
    func persist() { Options.store.set(try? JSONEncoder().encode(mixes),forKey:key) }
    func filter(_ title:String,_ binding:Binding<String>,_ values:[String]) -> some View {
        Picker(title,selection:binding) {
            Text("All").tag("")
            ForEach(Set(values+[binding.wrappedValue]).subtracting([""]).sorted(),id:\.self) { Text($0).tag($0) }
        }
    }
    var body:some View {
        let matches = songs.filter(rules.matches)
        List {
            if loading { ProgressView("Loading library…") }
            if !message.isEmpty { Text(message) }
            if !mixes.isEmpty {
                Section("On this phone") {
                    ForEach(mixes) { mix in Button(mix.name) { rules = mix } }
                        .onDelete { mixes.remove(atOffsets:$0); persist() }
                }
            }
            Section("Rules") {
                TextField("Song, artist or album",text:$rules.text)
                filter("Genre",$rules.genre,songs.compactMap(\.genre))
                filter("Year",$rules.year,songs.compactMap { $0.year.map(String.init) })
                filter("Composer",$rules.composer,songs.flatMap(\.composers))
                Stepper("Minimum rating: \(rules.rating)",value:$rules.rating,in:0...5)
                Toggle("Favorites only",isOn:$rules.favorites)
                Toggle("Unplayed only",isOn:$rules.unheard)
                Button("Clear filters") { rules = MixRules() }
            }
            Section("Smart mix") {
                TextField("Mix name",text:$rules.name)
                Button("Save rules on this phone") {
                    mixes.removeAll { $0.name == rules.name }
                    rules.id = UUID()
                    mixes.append(rules); persist()
                }.disabled(rules.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button("Create Navidrome playlist from matches") {
                    let name = rules.name
                    exporting = true
                    Task {
                        defer { exporting = false }
                        do {
                            try await Media.shared.createPlaylist(server,name:name,songs:matches)
                            message = "Playlist created. The saved playlist contains today’s matches."
                        } catch { message = error.localizedDescription }
                    }
                }.disabled(exporting || matches.isEmpty || rules.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            Section("\(matches.count) songs") {
                if !matches.isEmpty { Button("Shuffle matches") { player.start(matches.shuffled(),0,server) } }
                SongRows(server:server,player:player,songs:matches)
            }
        }.navigationTitle("Smart mixes").task {
            mixes = (try? JSONDecoder().decode([MixRules].self,from:Options.store.data(forKey:key) ?? Data())) ?? []
            defer { loading = false }
            do { songs = try await server.allSongs().filter { !Options.enabled("hideExplicit") || $0.explicitStatus?.lowercased() != "explicit" } } catch { message = error.localizedDescription }
        }
    }
}

struct TrackDiscovery:View {
    let server:Server
    @ObservedObject var player:Player
    let song:Record
    @State private var notes = ""
    var body:some View {
        List {
            Section(song.label) {
                if let artist = song.artist { LabeledContent("Artist",value:artist) }
                if let album = song.album { LabeledContent("Album",value:album) }
                if let year = song.year { LabeledContent("Year",value:String(year)) }
                if let track = song.track { LabeledContent("Track",value:String(track)) }
                if let count = song.playCount { LabeledContent("Plays",value:String(count)) }
                if !song.composers.isEmpty { LabeledContent("Composer",value:song.composers.joined(separator:", ")) }
                if let path = song.path { Text(path).font(.caption).textSelection(.enabled) }
            }
            if let artist = song.artist {
                NavigationLink("Top songs by "+artist) {
                    DiscoveryList(server:server,player:player,title:artist) {
                        var args = ["artist":artist]
                        if server.extensions.contains("topSongsByArtistId"),let id = song.artistId { args["id"] = id }
                        return try await server.get("getTopSongs",args).topSongs?.song ?? []
                    }
                }
            }
            if server.extensions.contains("sonicSimilarity") {
                NavigationLink("Similar sound") {
                    DiscoveryList(server:server,player:player,title:"Similar sound") {
                        try await server.get("getSonicSimilarTracks",["id":song.id]).sonicMatch?.map(\.entry) ?? []
                    }
                }
                if let current = player.track,!player.radio,current.id != song.id,player.server?.scope == server.scope {
                    NavigationLink("Build a path from "+current.label) {
                        DiscoveryList(server:server,player:player,title:"Sonic path") {
                            try await server.get("findSonicPath",["startSongId":current.id,"endSongId":song.id]).sonicMatch?.map(\.entry) ?? []
                        }
                    }
                }
            }
            if !notes.isEmpty { Section("Album notes") { Text(notes) } }
        }.navigationTitle("Track details").task {
            guard let id = song.albumId,!Options.enabled("localPlayback") else { return }
            if let text = try? await server.get("getAlbumInfo2",["id":id]).albumInfo?.notes {
                notes = text.replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
            }
        }
    }
}

private struct ServerControls:View {
    let server:Server
    @ObservedObject var player:Player
    let roles:Reply.Roles?
    @State private var status = ""
    @State private var busy = false
    func send(_ method:String,_ args:[String:String] = [:]) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let reply = try await server.get(method,args)
                if let scan = reply.scanStatus {
                    status = (scan.scanning == true ? "Scanning" : "Idle")+" · "+String(scan.count ?? 0)+" tracks"
                } else { status = "Command sent." }
            } catch { status = error.localizedDescription }
        }
    }
    var body:some View {
        Section("Server controls") {
            if roles?.adminRole == true {
                Button("Check scan status") { send("getScanStatus") }
                Button("Scan library") { send("startScan") }
            }
            if roles?.jukeboxRole == true {
                DisclosureGroup("Jukebox · server audio") {
                    if let song = player.track,!player.radio,player.server?.scope == server.scope {
                        Button("Add "+song.label) { send("jukeboxControl",["action":"add","id":song.id]) }
                    }
                    Button("Start") { send("jukeboxControl",["action":"start"]) }
                    Button("Stop") { send("jukeboxControl",["action":"stop"]) }
                }
            }
            if !status.isEmpty { Text(status).font(.caption) }
        }.disabled(busy)
    }
}

private struct StationManager:View {
    let server:Server
    @ObservedObject var player:Player
    let admin:Bool
    @State private var stations = [Reply.Radio]()
    @State private var draft:Reply.Radio?
    @State private var message = ""
    func refresh() async {
        do {
            stations = try await server.radioStations()
            message = stations.isEmpty ? "No stations yet." : ""
        } catch { message = error.localizedDescription }
    }
    var body:some View {
        List {
            if admin { Button("Add station") { draft = .init(id:"",name:"",streamUrl:"") } }
            if !message.isEmpty { Text(message) }
            ForEach(stations) { station in
                HStack {
                    Button {
                        do { try player.station(station,server,list:stations) } catch { message = error.localizedDescription }
                    } label: {
                        HStack { CoverThumb(server:server,record:station.record,symbol:"radio"); Text(station.displayName) }
                    }
                    Spacer()
                    if admin { Button("Edit") { draft = station } }
                }.buttonStyle(.borderless)
            }
        }.navigationTitle("Radio").task { await refresh() }.refreshable { await refresh() }
        .sheet(item:$draft,onDismiss:{ Task { await refresh() } }) { station in
            StationForm(server:server,station:station)
        }
    }
}

private struct StationForm:View {
    @State private var photo:PhotosPickerItem?
    @State private var logo:Data?
    @State private var loadingLogo = false
    let server:Server
    let station:Reply.Radio
    @State private var name = ""
    @State private var stream = ""
    @State private var site = ""
    @State private var errorText = ""
    @State private var deleting = false
    @State private var busy = false
    @Environment(\.dismiss) var dismiss
    func valid(_ value:String) -> Bool {
        guard let url = URL(string:value),url.host != nil,url.user == nil,url.password == nil else { return false }
        return ["https","http"].contains(url.scheme)
    }
    func save(_ delete:Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let verb = delete ? "delete" : station.id.isEmpty ? "create" : "update"
                var args = delete ? [:] : ["name":name,"streamUrl":stream,"homePageUrl":site]
                if !station.id.isEmpty { args["id"] = station.id }
                if delete || name != station.name || stream != station.streamUrl || site != (station.homePageUrl ?? "") {
                    _ = try await server.get(verb+"InternetRadioStation",args)
                }
                if !station.streamUrl.isEmpty && (delete || stream != station.streamUrl) {
                    Options.store.removeObject(forKey:server.stationLogoKey(station.streamUrl))
                }
                if !delete { Options.store.set(logo,forKey:server.stationLogoKey(stream)) }
                dismiss()
            } catch { errorText = error.localizedDescription }
        }
    }
    var body:some View {
        NavigationStack {
            Form {
                TextField("Station name",text:$name)
                TextField("Stream URL",text:$stream).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Website (optional)",text:$site).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Section {
                    HStack {
                        if let logo,let image = UIImage(data:logo) {
                            Image(uiImage:image).resizable().scaledToFit().frame(width:56,height:56)
                        }
                        PhotosPicker(selection:$photo,matching:.images) { Text("Choose cover art") }
                        if loadingLogo { ProgressView() }
                    }
                    if logo != nil { Button("Remove custom cover",role:.destructive) { logo = nil; photo = nil } }
                } footer: { Text("Custom artwork stays on this iPhone and overrides the station logo for this stream.") }
                .task(id:photo) {
                    guard let photo else { return }
                    loadingLogo = true
                    defer { loadingLogo = false }
                    guard let data = try? await photo.loadTransferable(type:Data.self), !Task.isCancelled,
                          let image = UIImage(data:data), let small = await image.byPreparingThumbnail(ofSize:CGSize(width:512,height:512)),
                          let jpeg = small.jpegData(compressionQuality:0.85) else {
                        if !Task.isCancelled { errorText = "Could not read the selected photo." }
                        return
                    }
                    if !Task.isCancelled { logo = jpeg; errorText = "" }
                }
                if !errorText.isEmpty { Text(errorText) }
                if !station.id.isEmpty {
                    Button("Delete station",role:.destructive) { deleting = true }
                        .confirmationDialog("Delete this station for everyone?",isPresented:$deleting,titleVisibility:.visible) {
                            Button("Delete",role:.destructive) { save(true) }
                        }
                }
            }.navigationTitle("Radio station").toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Save") { save(false) }.disabled(loadingLogo || !valid(stream) || (!site.isEmpty && !valid(site)) || name.trimmingCharacters(in:.whitespaces).isEmpty)
                }
            }
        }.disabled(busy).onAppear { logo = Options.store.data(forKey:server.stationLogoKey(station.streamUrl)); name = station.name; stream = station.streamUrl; site = station.homePageUrl ?? "" }
    }
}
