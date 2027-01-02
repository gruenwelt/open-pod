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
    var album = "" { didSet { selectedAlbumID = nil } }
    var selectedAlbumID:String?
    var query = ""
    var browsing = true
    var sortKey = ""
    var ascending = true
    var radioFolder:RadioFolder = .root
    var shelfSeed = UUID()
    var catalogRevision = 0
    var tracks = [Record]() { didSet { catalogRevision &+= 1 } }
    var playlists = [Record]()
    var stations = [Reply.Radio]()
    var loadedSelection = ""
    var folder:String?
    var topRow:Int?
    var sidebar:String?
    var radioTop:String?
    var defaultOrder:String?
}

enum LibraryLayout:String {
    case classic, reimagined, contemporary
    static func recentTracks(_ songs:[Record],history:[Record]) -> (played:[Record],added:[Record]) {
        let allowed = Set(songs.map(\.id))
        let played = Server.orderedSongs(history.filter { allowed.contains($0.id) } + songs,played:true)
        return (Array(played.prefix(24)), Server.recentlyAdded(songs))
    }
    static func discovery(_ songs:[Record],seed:UUID) -> (albums:[Record],artists:[Record]) {
        var albums = [(rank:Int,song:Record)]()
        var seen = Set<String>()
        var artists = [String:Record]()
        for song in songs {
            if let artist = song.artist?.trimmingCharacters(in:.whitespacesAndNewlines), !artist.isEmpty {
                let key = artist.lowercased()
                if artists[key] == nil || (artists[key]?.coverArt == nil && song.coverArt != nil) { artists[key] = song }
            }
            guard let title = song.album, !title.isEmpty else { continue }
            let key = song.albumId ?? (song.artist ?? "") + "\n" + title
            guard seen.insert(key).inserted else { continue }
            // One random rank per album so longer albums get no extra weight.
            var hash = Hasher()
            hash.combine(seed)
            hash.combine(key)
            albums.append((hash.finalize(),song))
        }
        let picks = albums.sorted { $0.rank < $1.rank }.prefix(24).map(\.song)
        let names = artists.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return (picks,names.compactMap { artists[$0] })
    }
    static var initial:Self {
        // AppStorage uses this fallback only until a layout has been chosen.
        guard let legacy = UserDefaults.standard.object(forKey:"contemporaryLibrary") as? Bool else {return .contemporary}
        return legacy ? .reimagined : .classic
    }
}

enum InsideTab {
    case home, library, radio
    static func visible(source:String,showingHome:Bool) -> Self {
        if source == "Radio" { return .radio }
        return source == "Navidrome" && showingHome ? .home : .library
    }
}

struct InsideLibrary: View {
    @Binding var karaoke:Bool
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
    private var paper:Color { modern ? surface : Color(.systemBackground) }
    @ObservedObject var media = Media.shared
    @ObservedObject private var transfers = Transfers.shared
    @ViewState private var radioPanel:RadioPanel?
    @ObservedObject private var radioFavorites = RadioFavorites.shared
    private var loadedSelection:String { get { position.loadedSelection } nonmutating set { position.loadedSelection = newValue } }
    @ViewState private var shortcutHelp:ShortcutHelp?
    @ViewState private var expanded = false
    @ViewState private var afterPlayback:String?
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
    @AppStorage("radioBrowserEnabled") private var radioBrowserEnabled=false
    @AppStorage("localPlayback") private var offlineLibrary=false
    @ViewState private var discover=false
    @AppStorage("showAllRadio") private var showAllRadio = false
    @AppStorage("radioIcons") private var radioIcons = false
    @AppStorage("songIcons") private var songIcons = false
    @AppStorage("libraryLayout") private var layout = LibraryLayout.initial
    private var modern:Bool { layout != .classic }
    private var edge:Color { modern ? .clear : Color(white:0.38) }
    private var surface:Color { Color(uiColor:.secondarySystemGroupedBackground) }
    private var radius:CGFloat { modern ? 16 : 0 }
    private var displayColors:[Color] {
        modern ? [Color(red:0.28,green:0.16,blue:0.57),Color(red:0.49,green:0.28,blue:0.78)] :
            [Color(red:0.89,green:0.91,blue:0.78),Color(red:0.79,green:0.81,blue:0.62)]
    }
    private var chrome: LinearGradient {
        LinearGradient(colors:modern ? [surface,surface] : dark ? [Color(white:0.32),Color(white:0.19)] : [.white,Color(white:0.95),Color(white:0.82)],startPoint:.top,endPoint:.bottom)
    }

    @ViewState private var showShelves = true
    @ViewState private var showSearch = false
    @ViewState private var showSources = false
    private var onHome:Bool { selection == "Navidrome" && showShelves && !showSearch && query.isEmpty && artist.isEmpty && album.isEmpty }
    private func revealAlbum(_ song:Record) {
        showShelves = false
        album = song.album ?? ""
        let id = album.isEmpty ? nil : song.albumId.flatMap { $0.isEmpty ? nil : $0 }
        position.selectedAlbumID = id
        let compilation = id != nil && matching.contains { $0.albumId == id && $0.artist != song.artist }
        artist = compilation || album.isEmpty ? "" : (song.artist ?? "")
        position.topRow = visible.firstIndex { $0.id == song.id }
    }

    private func openSource(_ name:String,home:Bool = false) {
        showSources = false
        showSearch = false
        if name == "Karaoke" { karaoke = true; return }
        searching = false
        showShelves = home
        artist = ""; album = ""; query = ""
        if name == "Favorite radio" {
            choose("Radio")
            radioFolder = .favorites
        } else {
            choose(name)
            if name == "Radio" { radioFolder = .root }
        }
    }
    private func destination(_ tab:InsideTab,_ title:String,_ symbol:String) -> some View {
        let active = tab == InsideTab.visible(source:selection,showingHome:onHome)
        return Button { openSource(tab == .radio ? "Radio" : "Navidrome",home:tab == .home) } label:{
            Label(LocalizedStringKey(title),systemImage:symbol)
                .font(.subheadline.weight(.semibold)).lineLimit(1)
                .padding(.horizontal,12).frame(height:38)
                .foregroundStyle(active ? Color.white : Color.primary)
                .background(active ? blue : Color.clear,in:Capsule())
                .frame(minHeight:44).contentShape(Rectangle())
        }.accessibilityAddTraits(active ? .isSelected : [])
    }

