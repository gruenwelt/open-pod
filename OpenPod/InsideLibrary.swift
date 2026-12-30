import SwiftUI
import AVFoundation
import AVKit

struct AudioPicker: UIViewRepresentable {
    func makeUIView(context:Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.activeTintColor = .systemBlue
        picker.tintColor = .label
        picker.prioritizesVideoDevices = false
        return picker
    }
    func updateUIView(_ picker:AVRoutePickerView, context:Context) {}
}

extension Record {
    var credit: String {
        [artist,album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:" · ")
    }
}

struct MovingLabel: View {
    let value:String
    let size:CGFloat
    var bold = false
    var heavy = false
    var tracking:CGFloat = 0
    var leading = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var width:CGFloat = 0
    @ViewState private var start = Date()

    var body: some View {
        let weight:Font.Weight = heavy ? .heavy : bold ? .bold : .regular
        let label = Text(value).font(.system(size:size,weight:weight)).tracking(tracking).lineLimit(1)
        GeometryReader { geo in
            let travel = max(0,width - geo.size.width)
            ZStack {
                label.fixedSize().hidden().background {
                    GeometryReader { measure in
                        Color.clear.onChange(of:measure.size.width,initial:true) { _,w in
                            width = w
                            start = Date()
                        }
                    }
                }
                if travel > 0.5 && !reduceMotion {
                    TimelineView(.animation(minimumInterval:1.0/30)) { tick in
                        let duration = Double(travel)/26
                        let phase = tick.date.timeIntervalSince(start).truncatingRemainder(dividingBy:2*duration+3)
                        let distance = max(0,min(duration,min(phase-1.5,2*duration+3-phase)))
                        label.fixedSize().frame(width:geo.size.width,alignment:.leading)
                            .offset(x:-CGFloat(distance*26))
                    }
                } else {
                    label.frame(width:geo.size.width,alignment:leading ? .leading : .center)
                }
            }.frame(width:geo.size.width,height:geo.size.height).clipped()
        }.frame(height:size+4).id(value)
    }
}


private struct BrushedMetal: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        LinearGradient(colors:(scheme == .dark ? [0.12,0.19,0.24,0.19,0.12] : [0.69,0.83,0.92,0.80,0.68]).map { Color(white:$0) },startPoint:.leading,endPoint:.trailing)
            .overlay {
                Canvas { ctx,size in
                    for y in 0..<Int(size.height*2) {
                        let f = sin(Double(y)*172.65)*439.37
                        let x = (f-floor(f))*size.width
                        let shade = (sin(f)>0 ? Color.white : Color.primary).opacity(0.085)
                        ctx.fill(Path(CGRect(x:0,y:Double(y)/2,width:size.width,height:0.5)),
                                 with:.linearGradient(Gradient(colors:[.clear,shade,.clear]),startPoint:CGPoint(x:x-size.width*0.65,y:0),endPoint:CGPoint(x:x+size.width*0.65,y:0)))
                    }
                }
            }
    }
}

@Observable final class LibraryPosition {
    var selection = "Navidrome"
    var artist = ""
    var album = ""
    var query = ""
    var browsing = true
    var sortKey = ""
    var ascending = true
    var radioFolder:RadioFolder = .root
    var tracks = [Record]()
    var playlists = [Record]()
    var stations = [Reply.Radio]()
    var loadedSelection = ""
    var folder:String?
    var topRow:Int?
    var sidebar:String?
    var radioTop:String?
    var defaultOrder:String?
}

struct InsideLibrary: View {
    @ObservedObject var player: Player
    let server: Server?
    @Bindable var position:LibraryPosition
    let settingsRevision:Int
    @ViewState private var forced = false
    private func forceRefresh() { forced = true; refresh += 1 }
    let connect: () -> Void
    var preferences:()->Void = {}
    @Environment(\.colorScheme) private var scheme
    private var dark:Bool { scheme == .dark }
    private var paper:Color { Color(.systemBackground) }
    @ObservedObject var media = Media.shared
    @ObservedObject private var transfers = Transfers.shared
    @ViewState private var radioPanel:RadioPanel?
    @ObservedObject private var radioFavorites = RadioFavorites.shared
    private var loadedSelection:String { get { position.loadedSelection } nonmutating set { position.loadedSelection = newValue } }
    @ViewState private var shortcutHelp:ShortcutHelp?
    @ViewState private var toolSong:Record?
    @ViewState private var playlistRequest:CollectionScope?
    @AppStorage("defaultSort") var defaultSort = ""
    @AppStorage("interval") var interval = 0
    var favoriteChanged: (String,String?) -> Void = { _,_ in }
    var showNowPlaying: () -> Void
    var phoneLandscape = false
    @ViewState private var activeBrowser: String?
    @FocusState private var searching: Bool
    @ViewState private var changing = Set<String>()
    @ViewState private var creating = false
    @ViewState private var playlistName = ""
    @ViewState private var firstSong: Record?
    @ViewState private var savingList = false
    private var tracks:[Record] { get { position.tracks } nonmutating set { position.tracks = newValue } }
    private var playlists:[Record] { get { position.playlists } nonmutating set { position.playlists = newValue } }
    @AppStorage("hideExplicit") var clean = false
    @AppStorage("showRecent") var recent = true
    @AppStorage("showPopular") var popular = true
    @AppStorage("showAdded") var added = true
    @AppStorage("leftGesture") var left = "Play next"
    @AppStorage("rightGesture") var right = "Playlist"
    private var selection:String { get { position.selection } nonmutating set { position.selection = newValue } }
    private var artist:String { get { position.artist } nonmutating set { position.artist = newValue } }
    private var album:String { get { position.album } nonmutating set { position.album = newValue } }
    private var query:String { get { position.query } nonmutating set { position.query = newValue } }
    private var browsing:Bool { get { position.browsing } nonmutating set { position.browsing = newValue } }
    private var sortKey:String { get { position.sortKey } nonmutating set { position.sortKey = newValue } }
    private var ascending:Bool { get { position.ascending } nonmutating set { position.ascending = newValue } }
    @ViewState private var loading = false
    @ViewState private var refresh = 0
    @ViewState private var message = ""
    private let blue = Color(red:0.39,green:0.25,blue:0.76)
    private let edge = Color(white:0.38)
    private var chrome: LinearGradient {
        LinearGradient(colors:dark ? [Color(white:0.32),Color(white:0.19)] : [.white,Color(white:0.95),Color(white:0.82)],startPoint:.top,endPoint:.bottom)
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing:phoneLandscape ? 3 : 6) {
                // Keep the Duo's outer controls clear of the rounded display corners.
                toolbar
                    .padding(.horizontal,phoneLandscape ? 0 : 20)
                    .padding(.top,phoneLandscape ? 2 : 6)
                HStack(spacing:phoneLandscape ? 6 : 8) {
                    sidebar.frame(width:phoneLandscape ? min(180,max(146,geo.size.width*0.215)) : max(142,geo.size.width*0.19))
                    workspace
                }
                footer.padding(.horizontal,phoneLandscape ? 4 : 12).padding(.bottom,phoneLandscape ? 0 : 5)
            }.padding(.horizontal,phoneLandscape ? 6 : 10).padding(.bottom,phoneLandscape ? 0 : 8)
                .font(.system(size:14)).buttonStyle(.plain)
        }
        .background(BrushedMetal().ignoresSafeArea())
        .onAppear { radioFavorites.use(server) }
        .onChange(of:server?.scope) { _,_ in radioFavorites.use(server) }
        .alert("New Navidrome playlist",isPresented:$creating) {
            TextField("Playlist name",text:$playlistName)
            Button("Cancel",role:.cancel) {}
            Button("Create") { createPlaylist() }.disabled(playlistName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        } message: { Text(firstSong.map { "Start with " + $0.label } ?? "Long-press a song to add it later.") }
        // Only the mounted library updates the wheel. Browsing and pausing
        // leave its current page intact, even across a fold or rotation.
        .onReceive(player.didSelectItem) { showNowPlaying() }
        .onChange(of:player.playRevision) { _,_ in
            if selection == "Recently Played" { refresh += 1 }
        }
        .sheet(item:$radioPanel) { panel in
            if let server { RadioDiscovery(panel:panel,player:player,server:server) }
        }
        .sheet(item:$shortcutHelp) { $0 }
        .sheet(item:$toolSong) { song in
            if let server { NavigationStack { TrackTools(player:player,s:server,song:song,showsDone:true,onRating:{ id,score in
                for i in tracks.indices where tracks[i].id == id { tracks[i].userRating = score }
            },onLibraryChange:{ refreshPlaylists() }) } }
        }
        .sheet(item:$playlistRequest) { request in
            if let server {
                AddToPlaylistView(server:server, collection:request) { list,_ in
                    if let index = playlists.firstIndex(where:{ $0.id == list.id }) { playlists[index] = list }
                    else { playlists.append(list) }
                    if selection == "list:" + list.id { refresh += 1 }
                }
            }
        }
        .onChange(of:media.downloadsRevision) { _,_ in
            if selection == "Downloads" { refresh += 1 }
        }
        .task(id:[refresh,settingsRevision,interval]) {
            await load()
            guard interval > 0, let server else { return }
            while !Task.isCancelled {
                let snapshot = await server.catalogue.snapshot(server)
                let period = Double(interval*60)
                let remaining = snapshot.map { period - Date().timeIntervalSince($0.saved) } ?? period
                // After a failed sync, wait a full interval before retrying.
                let delay = remaining > 0 ? min(period,remaining) : period
                do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                await load()
            }
        }
    }

    func refreshPlaylists() {
        guard let server else { return }
        Task {
            guard let lists = try? await server.get("getPlaylists").playlists?.playlist else { return }
            playlists = lists
        }
    }
    func download(_ scope:CollectionScope) {
        guard let server else { return }
        Task {
            do {
                if case .song(let song) = scope { try Transfers.shared.enqueue(server,song) }
                else { _ = try await media.download(server,scope) }
            } catch { player.issue = error.localizedDescription }
        }
    }
    func heart(_ song:Record) {
        guard let server, changing.insert(song.id).inserted else { return }
        Task {
            defer { changing.remove(song.id) }
            do {
                let add = song.starred == nil
                _ = try await server.get(add ? "star":"unstar",["id":song.id])
                let stamp = add ? ISO8601DateFormatter().string(from:Date()) : nil
                favoriteChanged(song.id,stamp)
                for i in tracks.indices where tracks[i].id == song.id { tracks[i].starred = stamp }
                if !add && selection == "Favorites" { tracks.removeAll { $0.id == song.id } }
            } catch { player.issue = error.localizedDescription }
        }
    }

    func newList(_ song:Record? = nil) {
        guard server != nil else { connect(); return }
        firstSong = song
        playlistName = ""
        creating = true
    }

    func createPlaylist() {
        guard let server, !savingList else { return }
        let name = playlistName.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var args = ["name":name]
        args["songId"] = firstSong?.id
        savingList = true
        Task {
            defer { savingList = false }
            do {
                _ = try await server.get("createPlaylist",args)
                let updated = try await server.get("getPlaylists")
                playlists = updated.playlists?.playlist ?? []
            } catch { player.issue = error.localizedDescription }
        }
    }

    func appendSong(_ song:Record,to list:Record) {
        guard list.readonly != true else { return }
        guard let server, !savingList else { return }
        savingList = true
        Task {
            defer { savingList = false }
            do {
                _ = try await server.get("updatePlaylist",["playlistId":list.id,"songIdToAdd":song.id])
                if selection == "list:"+list.id { refresh += 1 }
            } catch { player.issue = error.localizedDescription }
        }
    }

    func roundControl(_ icon:String,_ title:String,_ size:CGFloat = 36,hold:(() -> Void)? = nil,release:(() -> Void)? = nil,_ action:@escaping () -> Void) -> some View {
        HoldButton(action:action,hold:hold,release:release) {
            Image(systemName:icon).font(.system(size:size*0.37,weight:.bold)).foregroundStyle(Color(white:0.29))
                .frame(width:size,height:size)
                .background(.linearGradient(colors:[Color(white:0.73),Color(white:0.9),.white],startPoint:.top,endPoint:.bottom),in:Circle())
                .overlay(Circle().stroke(edge,lineWidth:1))
                .padding(4).background(.linearGradient(colors:[edge,.white],startPoint:.top,endPoint:.bottom),in:Circle())
                .contentShape(Rectangle())
        }.accessibilityLabel(title)
    }

    private var toolbarHeight: CGFloat { phoneLandscape ? 60 : 88 }

    var toolbar: some View {
        GeometryReader { geo in
            let side = phoneLandscape ? min(211,max(152,geo.size.width*0.26)) : min(226,max(168,geo.size.width*0.27))
            let editing = searching || !query.isEmpty
            let searchWidth = editing ? max(side,phoneLandscape ? 174 : 208) : side
            HStack(spacing:8) {
                VStack(spacing:0) {
                    HStack(spacing:5) {
                        roundControl("backward.fill","Previous",hold:{ player.beginScrub(-1) },release:{ player.stopScrub() }) { player.skip(-1) }
                        roundControl(player.playing ? "pause.fill":"play.fill","Play or pause") {
                            if player.track == nil { play(0) } else { player.toggle() }
                        }
                        roundControl("forward.fill","Next",hold:{ player.beginScrub(1) },release:{ player.stopScrub() }) { player.skip(1) }
                    }
                    if !phoneLandscape {
                        HStack(spacing:4) {
                            Image(systemName:"speaker.fill")
                            Slider(value:$player.outputVolume,in:0...1)
                                .frame(height:44).contentShape(Rectangle())
                                .tint(.secondary).accessibilityLabel("Open Pod volume")
                            Image(systemName:"speaker.wave.3.fill")
                        }.font(.system(size:11)).frame(width:142,height:44)
                    }
                }.frame(width:side,alignment:.leading)
                Spacer(minLength:0)
                display
                Spacer(minLength:0)
                HStack(spacing:4) {
                    HStack(spacing:0) {
                        TextField("",text:$position.query)
                            .focused($searching).submitLabel(.search).onSubmit { searching = false }
                            .textFieldStyle(.plain).padding(.leading,19)
                            .overlay(alignment:.leading) { Image(systemName:"magnifyingglass").foregroundStyle(.secondary).allowsHitTesting(false) }
                            .padding(.leading,11).frame(height:44)
                            .contentShape(Rectangle()).onTapGesture { searching = true }
                            .autocorrectionDisabled().accessibilityLabel("Search library")
                        if !query.isEmpty {
                            Button { query = ""; searching = false } label: {
                                Image(systemName:"xmark.circle.fill").font(.body).foregroundStyle(.secondary)
                                    .frame(width:44,height:44).contentShape(Rectangle())
                            }.accessibilityLabel("Remove")
                        }
                    }
                    .frame(maxWidth:156)
                    .background {
                        Capsule().fill(paper).overlay(Capsule().stroke(edge))
                            .padding(4).background(.linearGradient(colors:[edge,.white],startPoint:.top,endPoint:.bottom),in:Capsule())
                    }
                    if !phoneLandscape {
                        roundControl(browsing ? "eye.fill":"eye.slash","Browse") { browsing.toggle() }
                    }
                    AudioPicker().frame(width:44,height:44)
                        .background(chrome,in:Circle()).overlay(Circle().stroke(edge).allowsHitTesting(false))
                }.frame(width:searchWidth,alignment:.trailing)
            }.frame(width:geo.size.width,height:toolbarHeight)
        }.frame(height:toolbarHeight).font(.system(size:14))
    }

    private var display: some View {
        VStack(spacing:0) {
            if let song = player.track {
                if player.radio {
                    MovingLabel(value:song.label,size:15,bold:true)
                    if let now = player.radioNowPlaying { MovingLabel(value:now,size:13) }
                    if !phoneLandscape { Text("Live radio").font(.caption).padding(.top,4) }
                } else {
                    if phoneLandscape {
                        HStack(spacing:10) {
                            trackSummary(song)
                            VStack(spacing:0) {
                                seekSlider.padding(.vertical,-3)
                                Text(time(player.seconds) + " / " + time(player.duration))
                                    .font(.system(size:12)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                    .accessibilityHidden(true)
                            }
                            .padding(.bottom,6)
                            .frame(maxWidth:134)
                        }
                    } else {
                        trackSummary(song)
                        HStack(spacing:8) {
                            Text(time(player.seconds)).monospacedDigit()
                            seekSlider
                            Text(time(player.duration)).monospacedDigit()
                        }.frame(height:44).font(.system(size:12)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
            } else {
                Image(systemName:"music.note.list").font(.system(size:25,weight:.medium))
                    .opacity(0.55).accessibilityHidden(true)
            }
        }.padding(.horizontal,phoneLandscape ? 24 : 28).foregroundStyle(.black)
            .frame(maxWidth:460).frame(height:toolbarHeight)
            .background(.linearGradient(colors:[Color(red:0.89,green:0.91,blue:0.78),Color(red:0.79,green:0.81,blue:0.62)],startPoint:.top,endPoint:.bottom),in:Capsule())
            .overlay(Capsule().strokeBorder(.black.opacity(0.4)).allowsHitTesting(false))
            .overlay(Capsule().stroke(.black.opacity(0.4),lineWidth:5).blur(radius:3).offset(y:2).clipShape(Capsule()).allowsHitTesting(false))
    }

    private var seekSlider: some View {
        Slider(value:Binding(get:{player.seconds},set:{player.seek($0)}),in:0...max(1,player.duration))
            .frame(height:44).contentShape(Rectangle())
            .tint(.secondary).accessibilityLabel("Playback position")
            .accessibilityValue(time(player.seconds) + " / " + time(player.duration))
    }

    private func trackSummary(_ song: Record) -> some View {
        TrackPress(action:{ toolSong=song },hold:{ toolSong=song }) {
            VStack(spacing:1) {
                MovingLabel(value:song.label,size:14,bold:true)
                let credit = phoneLandscape ? (song.artist ?? song.album ?? "") : song.credit
                if !credit.isEmpty { MovingLabel(value:credit,size:13) }
            }.frame(height:44)
        }
    }

    func choose(_ key:String) {
        guard key != selection else { return }
        position.topRow = nil; position.radioTop = nil
        radioFolder = .root; selection = key
        query = ""; artist = ""; album = ""; sortKey = key == "Recently Played" ? "Last played" : key == "Navidrome" ? defaultSort : ""; ascending = key != "Recently Played"
        refresh += 1
    }

    func source(_ key:String,_ name:String,_ icon:String,_ color:Color) -> some View {
        Button { choose(key) } label:{
            HStack(spacing:7) {
                if let server, let list = playlists.first(where:{ "list:"+$0.id == key }), list.coverArt != nil {
                    CoverThumb(server:server,record:list,symbol:icon)
                } else { Image(systemName:icon).foregroundStyle(color).frame(width:16) }
                Text(key.hasPrefix("list:") ? name : NSLocalizedString(name,comment:"")).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength:0)
                if selection == key { Image(systemName:"checkmark").bold() }
            }.padding(.horizontal,7).frame(height:44)
                .foregroundStyle(selection == key ? Color.white : Color.primary)
                .background(selection == key ? blue : paper)
        }.id(key)
    }

    var sidebar: some View {
        VStack(spacing:0) {
            Text("Source").font(phoneLandscape ? .system(size:13,weight:.semibold) : .body).frame(maxWidth:.infinity).frame(height:phoneLandscape || selection == "Radio" || !browsing ? 44 : 28).background(chrome)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    source("Navidrome","Navidrome","music.note.house.fill",.yellow)
                    source("Radio","Radio","antenna.radiowaves.left.and.right",.orange)
                    source("Queue","Play Queue","ipod",.gray)
                    source("Downloads","Downloads","arrow.down.circle.fill",.blue)
                    HStack {
                        Text("PLAYLISTS").font(.caption.bold()).foregroundStyle(.secondary)
                        Spacer()
                        Button { newList() } label: { Image(systemName:"plus").bold().frame(width:44,height:44).contentShape(Rectangle()) }
                            .accessibilityLabel("New playlist").disabled(savingList)
                    }.padding(.leading,8)
                    if added { source("Recently Added","Recently Added","sparkles",.orange) }
                    source("Favorites","Favorites","heart.fill",.pink)
                    if recent { source("Recently Played","Recently Played","clock.arrow.circlepath",.green) }
                    if popular { source("Most Played","Most Played","chart.bar.fill",.purple) }
                    ForEach(playlists) { list in
                        source("list:"+list.id,list.label,"music.note.list",.indigo)
                            .contextMenu { Button("Create Siri Shortcut") { shortcutHelp = ShortcutHelp(kind:"Playlist",name:list.label) } }
                    }
                }.scrollTargetLayout()
            }.scrollPosition(id:$position.sidebar,anchor:.top)
        }.background(paper).border(edge)
    }

    var matching: [Record] {
        let items = selection == "Queue" ? player.queue : clean && selection == "Navidrome" ? tracks.filter { $0.explicitStatus?.lowercased() != "explicit" } : tracks
        guard !query.isEmpty else { return items }
        return items.filter { [$0.label,$0.artist ?? "",$0.album ?? "",$0.genre ?? ""].joined(separator:" ").localizedCaseInsensitiveContains(query) }
    }
    var byArtist: [Record] { artist.isEmpty ? matching : matching.filter { $0.artist == artist } }
    var visible: [Record] {
        let items = album.isEmpty ? byArtist : byArtist.filter { $0.album == album }
        guard !sortKey.isEmpty else { return items }
        if sortKey == "Last played" { return ascending ? Array(items.reversed()) : items }
        return items.sorted { a,b in
            let lhs = ascending ? a : b, rhs = ascending ? b : a
            if sortKey == "Time" { return (lhs.duration ?? 0) < (rhs.duration ?? 0) }
            return value(lhs,sortKey).localizedStandardCompare(value(rhs,sortKey)) == .orderedAscending
        }
    }
    func time(_ seconds:Double) -> String {
        let n = Int(max(0,seconds))
        return n >= 3600 ? String(format:"%d:%02d:%02d",n/3600,n/60%60,n%60) : String(format:"%d:%02d",n/60,n%60)
    }
    func value(_ row:Record,_ column:String) -> String {
        switch column {
        case "Artist": return row.artist ?? ""
        case "Album": return row.album ?? ""
        case "Genre": return row.genre ?? ""
        case "Last played":
            guard let stamp = row.played, let date = Server.playDate(stamp) else { return "—" }
            return date.formatted(.dateTime.month(.abbreviated).day().hour().minute().second())
        case "Time": return time(row.duration ?? 0)
        default: return row.label
        }
    }
    func play(_ index:Int) {
        if selection == "Radio", let first = visibleStations.first { tune(first); return }
        let items = visible
        guard let server,items.indices.contains(index) else { return }
        player.start(items,index,server)
    }
    func browserTarget(_ title:String,_ name:String) -> CollectionScope? {
        guard !name.isEmpty else { return nil }
        if title == "Artist", let id = matching.first(where:{ $0.artist == name })?.artistId { return .artist(id:id,name:name) }
        if title == "Album", let id = matching.first(where:{ $0.album == name })?.albumId { return .album(id:id,name:name) }
        return nil
    }
    func browser(_ title:String,_ values:[String],_ chosen:String) -> some View {
        let names = [""] + Set(values.filter { !$0.isEmpty }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return VStack(spacing:0) {
            Text(NSLocalizedString(title,comment:"")).frame(maxWidth:.infinity).frame(height:28).background(chrome)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(names,id:\.self) { name in
                        Button {
                            if title == "Artist" { artist = name; album = "" } else { album = name }
                            activeBrowser = nil
                        } label:{
                            Text(name.isEmpty ? NSLocalizedString("All",comment:"") : name).lineLimit(1).padding(.horizontal,6)
                                .frame(maxWidth:.infinity,alignment:.leading).frame(height:44)
                                .foregroundStyle(chosen == name ? Color.white : Color.primary)
                                .background(chosen == name ? Color(white:0.46) : paper)
                        }.contextMenu {
                            if let target = browserTarget(title,name) {
                                Button(target.playlistActionName) { playlistRequest = target }
                                Button("Create Siri Shortcut") { shortcutHelp = ShortcutHelp(kind:title,name:name) }
                                Button(target.actionName) { download(target) }
                            }
                        }
                    }
                }
            }
        }.background(paper).border(edge)
    }

    // Keep filters accessible without reserving two permanent lists above the songs.
    private func phoneFilter(_ title:String,_ choice:String) -> some View {
        Button {
            searching = false
            activeBrowser = title
        } label: {
            HStack(spacing:7) {
                Image(systemName:title == "Artist" ? "music.mic" : "square.stack")
                Text(NSLocalizedString(title,comment:"")).fontWeight(.semibold)
                Text(choice.isEmpty ? NSLocalizedString("All",comment:"") : choice)
                    .foregroundStyle(choice.isEmpty ? Color.secondary : Color.primary)
                Spacer(minLength:0)
                Image(systemName:"chevron.down").font(.caption.bold())
            }
            .font(.system(size:13)).lineLimit(1).padding(.horizontal,10)
            .frame(maxWidth:.infinity).frame(height:44)
            .background(chrome).border(edge).contentShape(Rectangle())
        }
        .popover(isPresented:Binding(get:{ activeBrowser == title },set:{ if !$0 { activeBrowser = nil } })) {
            browser(title,title == "Artist" ? matching.compactMap(\.artist) : byArtist.compactMap(\.album),choice)
                .frame(width:300,height:230)
                .buttonStyle(.plain)
                .presentationCompactAdaptation(.popover)
        }
    }

    private var stations:[Reply.Radio] { get { position.stations } nonmutating set { position.stations = newValue } }
    private var radioFolder:RadioFolder { get { position.radioFolder } nonmutating set {
        if position.radioFolder != newValue { position.radioTop = nil }
        position.radioFolder = newValue
    } }
    private var radioMatches:[Reply.Radio] {
        stations.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || ($0.info.code.map(StationName.country) ?? "").localizedCaseInsensitiveContains(query) }
    }
    private var historyIDs:[String] { server.map { RadioFolder.history($0.scope) } ?? [] }
    private var visibleStations:[Reply.Radio] {
        if radioFolder == .recent { return radioFolder.stations(in:radioMatches,favorites:radioFavorites.ids,recent:historyIDs) }
        return radioFavorites.sorted(radioFolder.stations(in:radioMatches,favorites:radioFavorites.ids))
    }
    func tune(_ station:Reply.Radio) {
        guard let server else { return }
        do { try player.station(station,server,list:visibleStations) }
        catch { player.issue = error.localizedDescription }
    }
    var workspace: some View {
        GeometryReader { g in
            if selection == "Radio", server != nil {
                VStack(spacing:0) {
                    HStack {
                        if radioFolder != .root {
                            Button { radioFolder = .root;query="" } label:{ Label("Radio",systemImage:"chevron.left").frame(minWidth:44,minHeight:44).contentShape(Rectangle()) }
                            Spacer();Text(radioFolder.title);Spacer()
                        } else { Text("Radio"); Spacer() }
                        Button { radioPanel = .saved } label: { Image(systemName:"bookmark.fill").frame(width:44,height:44) }.accessibilityLabel("Saved Songs")
                        if player.radio {
                            Button { radioPanel = .identify } label: { Image(systemName:"waveform.badge.magnifyingglass").frame(width:44,height:44) }.accessibilityLabel("Identify or save song")
                        }
                    }.padding(.horizontal,8).frame(maxWidth:.infinity).frame(height:44).background(chrome)
                    if loading && stations.isEmpty { ProgressView().padding() }
                    else if radioFolder == .favorites && visibleStations.isEmpty && query.isEmpty {
                        FavoriteHint().padding()
                    } else if radioMatches.isEmpty || (radioFolder != .root && visibleStations.isEmpty) {
                        Text(NSLocalizedString(message.isEmpty ? (stations.isEmpty ? "No radio stations configured on Navidrome." : "No matching stations") : message,comment:"")).padding()
                        Button("Refresh") { forceRefresh() }.buttonStyle(.bordered).controlSize(.large)
                    } else {
                        ScrollView {
                            LazyVStack(spacing:0) {
                                if radioFolder == .root {
                                    ForEach(RadioFolder.folders(radioMatches,recent:historyIDs)) { folder in
                                        Button { radioFolder=folder;query="" } label:{
                                            HStack {
                                                if folder == .recent { Image(systemName:"clock") }
                                                else if folder == .favorites { Image(systemName:"heart.fill").foregroundStyle(.pink) }
                                                else { Image(systemName:"globe") }
                                                Text(folder.title)
                                                Spacer()
                                                Image(systemName:"chevron.right")
                                            }
                                                .padding(.horizontal,12).frame(height:44).contentShape(Rectangle())
                                        }
                                        Divider()
                                    }
                                }
                                ForEach(visibleStations) { station in
                                    let active = player.radio && player.track?.id == station.id
                                    let favorite = radioFavorites.isFavorite(station.id)
                                    HStack(spacing:0) {
                                        Button { tune(station) } label: {
                                            HStack {
                                                if let server,station.coverArt != nil {
                                                    CoverThumb(server:server,record:station.record,symbol:"radio")
                                                } else { Image(systemName:active && player.playing ? "speaker.wave.2.fill" : "play.fill") }
                                                VStack(alignment:.leading,spacing:1) {
                                                    if active {
                                                        MovingLabel(value:station.displayName,size:17,leading:true)
                                                    } else {
                                                        Text(station.displayName).lineLimit(1)
                                                    }
                                                    if !station.tagLine.isEmpty { Text(station.tagLine).font(.caption).opacity(0.82) }
                                                    if active, let now = player.radioNowPlaying {
                                                        MovingLabel(value:now,size:12,leading:true).opacity(0.85)
                                                    }
                                                }.frame(maxWidth:.infinity,alignment:.leading)
                                            }.padding(.horizontal,12).frame(minHeight:44).contentShape(Rectangle())
                                        }
                                        .contextMenu { Button("Create Siri Shortcut") { shortcutHelp = ShortcutHelp(kind:"Station",name:station.displayName) } }
                                        Button { radioFavorites.toggle(station.id) } label: {
                                            Image(systemName:favorite ? "heart.fill" : "heart")
                                                .foregroundStyle(active ? Color.white : favorite ? Color.pink : Color.gray)
                                                .frame(width:44,height:44).contentShape(Rectangle())
                                        }.accessibilityLabel((favorite ? "Remove " : "Add ") + station.displayName + (favorite ? " from favorites" : " to favorites"))
                                    }.background(active ? blue : paper).foregroundStyle(active ? Color.white : Color.primary)
                                    Divider()
                                }
                            }.scrollTargetLayout()
                        }
                        .scrollPosition(id:$position.radioTop,anchor:.top)
                        // A short station list must not inherit the directory's scroll offset.
                        .id(radioFolder.id)
                    }
                    Spacer(minLength:0)
                }.frame(width:g.size.width,height:g.size.height).background(paper).border(edge)
            } else if server != nil && !loading && tracks.isEmpty && message.isEmpty && selection == "Favorites" {
                FavoriteHint().frame(width:g.size.width,height:g.size.height).background(paper).border(edge)
            } else if server != nil && !loading && tracks.isEmpty && message.isEmpty && selection.hasPrefix("list:") {
                VStack(spacing:4) {
                    PlaylistHint()
                    Button { choose("Navidrome") } label: {
                        Label("Navidrome",systemImage:"music.note.house.fill").padding(.horizontal).frame(minHeight:44).background(chrome,in:Capsule()).overlay(Capsule().stroke(edge))
                    }
                }.frame(width:g.size.width,height:g.size.height).background(paper).border(edge)
            } else if server != nil && !loading && message.isEmpty && ((selection == "Queue" && player.queue.isEmpty) || (tracks.isEmpty && ["Downloads","Recently Played","Most Played","Recently Added"].contains(selection))) {
                let downloads = selection == "Downloads"
                let queue = selection == "Queue"
                let added = selection == "Recently Added"
                VStack(spacing:8) {
                    Label(LocalizedStringKey(downloads ? "No downloads yet" : queue ? "Your queue is empty" : added ? "No new songs" : "Nothing played yet"),systemImage:downloads ? "arrow.down.circle" : queue ? "music.note.list" : "clock").font(.headline)
                    Text(LocalizedStringKey(downloads ? "Press and hold a song in the library, then choose Download locally." : queue ? "Play a song or add one to the queue." : added ? "Add songs to your Navidrome library." : "Play songs to build your listening history.")).font(.subheadline)
                }.multilineTextAlignment(.center).padding(.horizontal,12).frame(width:g.size.width,height:g.size.height).background(paper).border(edge)
            } else if server == nil || (!loading && tracks.isEmpty && selection != "Queue") {
                VStack(spacing:14) {
                    Image(systemName:"music.note.list").font(.system(size:34)).foregroundStyle(.secondary)
                    Text(NSLocalizedString(server == nil ? "Connect your Navidrome library" : !message.isEmpty ? message : "No songs here yet",comment:"")).font(.headline)
                    Button {
                        if server == nil { connect() } else { forceRefresh() }
                    } label: {
                        Text(LocalizedStringKey(server == nil ? "Connect to Navidrome":"Refresh"))
                            .padding(.horizontal,15).frame(minHeight:44).background(chrome,in:Capsule()).overlay(Capsule().stroke(edge))
                    }
                }.multilineTextAlignment(.center).padding().frame(width:g.size.width,height:g.size.height).background(paper).border(edge)
            } else {
                VStack(spacing:phoneLandscape ? 0 : 5) {
                    if phoneLandscape {
                        HStack(spacing:6) {
                            phoneFilter("Artist",artist)
                            phoneFilter("Album",album)
                        }
                    } else if browsing {
                        HStack(spacing:0) {
                            browser("Artist",matching.compactMap(\.artist),artist)
                            browser("Album",byArtist.compactMap(\.album),album)
                        }.frame(height:min(204,g.size.height*0.41))
                    }
                    table(width:g.size.width)
                }
            }
        }.onChange(of:query) { _,_ in artist = ""; album = "" }
    }

    func swipe(_ action:String,_ song:Record) {
        guard let server else { return }
        switch action {
        case "Play next","Queue":player.enqueue(song,on:server,next:action == "Play next")
        case "Playlist":playlistRequest = .song(song)
        case "Download":download(.song(song))
        case "Track tools":toolSong = song
        default:return
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }
    func table(width:CGFloat) -> some View {
        let rows = visible
        let columns = selection == "Recently Played" ? (width > 580 ? ["Song","Time","Artist","Album","Last played"] : ["Song","Artist","Last played"]) : width > (phoneLandscape ? 680 : 580) ? ["Song","Time","Artist","Album","Genre"] : ["Song","Time","Artist","Album"]
        let rowHeight: CGFloat = 44
        func columnWidth(_ key:String) -> CGFloat? {
            switch key {
            case "Time": return 52
            case "Song": return width * (columns.count == 5 ? 0.29 : 0.33)
            case "Genre": return width * 0.15
            default: return nil
            }
        }
        return VStack(spacing:0) {
            HStack(spacing:0) {
                ForEach(columns,id:\.self) { key in
                    Button {
                        ascending = sortKey == key ? !ascending : true
                        sortKey = key
                    } label:{
                        Text(NSLocalizedString(key,comment:"") + (sortKey == key ? (ascending ? " ↑":" ↓") : "")).lineLimit(1).minimumScaleFactor(0.75).padding(.leading,5)
                            .frame(maxWidth:.infinity,alignment:.leading).frame(height:rowHeight)
                            .background(sortKey == key ? AnyShapeStyle(blue.opacity(0.35)) : AnyShapeStyle(chrome))
                            .border(.gray.opacity(0.3),width:0.5)
                    }.frame(width:columnWidth(key))
                }
                Image(systemName:"heart").frame(width:44,height:rowHeight).background(chrome).accessibilityLabel("Favorites")
            }
            if loading && rows.isEmpty { ProgressView().padding() }
            if rows.isEmpty && !loading { Text("No matching songs").padding() }
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(rows.indices,id:\.self) { index in
                        let row = rows[index]
                        let active = row.id == player.track?.id
                        HStack(spacing:0) {
                        TrackPress(action:{ play(index) },hold:{ toolSong=row }){
                            HStack(spacing:0) {
                                ForEach(columns,id:\.self) { key in
                                    HStack(spacing:4) {
                                        if key == "Song" {
                                            if active { Image(systemName:"speaker.wave.2.fill").font(.caption2) }
                                        }
                                        if key == "Song" && active {
                                            MovingLabel(value:value(row,key),size:14,leading:true)
                                        } else {
                                            Text(value(row,key))
                                        }
                                    }.lineLimit(1).padding(.horizontal,5)
                                        .frame(maxWidth:.infinity,alignment:.leading)
                                        .frame(width:columnWidth(key))
                                }
                            }.frame(height:rowHeight).contentShape(Rectangle())
                        }
                        .simultaneousGesture(DragGesture(minimumDistance:32).onEnded { v in
                            if abs(v.translation.width) > max(65,abs(v.translation.height)*2) {
                                swipe(v.translation.width < 0 ? left:right,row)
                            }
                        })
                        Button { heart(row) } label:{
                            Image(systemName:row.starred == nil ? "heart":"heart.fill")
                                .foregroundStyle(active ? Color.white : row.starred == nil ? Color.gray : Color.pink)
                                .frame(width:44,height:rowHeight).contentShape(Rectangle())
                        }.disabled(changing.contains(row.id))
                            .accessibilityLabel((row.starred == nil ? "Favorite " : "Unfavorite ") + row.label)
                        }.foregroundStyle(active ? Color.white : Color.primary)
                            .background(active ? blue : index.isMultiple(of:2) ? (dark ? Color(white:0.14) : Color(red:0.92,green:0.95,blue:1)) : paper)
                    }
                }.scrollTargetLayout()
            }.scrollPosition(id:$position.topRow,anchor:.top).id(selection)
        }.font(.system(size:14)).background(paper).border(edge)
    }

    func footerIcon(_ symbol:String, active:Bool = false) -> some View {
        Image(systemName:symbol)
            .foregroundStyle(active ? blue : Color.primary)
            .font(.system(size:16,weight:.medium)).frame(width:37,height:31)
            .background(chrome,in:RoundedRectangle(cornerRadius:6))
            .overlay(RoundedRectangle(cornerRadius:6).stroke(edge))
            .frame(width:44,height:44).contentShape(Rectangle())
    }

    func key(_ symbol:String,_ title:String,active:Bool = false,_ action:@escaping () -> Void) -> some View {
        Button(action:action) { footerIcon(symbol,active:active) }
            .accessibilityLabel(title)
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    var footer: some View {
        let rows = visible
        return HStack(spacing:2) {
            key("arrow.clockwise","Refresh",active:loading) { forceRefresh() }
            key("shuffle","Shuffle",active:player.shuffle) { player.setShuffle(!player.shuffle) }
                .accessibilityValue(player.shuffle ? "On" : "Off")
            key(player.repeatOne ? "repeat.1":"repeat","Repeat queue",active:player.repeatQueue || player.repeatOne) { if player.repeatOne { player.repeatOne = false; player.prepareNext() } else { player.repeatQueue.toggle() } }
                .accessibilityValue(player.repeatQueue ? "On" : "Off")
            HStack(spacing:7) {
                Image("WheelLogo").resizable().scaledToFit().frame(width:16,height:21)
                    .foregroundStyle(dark ? Color.white : blue).accessibilityHidden(true)
                Text("Open Pod").font(.system(size:16,weight:.bold,design:.rounded)).fixedSize()
                Divider().frame(height:18).padding(.horizontal,4)
                Group {
                    if let batch = media.batchName {
                        Text("Downloading \(batch) · \(media.batchDone)/\(media.batchTotal)")
                    } else if let job = transfers.jobs.first(where:{ $0.info.scope == server?.scope && $0.failure == nil }) {
                        if let fraction = job.fraction {
                            Text("Downloading \(job.info.song.label) · \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                        } else { Text("Downloading \(job.info.song.label)") }
                    } else if selection == "Radio" {
                        let count = radioFolder == .root ? radioMatches.count : visibleStations.count
                        Text(String(count) + " " + NSLocalizedString(count == 1 ? "Radio station" : "Radio stations",comment:""))
                    } else {
                        Text(String(rows.count) + " " + NSLocalizedString(rows.count == 1 ? "Song" : "Songs",comment:"") + " · " + time(rows.reduce(0){ $0 + ($1.duration ?? 0) }))
                    }
                }.font(.system(size:13)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }.padding(.horizontal,6).frame(maxWidth:.infinity)
            key("clock.arrow.circlepath","Recently played",active:selection == "Recently Played") { choose("Recently Played") }
            key("music.note.list","Play queue",active:selection == "Queue") { choose("Queue") }
            Button(action:preferences) { footerIcon("gearshape.fill") }
                .accessibilityLabel("Settings")
        }
    }

    func load() async {
        guard let server else { return }
        let cache = server.catalogue
        let force = forced
        forced = false
        let folder = server.library
        if position.folder != folder {
            if position.folder != nil {
                selection = "Navidrome"; artist = ""; album = ""; query = ""
                position.topRow = nil; position.sidebar = nil
                tracks = []; playlists = []; stations = []
                loadedSelection = ""
            }
            position.folder = folder
        }
        if position.defaultOrder != defaultSort {
            position.defaultOrder = defaultSort
            if selection == "Navidrome" { sortKey = defaultSort; ascending = true }
        }
        let target = selection
        if (target == "Recently Added" && !added) || (target == "Most Played" && !popular) {
            choose("Navidrome"); return
        }
        if loadedSelection != target { tracks = []; position.topRow = nil }
        message = ""
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let saved = await cache.snapshot(server)
            try Task.checkCancellation()
            if let saved { playlists = saved.lists }
            if !force && (saved != nil || target == "Queue" || target == "Downloads" || target == "Radio") {
                try await displayCached(target,server)
            }
            let expired = interval > 0 && (saved.map { Date().timeIntervalSince($0.saved) } ?? 0) >= Double(interval*60)
            let local = ["Queue","Downloads","Radio"].contains(target)
            guard force || expired || (saved == nil && !local) else { return }
            let fresh = try await cache.update(server)
            try Task.checkCancellation()
            playlists = fresh.lists
            try await displayCached(target,server)
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
            if !tracks.isEmpty || target == "Queue" || (target == "Radio" && !stations.isEmpty) {
                player.issue = "Library refresh failed. " + message
            }
        }
    }

    private func displayCached(_ target:String,_ server:Server) async throws {
        let cache = server.catalogue
        let lists = (try? await cache.lists(server)) ?? playlists
        try Task.checkCancellation()
        playlists = lists
        if target.hasPrefix("list:"), !lists.contains(where:{ "list:"+$0.id == target }) {
            choose("Navidrome")
            return
        }
        switch target {
        case "Radio":
            let result = try await cache.stations(server)
            try Task.checkCancellation()
            stations = result
        case "Queue": break
        case "Downloads":
            let media = media
            let files = await Task.detached { media.permanentSongs(server) }.value
            try Task.checkCancellation()
            tracks = files
        default:
            let rows = try await cache.rows(target,server:server,plays:Array(player.sessionPlays.values))
            try Task.checkCancellation()
            tracks = rows
        }
        loadedSelection = target
    }
}