    private var navigationStrip:some View {
        HStack(spacing:2) {
            Button { showSources.toggle() } label:{ Image(systemName:"sidebar.left").frame(width:44,height:44).contentShape(Rectangle()) }
                .accessibilityLabel("Source")
                .popover(isPresented:$showSources) {
                    sidebar.frame(width:245,height:phoneLandscape ? 245 : 430).buttonStyle(.plain)
                        .presentationCompactAdaptation(.popover)
                }
            if showSearch {
                TextField("Search library",text:$position.query)
                    .focused($searching).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    .onAppear { searching = true }
                Button("Done") { query = ""; showSearch = false }.font(.subheadline.weight(.semibold)).frame(minHeight:44)
            } else {
                destination(.home,"Home","house.fill")
                destination(.library,"Library","music.note.list")
                destination(.radio,"Radio","antenna.radiowaves.left.and.right")
                Spacer(minLength:0)
                Button { showSearch = true } label:{ Image(systemName:"magnifyingglass").frame(width:44,height:44).contentShape(Rectangle()) }
                    .accessibilityLabel("Search library")
            }
            if player.track == nil && !showSearch {
                Menu {
                    Button("Refresh") { forceRefresh() }
                    Button("Play Queue") { openSource("Queue") }
                    Button("Favorite songs") { openSource("Favorites") }
                    Button("Favorite radio") { openSource("Favorite radio") }
                } label:{ Image(systemName:"ellipsis.circle").frame(width:44,height:44) }.accessibilityLabel("Library tools")
            }
            Button(action:preferences) { Image(systemName:"gearshape").frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel("Settings")
        }.font(.title3).padding(.horizontal,4)
    }

    private var miniPlayer:some View {
        HStack(spacing:4) {
            Button { expanded=true } label:{
                HStack(spacing:8) {
                    if let art = player.artwork {
                        Image(uiImage:art).resizable().scaledToFill().frame(width:42,height:42).clipShape(RoundedRectangle(cornerRadius:9))
                    } else { Image("WheelLogo").resizable().scaledToFit().frame(width:42,height:38) }
                    VStack(alignment:.leading,spacing:2) {
                        Text(player.track?.label ?? "Open Pod").font(.subheadline.bold())
                        Text(player.radioNowPlaying ?? player.track?.artist ?? NSLocalizedString("Library",comment:"")).font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(minHeight:44).contentShape(Rectangle())
            }.accessibilityIdentifier("ExpandPlayback")
            if player.track != nil && !player.radio { seekSlider.frame(maxWidth:175) }
            key("backward.fill","Previous") { player.skip(-1) }
            Button { if player.track == nil { play(0) } else { player.toggle() } } label:{
                Image(systemName:player.playing ? "pause.fill":"play.fill").foregroundStyle(.white)
                    .frame(width:42,height:42).background(blue,in:Circle()).frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("Play or pause")
            key("forward.fill","Next") { player.skip(1) }
            key("music.note.list","Play Queue",active:selection == "Queue") { openSource("Queue") }
            if !phoneLandscape {
                Slider(value:$player.outputVolume,in:0...1).frame(maxWidth:85).accessibilityLabel("Open Pod volume")
            }
            AudioPicker().frame(width:44,height:44)
            Menu {
                Button("Refresh") { forceRefresh() }
                Button { player.setShuffle(!player.shuffle) } label:{ Label("Shuffle",systemImage:player.shuffle ? "checkmark":"shuffle") }
                Button(action:player.cycleRepeat) {
                    Label(NSLocalizedString("Repeat",comment:"") + " · " + player.repeatMode.title,
                          systemImage:player.repeatMode == .off ? "repeat" : "checkmark")
                }
                Button("Favorite songs") { openSource("Favorites") }
                Button("Favorite radio") { openSource("Favorite radio") }
            } label:{ Image(systemName:"ellipsis.circle").frame(width:44,height:44) }.accessibilityLabel("Playback")
        }.padding(.horizontal,10).padding(.vertical,6)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:21))
            .shadow(color:.black.opacity(0.08),radius:8,y:2)
    }

    private var contemporaryBody:some View {
        VStack(spacing:6) {
            navigationStrip
            if onHome,let server,!tracks.isEmpty,loadedSelection == "Navidrome" {
                LibraryShelves(server:server,records:matching,compact:phoneLandscape,recent:recent,added:added,
                    catalog:position.catalogRevision,playRevision:player.playRevision,clean:clean,
                    plays:Array(player.sessionPlays.values),seed:$position.shelfSeed,
                    selectArtist:{ name in showShelves=false; album=""; artist=name },
                    stationIDs:radioFavorites.ids,
                    playStation:{ station,list in
                        do { try player.station(station,server,list:list) }
                        catch { player.issue = error.localizedDescription }
                    },
                    playSong:{ song in
                        let songs = matching
                        guard let index = songs.firstIndex(where:{ $0.id == song.id }) else { return }
                        player.start(songs,index,server)
                        revealAlbum(songs[index])
                    },
                    open:{ key in openSource(key) },openAlbum:revealAlbum,tools:{ toolSong=$0 })
            } else {
                libraryContent.clipShape(RoundedRectangle(cornerRadius:16))
            }
            if player.track != nil { miniPlayer }
        }.padding(.horizontal,phoneLandscape ? 10 : 18).padding(.bottom,6)
            .buttonStyle(.plain).tint(dark ? .purple : blue)
    }

    var body: some View {
        GeometryReader { geo in
            if layout == .contemporary { contemporaryBody } else {
            VStack(spacing:phoneLandscape ? 3 : 6) {
                // Keep the Duo's outer controls clear of the rounded display corners.
                toolbar
                    .padding(.horizontal,phoneLandscape ? 0 : 20)
                    .padding(.top,phoneLandscape ? 2 : 6)
                HStack(spacing:modern ? 12 : (phoneLandscape ? 6 : 8)) {
                    sidebar.frame(width:phoneLandscape ? min(180,max(146,geo.size.width*0.215)) : max(142,geo.size.width*0.19))
                    libraryContent.clipShape(RoundedRectangle(cornerRadius:radius))
                }
                footer.padding(.horizontal,phoneLandscape ? 4 : 12).padding(.bottom,phoneLandscape ? 0 : 5)
            }.padding(.horizontal,phoneLandscape ? 6 : 10).padding(.bottom,phoneLandscape ? 0 : 8)
                .font(.system(size:14)).buttonStyle(.plain)
            }
        }
        .background {
            if modern { Color(uiColor:.systemGroupedBackground).ignoresSafeArea() }
            else { BrushedMetal().ignoresSafeArea() }
        }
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
        .sheet(isPresented:$discover,onDismiss:{ refresh += 1 }) {
            if let server {
                NavigationStack {
                    DiscoverStations(server:server,player:player).podDone { discover=false }
                }
            }
        }
        .sheet(isPresented:$expanded,onDismiss:{
            if let target=afterPlayback {
                afterPlayback=nil
                if target == "settings" { preferences() } else { openSource(target) }
            }
        }) {
            if let server {
                ExpandedPlayback(player:player,server:server,style:layout,displayColors:displayColors,favorite:heart,ratingChanged:{ id,score in
                    for i in tracks.indices where tracks[i].id == id { tracks[i].userRating=score }
                },route:{ target in afterPlayback=target;expanded=false })
            }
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
            Image(systemName:icon).font(.system(size:size*0.37,weight:.bold)).foregroundStyle(modern ? Color.primary : Color(white:0.29))
                .frame(width:size,height:size)
                .background(.linearGradient(colors:modern ? [surface,surface] : [Color(white:0.73),Color(white:0.9),.white],startPoint:.top,endPoint:.bottom),in:Circle())
                .overlay(Circle().stroke(edge,lineWidth:1))
                .padding(4).background(.linearGradient(colors:modern ? [.clear,.clear] : [edge,.white],startPoint:.top,endPoint:.bottom),in:Circle())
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
                            .padding(4).background(.linearGradient(colors:modern ? [.clear,.clear] : [edge,.white],startPoint:.top,endPoint:.bottom),in:Capsule())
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
                    Button { expanded=true } label:{ MovingLabel(value:song.label,size:15,bold:true) }.accessibilityIdentifier("ExpandPlayback")
                    if let now = player.radioNowPlaying { MovingLabel(value:now,size:13) }
                    if !phoneLandscape { Text(server?.isDemo == true ? "Demo" : "Live radio").font(.caption).padding(.top,4) }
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
        }.padding(.horizontal,phoneLandscape ? 24 : 28).foregroundStyle(modern ? Color.white : Color.black)
            .frame(maxWidth:460).frame(height:toolbarHeight)
            .background(.linearGradient(colors:displayColors,startPoint:.top,endPoint:.bottom),in:Capsule())
            .overlay(Capsule().strokeBorder(.black.opacity(modern ? 0 : 0.4)).allowsHitTesting(false))
            .overlay(Capsule().stroke(.black.opacity(modern ? 0 : 0.4),lineWidth:5).blur(radius:3).offset(y:2).clipShape(Capsule()).allowsHitTesting(false))
    }

    private var seekSlider: some View {
        Slider(value:Binding(get:{player.seconds},set:{player.seek($0)}),in:0...max(1,player.duration))
            .frame(height:44).contentShape(Rectangle())
            .tint(.secondary).accessibilityLabel("Playback position")
            .accessibilityValue(time(player.seconds) + " / " + time(player.duration))
    }

    private func trackSummary(_ song: Record) -> some View {
        TrackPress(action:{ expanded=true },hold:{ toolSong=song }) {
            VStack(spacing:1) {
                MovingLabel(value:song.label,size:14,bold:true)
                let credit = phoneLandscape ? (song.artist ?? song.album ?? "") : song.credit
                if !credit.isEmpty { MovingLabel(value:credit,size:13) }
            }.frame(height:44)
        }.accessibilityIdentifier("ExpandPlayback")
    }

    func choose(_ key:String) {
        guard key != selection else { return }
        position.topRow = nil; position.radioTop = nil
        radioFolder = .root; selection = key
        query = ""; artist = ""; album = ""; sortKey = key == "Recently Played" ? "Last played" : key == "Navidrome" ? defaultSort : ""; ascending = key != "Recently Played"
        refresh += 1
    }

    func source(_ key:String,_ name:String,_ icon:String,_ color:Color) -> some View {
        let selected = layout == .contemporary && selection == "Radio" && radioFolder == .favorites ? key == "Favorite radio" : key == selection
        return Button { if layout == .contemporary || key == "Karaoke" { openSource(key) } else { choose(key) } } label:{
            HStack(spacing:7) {
                if let server, let list = playlists.first(where:{ "list:"+$0.id == key }), list.coverArt != nil {
                    CoverThumb(server:server,record:list,symbol:icon)
                } else { Image(systemName:icon).foregroundStyle(color).frame(width:16) }
                Text(key.hasPrefix("list:") ? name : NSLocalizedString(name,comment:"")).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength:0)
                if selected { Image(systemName:"checkmark").bold() }
            }.padding(.horizontal,7).frame(height:44)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? blue : paper, in:RoundedRectangle(cornerRadius:modern ? 11 : 0)).padding(.horizontal,modern ? 6 : 0)
        }.id(key)
    }

    var sidebar: some View {
        VStack(spacing:0) {
            Text("Source").font(phoneLandscape ? .system(size:13,weight:.semibold) : .body).frame(maxWidth:.infinity).frame(height:phoneLandscape || selection == "Radio" || !browsing ? 44 : 28).background(chrome)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    source("Navidrome",server?.isDemo == true ? "Demo" : "Navidrome","music.note.house.fill",.yellow)
                    source("Radio","Radio","antenna.radiowaves.left.and.right",.orange)
                    source("Karaoke","Karaoke","music.mic",.purple)
                    source("Queue","Play Queue","ipod",.gray)
                    if server?.isDemo != true { source("Downloads","Downloads","arrow.down.circle.fill",.blue) }
                    HStack {
                        Text("PLAYLISTS").font(.caption.bold()).foregroundStyle(.secondary)
                        Spacer()
                        Button { newList() } label: { Image(systemName:"plus").bold().frame(width:44,height:44).contentShape(Rectangle()) }
                            .accessibilityLabel("New playlist").disabled(savingList)
                    }.padding(.leading,8)
                    if added { source("Recently Added","Recently Added","sparkles",.orange) }
                    source("Favorites",layout == .contemporary ? "Favorite songs":"Favorites","heart.fill",.pink)
                    if layout == .contemporary {
                        source("Favorite radio","Favorite radio","antenna.radiowaves.left.and.right",.pink)
                    }
                    if recent { source("Recently Played","Recently Played","clock.arrow.circlepath",.green) }
                    if popular { source("Most Played","Most Played","chart.bar.fill",.purple) }
                    ForEach(playlists) { list in
                        source("list:"+list.id,list.label,"music.note.list",.indigo)
                            .contextMenu { Button("Create Siri Shortcut") { shortcutHelp = ShortcutHelp(kind:"Playlist",name:list.label) } }
                    }
                }.scrollTargetLayout()
            }.scrollPosition(id:$position.sidebar,anchor:.top)
        }.background(paper).border(edge).clipShape(RoundedRectangle(cornerRadius:radius))
    }

    var matching: [Record] {
        let items = selection == "Queue" ? player.queue : clean && selection == "Navidrome" ? tracks.filter { $0.explicitStatus?.lowercased() != "explicit" } : tracks
        guard !query.isEmpty else { return items }
        return items.filter { [$0.label,$0.artist ?? "",$0.album ?? "",$0.genre ?? ""].joined(separator:" ").localizedCaseInsensitiveContains(query) }
    }
    var byArtist: [Record] { artist.isEmpty ? matching : matching.filter { $0.artist == artist } }
    var visible: [Record] {
        let items = album.isEmpty ? byArtist : byArtist.filter { song in
            if let id = position.selectedAlbumID { return song.albumId == id }
            return song.album == album
        }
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
                                if server?.isDemo == false { Button(target.actionName) { download(target) } }
                            }
                        }
                    }
                }
            }
        }.background(paper).border(edge).clipShape(RoundedRectangle(cornerRadius:radius))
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
        return radioFavorites.sorted(radioFolder.stations(in:radioMatches,favorites:radioFavorites.ids,showAll:showAllRadio))
    }
    func tune(_ station:Reply.Radio) {
        guard let server else { return }
        do { try player.station(station,server,list:visibleStations) }
        catch { player.issue = error.localizedDescription }
    }
    private var libraryContent:some View {
        VStack(spacing:0) {
            if selection == "Downloads",let server,!server.isDemo {
                RecentDownloadsButton(server:server)
                    .frame(maxWidth:.infinity,minHeight:44).background(chrome)
            }
            workspace
        }
    }
    var workspace: some View {
        GeometryReader { g in
            if selection == "Radio", server != nil {
                VStack(spacing:0) {
                    HStack {
                        if radioFolder != .root {
                            Button { radioFolder = .root;query="" } label:{ Label("Radio",systemImage:"chevron.left").frame(minWidth:44,minHeight:44).contentShape(Rectangle()) }
                            Spacer();Text(layout == .contemporary && radioFolder == .favorites ? NSLocalizedString("Favorite radio",comment:"") : radioFolder.title);Spacer()
                        } else { Text("Radio"); Spacer() }
                        if radioBrowserEnabled && !offlineLibrary && server?.isDemo == false {
                            Button { discover=true } label:{ Image(systemName:"globe").frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel("Discover stations")
                        }
                        Button { radioPanel = .saved } label: { Image(systemName:"bookmark.fill").frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel("Saved Songs")
                        if player.radio {
                            Button { radioPanel = .identify } label: { Image(systemName:"waveform.badge.magnifyingglass").frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel("Identify or save song")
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
                            if radioIcons,let server {
                                radioGrid(server,width:g.size.width)
                            } else {
                            LazyVStack(spacing:0) {
                                if radioFolder == .root {
                                    ForEach(RadioFolder.folders(radioMatches,recent:historyIDs,showAll:showAllRadio)) { folder in
                                        Button { radioFolder=folder;query="" } label:{
                                            HStack {
                                                if folder == .recent { Image(systemName:"clock") }
                                                else if folder == .favorites { Image(systemName:"heart.fill").foregroundStyle(.pink) }
                                                else { Image(systemName:"globe") }
                                                Text(layout == .contemporary && folder == .favorites ? NSLocalizedString("Favorite radio",comment:"") : folder.title)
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
                        }
                        .scrollPosition(id:$position.radioTop,anchor:.top)
                        // A short station list must not inherit the directory's scroll offset.
                        .id(radioFolder.id + (radioIcons ? ".icons":".list"))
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
                    Text(LocalizedStringKey(downloads ? "Press and hold a song in the library, then choose Download original." : queue ? "Play a song or add one to the queue." : added ? "Add songs to your Navidrome library." : "Play songs to build your listening history.")).font(.subheadline)
                }.multilineTextAlignment(.center).padding(.horizontal,12).frame(width:g.size.width,height:g.size.height).background(paper).border(edge)
            } else if server == nil || (!loading && tracks.isEmpty && selection != "Queue") {
                VStack(spacing:14) {
                    Image(systemName:"music.note.list").font(.system(size:34)).foregroundStyle(.secondary)
                    Text(NSLocalizedString(server == nil ? "Connect your Navidrome library" : !message.isEmpty ? message : "No songs here yet",comment:"")).font(.headline)
                    Button {
                        if server == nil { connect() } else { forceRefresh() }
                    } label: {
                        Text(LocalizedStringKey(server == nil ? "Connect your own server":"Refresh"))
                            .padding(.horizontal,15).frame(minHeight:44).background(chrome,in:Capsule()).overlay(Capsule().stroke(edge))
                    }
                }.multilineTextAlignment(.center).padding().frame(width:g.size.width,height:g.size.height).background(paper).border(edge)
            } else {
                VStack(spacing:phoneLandscape ? 0 : 5) {
                    if phoneLandscape || layout == .contemporary {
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
                    if songIcons,let server {
                        songGrid(server,width:g.size.width)
                    } else { table(width:g.size.width) }
                }
            }
        }.onChange(of:query) { _,_ in artist = ""; album = "" }
        .onChange(of:showAllRadio) { _,all in
            position.radioTop = nil
            if all,case .country = radioFolder { radioFolder = .root }
        }
    }

    private func iconGrid<Content:View>(_ width:CGFloat,@ViewBuilder content:()->Content) -> some View {
        let count = max(1,Int((width-12)/(phoneLandscape ? 124 : 152)))
        return LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:12,alignment:.top),count:count),spacing:14) {
            content()
        }.scrollTargetLayout().padding(12)
    }

    private func iconTile(_ server:Server,_ record:Record,radio:Bool,active:Bool,title:String,subtitle:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Color.clear.aspectRatio(1,contentMode:.fit).overlay {
                GeometryReader { box in
                    LibraryTile(server:server,song:record,side:box.size.width,radio:radio)
                }
            }.overlay(alignment:.bottomLeading) {
                if active {
                    Image(systemName:player.playing ? "speaker.wave.2.fill":"pause.fill")
                        .foregroundStyle(.white).padding(7).background(blue,in:Circle()).padding(6)
                }
            }
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(2,reservesSpace:true)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1,reservesSpace:true)
        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
    }

    private func songGrid(_ server:Server,width:CGFloat) -> some View {
        let songs = visible
        return ScrollView {
            if songs.isEmpty { Text("No matching songs").padding() }
            iconGrid(width) {
                ForEach(songs.indices,id:\.self) { i in
                    let song = songs[i]
                    VStack(spacing:0) {
                        Button { play(i) } label:{
                            iconTile(server,song,radio:false,active:!player.radio && player.track?.id == song.id,title:song.label,subtitle:song.artist ?? "")
                        }.accessibilityIdentifier("SongIcon")
                        .contextMenu { Button("Track tools") { toolSong=song } }
                        HStack(spacing:0) {
                            if !server.isDemo { SongDownloadButton(server:server,song:song) }
                            Button { heart(song) } label:{
                                Image(systemName:song.starred == nil ? "heart":"heart.fill")
                                    .foregroundStyle(song.starred == nil ? Color.secondary : Color.pink).frame(width:44,height:44)
                            }.disabled(changing.contains(song.id)).accessibilityLabel((song.starred == nil ? "Favorite " : "Unfavorite ") + song.label)
                        }
                    }
                }
            }
        }.buttonStyle(.plain).background(paper).scrollPosition(id:$position.topRow,anchor:.top).id(selection)
    }

    private func radioGrid(_ server:Server,width:CGFloat) -> some View {
        let folders = radioFolder == .root ? RadioFolder.folders(radioMatches,recent:historyIDs,showAll:showAllRadio) : []
        return VStack(spacing:0) {
            ForEach(folders.filter { $0 == .recent || $0 == .favorites }) { folder in
                Button { radioFolder=folder;query="" } label:{
                    HStack {
                        Image(systemName:folder == .recent ? "clock":"heart.fill").foregroundStyle(folder == .recent ? blue : Color.pink)
                        Text(layout == .contemporary && folder == .favorites ? NSLocalizedString("Favorite radio",comment:"") : folder.title)
                        Spacer()
                        Image(systemName:"chevron.right")
                    }.padding(.horizontal,12).frame(height:44).contentShape(Rectangle())
                }
                Divider()
            }
            iconGrid(width) {
                ForEach(folders.filter { $0 != .recent && $0 != .favorites }) { folder in
                    Button { radioFolder=folder;query="" } label:{
                        VStack {
                            Image(systemName:"folder.fill").font(.largeTitle).foregroundStyle(blue).frame(height:54)
                            Text(folder.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        }.frame(maxWidth:.infinity,minHeight:104).background(chrome,in:RoundedRectangle(cornerRadius:12))
                    }
                }
                ForEach(visibleStations) { station in
                    let active = player.radio && player.track?.id == station.id
                    let favorite = radioFavorites.isFavorite(station.id)
                    VStack(spacing:0) {
                        Button { tune(station) } label:{
                            iconTile(server,station.record,radio:true,active:active,title:station.displayName,subtitle:active ? player.radioNowPlaying ?? station.tagLine : station.tagLine)
                        }.accessibilityIdentifier("StationIcon")
                        .contextMenu { Button("Create Siri Shortcut") { shortcutHelp = ShortcutHelp(kind:"Station",name:station.displayName) } }
                        Button { radioFavorites.toggle(station.id) } label:{
                            Image(systemName:favorite ? "heart.fill":"heart").foregroundStyle(favorite ? Color.pink : Color.secondary).frame(width:44,height:44)
                        }.accessibilityLabel((favorite ? "Remove " : "Add ") + station.displayName + (favorite ? " from favorites" : " to favorites"))
                    }
                }
            }
        }.buttonStyle(.plain)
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
        let columns = width < 440 ? ["Song","Artist"] : selection == "Recently Played" ? (width > 580 ? ["Song","Time","Artist","Album","Last played"] : ["Song","Artist","Last played"]) : width > (phoneLandscape ? 680 : 580) ? ["Song","Time","Artist","Album","Genre"] : ["Song","Time","Artist","Album"]
        let rowHeight: CGFloat = 44
        let headerBorder = Color.primary.opacity(0.24)
        return AdjustableSongTable(columns:columns,width:width,actions:server?.isDemo == false ? 2 : 1) { widths in
        VStack(spacing:0) {
            HStack(spacing:0) {
                ForEach(columns,id:\.self) { key in
                    Button {
                        if sortKey != key {
                            sortKey = key
                            ascending = true
                        } else if ascending {
                            ascending = false
                        } else {
                            sortKey = ""
                            ascending = true
                        }
                    } label:{
                        Text(NSLocalizedString(key,comment:"") + (sortKey == key ? (ascending ? " ↑":" ↓") : "")).lineLimit(1).minimumScaleFactor(0.75).padding(.leading,5)
                            .frame(maxWidth:.infinity,alignment:.leading).frame(height:rowHeight)
                            .background(sortKey == key ? AnyShapeStyle(blue.opacity(0.35)) : AnyShapeStyle(chrome))
                            .border(headerBorder,width:1)
                    }.frame(width:widths[key]).clipped().accessibilityIdentifier("Sort."+key)
                }
                if server?.isDemo == false {
                    Image(systemName:"arrow.down.circle").frame(width:44,height:rowHeight).background(chrome).border(headerBorder,width:1).accessibilityLabel("Downloads")
                }
                Image(systemName:"heart").frame(width:44,height:rowHeight).background(chrome).border(headerBorder,width:1).accessibilityLabel("Favorites")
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
                                            if modern,let server { CoverThumb(server:server,record:row,symbol:"music.note") }
                                            if active { Image(systemName:"speaker.wave.2.fill").font(.caption2) }
                                        }
                                        if key == "Song" && active {
                                            MovingLabel(value:value(row,key),size:14,leading:true)
                                        } else {
                                            Text(value(row,key))
                                        }
                                    }.lineLimit(1).padding(.horizontal,5)
                                        .frame(maxWidth:.infinity,alignment:.leading)
                                        .frame(width:widths[key]).clipped()
                                }
                            }.frame(height:rowHeight).contentShape(Rectangle())
                        }
                        .simultaneousGesture(DragGesture(minimumDistance:32).onEnded { v in
                            if abs(v.translation.width) > max(65,abs(v.translation.height)*2) {
                                swipe(v.translation.width < 0 ? left:right,row)
                            }
                        })
                        if let server,!server.isDemo {
                            SongDownloadButton(server:server,song:row,selected:active)
                        }
                        Button { heart(row) } label:{
                            Image(systemName:row.starred == nil ? "heart":"heart.fill")
                                .foregroundStyle(active ? Color.white : row.starred == nil ? Color.gray : Color.pink)
                                .frame(width:44,height:rowHeight).contentShape(Rectangle())
                        }.disabled(changing.contains(row.id))
                            .accessibilityLabel((row.starred == nil ? "Favorite " : "Unfavorite ") + row.label)
                        }.foregroundStyle(active ? Color.white : Color.primary)
                            .background(active ? blue : modern ? paper : index.isMultiple(of:2) ? (dark ? Color(white:0.14) : Color(red:0.92,green:0.95,blue:1)) : paper)
                    }
                }.scrollTargetLayout()
            }.scrollPosition(id:$position.topRow,anchor:.top).id(selection)
        }.font(.system(size:14)).background(paper).border(edge)
        }
    }

    func footerIcon(_ symbol:String, active:Bool = false) -> some View {
        Image(systemName:symbol)
            .foregroundStyle(active ? blue : Color.primary)
            .font(.system(size:16,weight:.medium)).frame(width:37,height:31)
            .background(chrome,in:RoundedRectangle(cornerRadius:modern ? 15 : 6))
            .overlay(RoundedRectangle(cornerRadius:modern ? 15 : 6).stroke(edge))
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
            key(player.repeatMode.symbol,NSLocalizedString("Repeat",comment:""),active:player.repeatMode != .off,player.cycleRepeat)
                .accessibilityValue(player.repeatMode.title)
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

private struct ShelfKey:Equatable {
    let catalog:Int
    let clean:Bool
    let seed:UUID
}

private struct LibraryShelves:View {
    let server:Server
    let records:[Record]
    let compact,recent,added:Bool
    let catalog,playRevision:Int
    let clean:Bool
    let plays:[Record]
    @Binding var seed:UUID
    let selectArtist:(String)->Void
    @State private var artists = [Record]()
    @State private var randomAlbums = [Record]()
    @State private var playedRows = [Record]()
    @State private var addedRows = [Record]()
    let stationIDs:Set<String>
    let playStation:(Reply.Radio,[Reply.Radio])->Void
    let playSong:(Record)->Void
    @State private var favouriteStations = [Reply.Radio]()
    let open:(String)->Void
    let openAlbum,tools:(Record)->Void
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:22) {
                if recent {
                    shelf("Recently Played",playedRows)
                }
                if added {
                    shelf("Recently Added",addedRows)
                }
                if server.isDemo { shelf("Songs",records) }
                shelf("Random Albums",randomAlbums)
                shelf("Artists",artists)
                shelf("Favorite songs",Array(records.filter { $0.starred != nil }.prefix(24)))
                shelf("Favorite radio",favouriteStations.prefix(24).map(\.record))
            }.padding(.horizontal,6).padding(.vertical,4)
        }.scrollIndicators(.hidden)
        .task(id:stationIDs) {
            guard !stationIDs.isEmpty else { favouriteStations = []; return }
            let stations = try? await server.catalogue.stations(server)
            guard !Task.isCancelled else { return }
            favouriteStations = (stations ?? []).filter { stationIDs.contains($0.id) }
        }
        .task(id:ShelfKey(catalog:catalog,clean:clean,seed:seed)) {
            let songs = records, token = seed
            let rows = await Task.detached(priority:.utility) {
                LibraryLayout.discovery(songs,seed:token)
            }.value
            guard !Task.isCancelled else { return }
            artists = rows.artists
            randomAlbums = rows.albums
        }
        .task(id:[catalog,playRevision,clean ? 1:0]) {
            guard !server.isDemo else { return }
            let songs = records, history = plays
            let rows = await Task.detached(priority:.utility) {
                LibraryLayout.recentTracks(songs,history:history)
            }.value
            guard !Task.isCancelled else { return }
            playedRows = rows.played
            addedRows = rows.added
        }
    }
    @ViewBuilder func shelf(_ name:String,_ items:[Record])->some View {
        if !items.isEmpty {
            VStack(alignment:.leading,spacing:10) {
                if name == "Random Albums" {
                    Button { seed = UUID() } label:{
                        HStack { Text("Random Albums").font(.title2.bold()); Image(systemName:"shuffle").foregroundStyle(.secondary) }
                            .frame(minHeight:44).contentShape(Rectangle())
                    }.accessibilityLabel("Random Albums")
                } else if name == "Artists" {
                    Text("Artists").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                } else {
                Button { open(name == "Songs" ? "Navidrome" : name == "Favorite songs" ? "Favorites" : name) } label:{
                    HStack { Text(LocalizedStringKey(name)).font(.title2.bold());Image(systemName:"chevron.right").foregroundStyle(.secondary).font(.subheadline.bold()) }.frame(minHeight:44).contentShape(Rectangle())
                }
                }
                ScrollView(.horizontal) {
                    LazyHStack(alignment:.top,spacing:15) {
                        ForEach(items) { record in
                            let width:CGFloat = compact ? 128 : 148
                            if name == "Artists",let artist = record.artist {
                                Button { selectArtist(artist) } label:{
                                    VStack(spacing:8) {
                                        LibraryTile(server:server,song:record,side:width*0.8).clipShape(Circle())
                                        Text(artist).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                                    }.frame(width:width)
                                }.accessibilityIdentifier("ShelfArtist")
                            } else {
                            if name == "Favorite radio", let station = favouriteStations.first(where:{ $0.id == record.id }) {
                                Button { playStation(station,favouriteStations) } label:{
                                    VStack(alignment:.leading,spacing:4) {
                                        LibraryTile(server:server,song:record,side:width,radio:true)
                                        Text(station.displayName).font(.subheadline.weight(.semibold))
                                            .lineLimit(2, reservesSpace:true).multilineTextAlignment(.leading)
                                        Text(station.tagLine).font(.caption).foregroundStyle(.secondary)
                                    }.lineLimit(1).frame(width:width,alignment:.leading)
                                }
                            } else {
                            VStack(spacing:0) {
                            Button { if name == "Random Albums" { openAlbum(record) } else { playSong(record) } } label:{
                                VStack(alignment:.leading,spacing:4) {
                                    LibraryTile(server:server,song:record,side:width)
                                    Text(name == "Random Albums" ? (record.album ?? record.label) : record.label)
                                        .font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace:true)
                                        .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                                    Text(record.artist ?? "").font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).frame(width:width,alignment:.leading)
                            }.contextMenu { Button("Track tools") { tools(record) } }
                            if name == "Favorite songs", !server.isDemo {
                                SongDownloadButton(server:server,song:record)
                            }
                            }
                            }
                            }
                        }
                    }.scrollTargetLayout()
                }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
            }
        }
    }
}

private struct LibraryTile:View {
    let server:Server
    let song:Record
    let side:CGFloat
    var radio = false
    @State private var art:UIImage?
    var body:some View {
        ZStack {
            if let art { Image(uiImage:art).resizable().scaledToFill() }
            else { LinearGradient(colors:[.indigo,.purple],startPoint:.topLeading,endPoint:.bottomTrailing)
                .overlay(Image(systemName:radio ? "antenna.radiowaves.left.and.right":"music.note").font(.largeTitle).foregroundStyle(.white)) }
        }.frame(width:side,height:side).clipShape(RoundedRectangle(cornerRadius:15))
            .task(id:server.scope+song.id) {
                art = await ArtworkLoader.shared.image(for:song,on:server,size:360)
            }
    }
}

struct SongColumns {
    let names:[String]
    let width:CGFloat

    var minimum:[CGFloat] {
        let limits:[CGFloat] = names.map { $0 == "Time" ? 48 : $0 == "Song" ? 88 : 62 }
        let scale = min(1,width/limits.reduce(0,+))
        return limits.map { $0*scale }
    }

    // Save proportions of the space left after each column's readable minimum.
    func widths(_ data:Data) -> [CGFloat] {
        let base = minimum
        let extra = max(0,width-base.reduce(0,+))
        var weights:[CGFloat] = names.map { $0 == "Time" ? 0.1 : $0 == "Song" ? 2 : $0 == "Genre" ? 0.7 : 1 }
        if let saved = try? JSONDecoder().decode([CGFloat].self,from:data),
           saved.count == names.count, saved.allSatisfy({ $0 >= 0 }), saved.reduce(0,+) > 0 { weights=saved }
        let total = weights.reduce(0,+)
        return names.indices.map { base[$0] + extra*weights[$0]/total }
    }

    func moved(_ sizes:[CGFloat],at index:Int,by delta:CGFloat) -> [CGFloat] {
        let limits = minimum
        var result = sizes
        var remaining = abs(delta)
        let growing = delta > 0 ? index : index+1
        let donors = delta > 0 ? Array((index+1)..<sizes.count) : Array((0...index).reversed())
        for donor in donors where remaining > 0 {
            let amount = min(remaining,max(0,sizes[donor]-limits[donor]))
            result[donor] -= amount
            result[growing] += amount
            remaining -= amount
        }
        return result
    }

    func encode(_ sizes:[CGFloat]) -> Data {
        let limits = minimum
        return (try? JSONEncoder().encode(names.indices.map { max(0,sizes[$0]-limits[$0]) })) ?? Data()
    }
}

private struct AdjustableSongTable<Content:View>:View {
    let model:SongColumns
    let actions:Int
    let content:([String:CGFloat])->Content
    @AppStorage private var saved:Data
    @GestureState private var drag:(Int,CGFloat)?
    @Environment(\.layoutDirection) private var direction

    init(columns:[String],width:CGFloat,actions:Int,@ViewBuilder content:@escaping ([String:CGFloat])->Content) {
        model=SongColumns(names:columns,width:max(0,width-CGFloat(actions*44)))
        self.actions=actions
        self.content=content
        _saved=AppStorage(wrappedValue:Data(),"songWidths."+columns.joined(separator:"."))
    }

    var body:some View {
        let original=model.widths(saved)
        let sizes=drag.map { model.moved(original,at:$0.0,by:$0.1) } ?? original
        let sign:CGFloat = direction == .rightToLeft ? -1 : 1
        content(Dictionary(uniqueKeysWithValues:zip(model.names,sizes)))
            .overlay(alignment:.topLeading) {
                ZStack(alignment:.topLeading) {
                    ForEach(0..<(sizes.count+actions-1),id:\.self) { i in
                        let x = sizes.prefix(i+1).reduce(0,+) + CGFloat(max(0,i+1-sizes.count)*44)
                        Rectangle().fill(drag?.0 == i ? Color.accentColor : Color.primary.opacity(0.24))
                            .frame(width:1).offset(x:sign*(x-0.5)).allowsHitTesting(false)
                        if i < sizes.count-1 {
                            Capsule().fill(Color.primary.opacity(0.55)).frame(width:3,height:18)
                                .frame(width:28,height:44).contentShape(Rectangle())
                                .gesture(DragGesture(minimumDistance:2,coordinateSpace:.global)
                                    .updating($drag) { value,state,_ in state=(i,sign*value.translation.width) }
                                    .onEnded { value in
                                        saved=model.encode(model.moved(original,at:i,by:sign*value.translation.width))
                                    })
                                .onTapGesture(count:2) { saved=Data() }
                                .accessibilityElement()
                                .accessibilityLabel(Text(LocalizedStringKey(model.names[i])))
                                .accessibilityIdentifier("Resize."+model.names[i])
                                .accessibilityValue(Text("\(Int(sizes[i]))"))
                                .accessibilityAdjustableAction { adjustment in
                                    saved=model.encode(model.moved(original,at:i,by:adjustment == .increment ? 12 : -12))
                                }
                                .offset(x:sign*(x-14))
                        }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }
    }
}

private struct ExpandedPlayback:View {
    @ObservedObject var player:Player
    let server:Server
    let style:LibraryLayout
    let displayColors:[Color]
    private var classic:Bool { style == .classic }
    private var contemporary:Bool { style == .contemporary }
    private var ink:Color { contemporary ? .white : .primary }
    private var accent:Color { contemporary ? .white : Color(red:0.39,green:0.25,blue:0.76) }
    let favorite:(Record)->Void
    let ratingChanged:(String,Int)->Void
    let route:(String)->Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var stations = RadioFavorites.shared
    @State private var panel:RadioPanel?
    @State private var tools:Record?
    @State private var lyrics = false
    @State private var saving = false
    @State private var failure:String?

    var body:some View {
        GeometryReader { geo in
            if let song = player.track {
                let wide = geo.size.width > geo.size.height
                let side = max(90,min(520,wide ? min(geo.size.width*0.42,geo.size.height-28) : min(geo.size.width-40,geo.size.height-346)))
                ScrollView {
                    let layout = wide ? AnyLayout(HStackLayout(spacing:26)) : AnyLayout(VStackLayout(spacing:20))
                    layout {
                        cover(side)
                        controls(song,compact:wide && geo.size.height < 410)
                            .frame(maxWidth:wide ? 470 : max(0,min(520,geo.size.width-36)))
                    }.padding(.horizontal,18).padding(.vertical,12)
                        .frame(maxWidth:.infinity,minHeight:geo.size.height)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .background {
            if classic { BrushedMetal().ignoresSafeArea() }
            else if !contemporary { Color(uiColor:.systemGroupedBackground).ignoresSafeArea() }
            else { ZStack {
                Color(red:0.14,green:0.12,blue:0.21)
                if let artwork=player.artwork {
                    Image(uiImage:artwork).resizable().scaledToFill().scaleEffect(1.3).blur(radius:80).opacity(0.7)
                }
                LinearGradient(colors:[.black.opacity(0.23),.black.opacity(0.58)],startPoint:.top,endPoint:.bottom)
            }.ignoresSafeArea().allowsHitTesting(false) }
        }
        .foregroundStyle(ink).buttonStyle(.plain).tint(accent).preferredColorScheme(contemporary ? .dark : nil)
        .presentationDragIndicator(.visible)
        .onChange(of:player.track?.id) { _,id in if id == nil { dismiss() } }
        .sheet(item:$panel) { RadioDiscovery(panel:$0,player:player,server:server) }
        .sheet(item:$tools) { item in
            NavigationStack { TrackTools(player:player,s:server,song:item,showsDone:true,onRating:ratingChanged) }
        }
        .sheet(isPresented:$lyrics) {
            if let song=player.track { PlaybackLyrics(player:player,server:server,song:song).id(song.id) }
        }
        .alert("Open Pod",isPresented:Binding(get:{failure != nil},set:{ if !$0 { failure=nil } })) {
            Button("OK") { failure=nil }
        } message:{ Text(failure ?? "") }
    }

    private func cover(_ side:CGFloat)->some View {
        ZStack {
            if let picture=player.artwork { Image(uiImage:picture).resizable().scaledToFit() }
            else {
                LinearGradient(colors:[.indigo,.purple],startPoint:.topLeading,endPoint:.bottomTrailing)
                Image(systemName:player.radio ? "antenna.radiowaves.left.and.right":"music.note").font(.system(size:side*0.28))
            }
        }.frame(width:side,height:side).clipShape(RoundedRectangle(cornerRadius:14))
            .shadow(color:.black.opacity(0.36),radius:15,y:9).accessibilityHidden(true)
    }

    private func action(_ symbol:String,_ title:String,_ size:CGFloat = 19,active:Bool=false,run:@escaping ()->Void)->some View {
        let transport = ["Previous","Next","Play or pause"].contains(title)
        let primary = title == "Play or pause"
        let diameter:CGFloat = transport && primary && !contemporary ? 54 : 44
        return Button(action:run) {
            Image(systemName:symbol).font(.system(size:transport && !contemporary ? size*0.68 : size,weight:.medium))
                .foregroundStyle(transport && classic ? Color(white:0.28) : transport && primary ? Color.white : active ? accent : ink)
                .frame(width:diameter,height:diameter)
                .background {
                    if transport && classic {
                        Circle().fill(.linearGradient(colors:[Color(white:0.7),.white],startPoint:.top,endPoint:.bottom))
                            .overlay(Circle().stroke(Color(white:0.38))).padding(3)
                            .background(.linearGradient(colors:[Color(white:0.42),.white],startPoint:.top,endPoint:.bottom),in:Circle())
                    } else if transport && !contemporary {
                        Circle().fill(primary ? accent : Color(uiColor:.secondarySystemGroupedBackground))
                    } else if active { Circle().fill(accent.opacity(0.19)) }
                }.contentShape(Rectangle())
        }.accessibilityLabel(Text(LocalizedStringKey(title)))
    }

    private func controls(_ song:Record,compact:Bool)->some View {
        let liked = player.radio ? stations.isFavorite(song.id) : song.starred != nil
        return VStack(spacing:compact ? 2 : 10) {
            VStack(spacing:4) {
                Text(song.label).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.78)
                Text(player.radio ? (player.radioNowPlaying ?? NSLocalizedString("Live radio",comment:"")) : (song.artist ?? song.album ?? ""))
                    .font(.subheadline).opacity(0.82).lineLimit(1)
            }.multilineTextAlignment(.center)
                .foregroundStyle(classic ? Color.black : Color.white)
                .frame(maxWidth:.infinity)
                .padding(.horizontal,contemporary ? 0 : 20).padding(.vertical,contemporary ? 0 : 9)
                .background {
                    if !contemporary {
                        Capsule().fill(.linearGradient(colors:displayColors,startPoint:.top,endPoint:.bottom))
                            .overlay(Capsule().strokeBorder(.black.opacity(classic ? 0.42 : 0)))
                            .overlay(Capsule().stroke(.black.opacity(classic ? 0.34 : 0),lineWidth:5).blur(radius:3).offset(y:2).clipShape(Capsule()))
                    }
                }
            HStack(spacing:0) {
                action(liked ? "heart.fill":"heart","Favorites") {
                    if player.radio { stations.toggle(song.id) } else { favorite(song) }
                }
                Spacer(minLength:0)
                if player.radio {
                    action("waveform.badge.magnifyingglass","Identify or save song",23) { panel = .identify }
                } else {
                    ForEach(1...5,id:\.self) { n in
                        Button { rate(song,n) } label:{
                            Image(systemName:n <= (song.userRating ?? 0) ? "star.fill":"star")
                                .font(.system(size:17)).frame(maxWidth:44,minHeight:44).contentShape(Rectangle())
                        }.disabled(saving).ratingAccessibility(n,current:song.userRating ?? 0)
                    }
                }
                Spacer(minLength:0)
                action("ellipsis",player.radio ? "Saved Songs":"Track tools") {
                    if player.radio { panel = .saved } else { tools=song }
                }
            }
            if !player.radio {
                VStack(spacing:0) {
                    Slider(value:Binding(get:{player.seconds},set:{player.seek($0)}),in:0...max(1,player.duration))
                        .accessibilityLabel("Playback position")
                    HStack {
                        Text(clock(player.seconds))
                        Spacer()
                        Text(song.album ?? "").lineLimit(1)
                        Spacer()
                        Text("−"+clock(player.duration-player.seconds))
                    }.font(.caption.monospacedDigit()).foregroundStyle(ink.opacity(0.8))
                }
            }
            HStack(spacing:0) {
                if !player.radio { action("shuffle","Shuffle",active:player.shuffle) { player.setShuffle(!player.shuffle) } }
                Spacer()
                action("backward.fill","Previous",25) { player.skip(-1) }
                Spacer()
                action(player.playing ? "pause.fill":"play.fill","Play or pause",compact ? 34 : 40) { player.toggle() }
                Spacer()
                action("forward.fill","Next",25) { player.skip(1) }
                Spacer()
                if !player.radio {
                    action(player.repeatMode.symbol,NSLocalizedString("Repeat",comment:""),active:player.repeatMode != .off,run:player.cycleRepeat)
                        .accessibilityValue(player.repeatMode.title)
                }
            }.padding(.vertical,compact ? 0 : 6)
            HStack(spacing:0) {
                AudioPicker().frame(width:44,height:44)
                Spacer()
                action("gearshape","Settings") { route("settings") }
                Spacer()
                action("chevron.down","Done") { dismiss() }.accessibilityIdentifier("CollapsePlayback")
                Spacer()
                if !player.radio {
                    action("quote.bubble","Lyrics") { lyrics=true }
                    Spacer()
                }
                action(player.radio ? "antenna.radiowaves.left.and.right":"music.note.list",player.radio ? "Radio":"Play Queue") { route(player.radio ? "Radio":"Queue") }
                Spacer()
                SleepTimerButton(player:player,iconOnly:true)
            }.opacity(0.85)
        }
    }

    private func clock(_ seconds:Double)->String {
        let value=seconds.isFinite ? max(0,Int(seconds)) : 0
        return String(format:"%d:%02d",value/60,value%60)
    }

    private func rate(_ song:Record,_ n:Int) {
        let score = song.userRating == n ? 0 : n
        saving=true
        Task {
            defer { saving=false }
            do {
                _ = try await server.get("setRating",["id":song.id,"rating":String(score)])
                guard player.server?.scope == server.scope else { return }
                if player.track?.id == song.id { player.track?.userRating=score }
                for i in player.queue.indices where player.queue[i].id == song.id { player.queue[i].userRating=score }
                player.sessionPlays[song.id]?.userRating=score
                ratingChanged(song.id,score)
            } catch { failure=error.localizedDescription }
        }
    }
}

private struct PlaybackLyrics:View {
    @ObservedObject var player:Player
    let server:Server
    let song:Record
    @Environment(\.dismiss) private var dismiss
    @State private var result:Reply.Lyrics?
    @State private var message:String?
    var body:some View {
        NavigationStack {
            Group {
                if let result,let lines=result.line { LyricsView(player:player,song:song,lines:lines,offset:result.offset ?? 0) }
                else if let message { Text(message).padding() }
                else { ProgressView() }
            }.navigationTitle("Lyrics").podDone { dismiss() }
        }.task {
            do {
                let reply = try await server.get("getLyricsBySongId",["id":song.id])
                result=reply.lyricsList?.preferred
                if result == nil { message=NSLocalizedString("No lyrics available.",comment:"") }
            } catch { message=error.localizedDescription }
        }
    }
}
