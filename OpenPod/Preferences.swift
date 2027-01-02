import SwiftUI
import AppIntents
import Combine
import CoreHaptics
import StoreKit


struct SleepTimerButton:View {
    let player:Player
    var iconOnly = false
    @State private var choosing = false

    var body:some View {
        Button { choosing = true } label: {
            if iconOnly {
                Image(systemName:player.sleepUntil == nil ? "moon.zzz":"moon.zzz.fill")
                    .font(.title3).frame(width:44,height:44).contentShape(Rectangle())
            } else {
                Label("Sleep timer",systemImage:"moon.zzz")
                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                    .contentShape(Rectangle())
            }
        }
        .accessibilityLabel("Sleep timer")
        .sheet(isPresented:$choosing) {
            NavigationStack {
                List {
                    ForEach([15,30,45,60,90],id:\.self) { minutes in
                        Button(Duration.seconds(minutes*60).formatted(.units(allowed:[.minutes]))) {
                            player.sleep(minutes)
                            choosing = false
                        }.accessibilityIdentifier("SleepMinutes.\(minutes)")
                    }
                    if player.sleepUntil != nil {
                        Button("Cancel timer",role:.destructive) {
                            player.sleep(0)
                            choosing = false
                        }
                    }
                }
                .navigationTitle("Sleep timer")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Cancel") { choosing = false } } }
            }.presentationDetents([.medium,.large])
        }
    }
}

struct Preferences: View, Equatable {
    // The parent publishes playback position continuously. This sheet only needs
    // a new parent value when its player or account changes.
    nonisolated static func == (lhs:Preferences,rhs:Preferences) -> Bool {
        lhs.player === rhs.player && lhs.s?.catalogue === rhs.s?.catalogue
    }
    @AppStorage("appearance") private var appearance = PodTheme.system
    let player:Player
    @State private var playbackRevision = 0
    // Skip elapsed time, volume, artwork and other high-frequency player events.
    private var settingsChanges:AnyPublisher<Void,Never> {
        Publishers.MergeMany([
            player.$track.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            player.$radio.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            player.$queue.map(\.isEmpty).removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            player.$sleepUntil.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            player.$syncStatus.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            player.$repeatOne.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            player.$repeatQueue.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]).receive(on:DispatchQueue.main).eraseToAnyPublisher()
    }
    let s:Server?
    @AppStorage("radioBrowserEnabled") private var radioBrowserEnabled=false
    @AppStorage("showAllRadio") private var showAllRadio = false
    @AppStorage("radioIcons") private var radioIcons = false
    @AppStorage("songIcons") private var songIcons = false
    @AppStorage("libraryLayout") private var layout = LibraryLayout.initial
    let connectDemo, connect, disconnect, showDemo: () -> Void
    @Environment(\.dismiss) var dismiss
    private let media = Media.shared
    @AppStorage("wifiRate") var wifi = 320
    @AppStorage("mobileRate") var mobile = 160
    @AppStorage("albumGain") var albumGain = false
    @AppStorage("normalize") var normalize = false
    @AppStorage("continuous") var continuous = false
    @AppStorage("gapless") var gapless = false
    @AppStorage("scrobble") var scrobble = false
    @AppStorage("keepCache") var permanent = false
    @AppStorage("minPlay") var minimum = 0
    @AppStorage("preferAAC") var preferAAC = false
    @AppStorage("behind") var behind = 0
    @AppStorage("ahead") var ahead = 2
    @AppStorage("threshold") var threshold = 50
    @AppStorage("waitForCache") var waitForCache = false
    @AppStorage("cacheAudio") var cache = false
    @AppStorage("cacheRate") var cacheRate = 320
    @AppStorage("cacheMB") var cap = 512
    @AppStorage("wifiOnly") var wifiOnly = 1
    @AppStorage("lcd") var lcd = 0
    @AppStorage("wheel") var wheel = 26
    @AppStorage("hapticsEnabled") var hapticsEnabled = true
    @AppStorage("strength") var strength = 100
    @AppStorage("art") var art = 600
    @AppStorage("interval") var interval = 0
    @AppStorage("defaultSort") var sort = ""
    @ViewState var folders = [Reply.Folder]()
    @ViewState var folder = ""
    @ViewState var info = ""
    @ViewState var note = ""
    @ViewState var working = false
    @ViewState var confirmUpload = false
    @ViewState var lists = [Record]()
    @ViewState var marks = [Reply.Bookmark]()
    @AppStorage("localPlayback") private var offline = false
    func run(_ operation:@escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { try await operation() } catch { note = error.localizedDescription }
        }
    }
    var body: some View {
        let _ = playbackRevision
        NavigationStack {
            List {
                if let s {
                    if s.isDemo {
                        Section {
                            Button { dismiss(); connect() } label: {
                                Label("Connect your own server",systemImage:"server.rack")
                            }
                        } header: {
                            Text("Demo")
                        } footer: {
                            Text("Offline demo details")
                        }
                    }
                    if player.track == nil,let data = Options.store.data(forKey:"resume."+s.scope),
                       let last = try? JSONDecoder().decode(ResumePoint.self,from:data) {
                        Button {
                            player.pendingSeek = last.seconds
                            player.start([last.song],0,s); dismiss()
                        } label: { Label(NSLocalizedString("Resume ",comment:"") + last.song.label,systemImage:"play.circle") }
                    }
                    if let song = player.track, !player.radio {
                        Section("Playing") {
                            NavigationLink { TrackTools(player:player,s:s,song:song,showsDone:true) } label:{
                                Label(song.label,systemImage:"music.note").lineLimit(1)
                            }
                            Button {
                                let position = Int(player.seconds*1000)
                                run {
                                    _ = try await s.get("createBookmark",["id":song.id,"position":String(position)])
                                    note = "Bookmark saved."
                                }
                            } label: { Label("Bookmark current position",systemImage:"bookmark") }
                        }
                    }
                    Section("Library") {
                        if !s.isDemo { NavigationLink { ExploreLibrary(server:s,player:player) } label: { Label("Explore",systemImage:"magnifyingglass") } }
                        if !s.isDemo { NavigationLink { SharedLinks(server:s) } label: { Label("Shared links",systemImage:"link") } }
                        NavigationLink { LibraryOptions() } label: { Label("Library & gestures",systemImage:"hand.draw") }
                        NavigationLink { SiriPreferences(server:s) } label: { Label("Siri & Shortcuts",systemImage:"mic.fill") }
                        NavigationLink { PlaybackActionsView(player:player) } label: { Label("Widgets",systemImage:"square.grid.2x2") }
                        if !s.isDemo {
                        NavigationLink { List { serverSection(s) }.task(id:s.scope) { await loadServer(s) }.navigationTitle("Server & library").keepNavigationBarVisible() } label:{ Label("Server & library",systemImage:"server.rack") }
                        NavigationLink { List { libraryTools(s) }.navigationTitle("Sync & playlists").keepNavigationBarVisible() } label:{ Label("Sync & playlists",systemImage:"arrow.triangle.2.circlepath") }
                        NavigationLink { List {
                            downloads(s)
                        }

                            .navigationTitle("Downloads").keepNavigationBarVisible() } label:{ Label("Downloads",systemImage:"arrow.down.circle") }
                        }
                    }
                } else {
                    Section {
                        Button { dismiss(); connect() } label: { Label("Connect your own server",systemImage:"server.rack") }
                        Button(action:connectDemo) { Label("Virtual demo server",systemImage:"music.note.list") }
                    } header: { Text("Server") } footer: { Text("Offline demo details") }
                }
                Section("Listening") {
                    NavigationLink { SoundSettings(player:player) } label: { Label("Sound & transitions",systemImage:"slider.vertical.3") }
                    NavigationLink {
                        KaraokePreferences(server:s)
                    } label: {
                        Label("Karaoke",systemImage:"music.mic")
                    }.accessibilityIdentifier("KaraokePreferences")
                    if s?.isDemo == false { NavigationLink { RadioSyncSettings() } label: { Label("Radio sync",systemImage:"icloud") } }
                    NavigationLink { ListeningProfiles(player:player) } label: { Label("Listening profiles",systemImage:"slider.horizontal.3") }
                    NavigationLink { List { playback }.navigationTitle("Audio & playback").keepNavigationBarVisible() } label: { Label("Audio & playback",systemImage:"waveform") }
                }
                style
                Section("Library views") {
                    Picker(selection:$showAllRadio) {
                        Text("By country").tag(false)
                        Text("Show all").tag(true)
                    } label: { Label("Radio grouping",systemImage:"globe") }
                    Picker(selection:$radioIcons) {
                        Label("List",systemImage:"list.bullet").tag(false)
                        Label("Icons",systemImage:"square.grid.2x2").tag(true)
                    } label: { Label("Radio",systemImage:"antenna.radiowaves.left.and.right") }
                    Picker(selection:$songIcons) {
                        Label("List",systemImage:"list.bullet").tag(false)
                        Label("Icons",systemImage:"square.grid.2x2").tag(true)
                    } label: { Label("Songs",systemImage:"music.note.list") }
                }
                if let s,!s.isDemo {
                    Section {
                        Toggle(isOn:$radioBrowserEnabled) { Label("Radio Browser",systemImage:"globe") }
                        if radioBrowserEnabled && !offline {
                            NavigationLink { DiscoverStations(server:s,player:player) } label:{ Label("Discover stations",systemImage:"magnifyingglass") }
                        }
                    } header: {
                        Text("Radio discovery")
                    } footer: {
                        Text("Optional. Searches send your search terms, filters and IP address to the Radio Browser API. Your Navidrome login and library stay private.")
                    }
                }
                Section("Theme") {
                    ThemePicker()
                    Picker(selection:$layout) {
                        Text("Classic").tag(LibraryLayout.classic)
                        Text("Classic Reimagined").tag(LibraryLayout.reimagined)
                        Text("Contemporary").tag(LibraryLayout.contemporary)
                    } label: { Label("Library layout",systemImage:"rectangle.split.3x1") }.accessibilityIdentifier("LibraryLayout")
                    NavigationLink { SkinPicker() } label: { Label("Skins",systemImage:"paintpalette") }
                    Link(destination:URL(string:UIApplication.openSettingsURLString)!) {
                        Label("Language",systemImage:"globe")
                    }
                }
                Section("Support") {
                    NavigationLink { PodDiagnostics(server:s,player:player) } label: { Label("Diagnostics",systemImage:"stethoscope") }
                    if let s { NavigationLink { PersonalExport(server:s,player:player) } label: { Label("Export my data",systemImage:"square.and.arrow.up") } }
                    Button { dismiss(); showDemo() } label: { Label("Show demo", systemImage:"play.rectangle") }
                    Link(destination:URL(string:"https://open-pod.de/privacy.html")!) { Label("Privacy",systemImage:"lock") }
                    Menu {
                        feedback("Report a bug","ladybug","Bug","What happened? What did you expect? Include steps to reproduce.")
                        feedback("Suggest an idea","lightbulb","Idea","What would you like to do in Open Pod?")
                        feedback("Something else","bubble.left","Feedback","What would you like to share?")
                    } label:{ Label("Leave feedback",systemImage:"bubble.left.and.bubble.right") }
                }
                aboutSection
            }.listStyle(.insetGrouped).navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
                .podDone { dismiss() }
                .overlay { if working { ProgressView().padding().background(.regularMaterial,in:Capsule()) } }
                .alert("Open Pod",isPresented:Binding(get:{!note.isEmpty},set:{if !$0 {note = ""}})) { Button("OK") {} } message:{Text(NSLocalizedString(note,comment:""))}
                .preferredColorScheme(appearance.scheme)
        }
        .presentationContentInteraction(.scrolls)
        .task {
            for await _ in settingsChanges.debounce(for:.milliseconds(80),scheduler:DispatchQueue.main).values {
                playbackRevision &+= 1
            }
        }
    }
    private func loadServer(_ server:Server) async {
        folder = server.library
        do {
            let ping = try await server.get("ping")
            try Task.checkCancellation()
            info = "Connected · " + (ping.serverVersion ?? ping.version ?? "Navidrome")
            let loaded = try await server.get("getMusicFolders").musicFolders?.musicFolder ?? []
            if !Task.isCancelled { folders = loaded }
        } catch { if !Task.isCancelled { info = error.localizedDescription } }
    }
    func serverSection(_ server:Server) -> some View {

        Section("Server") {
            if !server.isDemo { NavigationLink { AccountList(server:server) } label: { Label("Saved accounts",systemImage:"person.2") } }
            if !server.isDemo { NavigationLink { ServerAddresses(server:server) } label: { Label("Server addresses",systemImage:"network") } }
            LabeledContent { Text(server.address).font(.footnote).textSelection(.enabled) } label: { Label("Address",systemImage:"link") }
            LabeledContent { Text(server.user) } label: { Label("Account",systemImage:"person") }
            ServerTests(server:server)
            Button { dismiss(); connect() } label: { Label("Connect your own server",systemImage:"server.rack") }
            Button(role:.destructive) { dismiss(); disconnect() } label: { Label("Disconnect",systemImage:"rectangle.portrait.and.arrow.right") }
            Text(info.isEmpty ? NSLocalizedString("Checking connection…",comment:"") : info).font(.footnote)
            Picker(selection:$folder) {
                Text("All").tag("")
                ForEach(folders) { Text($0.name).tag($0.id) }
            } label: { Label("Music library",systemImage:"folder") }.onChange(of:folder) { _,value in
                UserDefaults.standard.set(value,forKey:"folder."+server.scope)
            }
            Picker(selection:$interval) {
                Text("Manual").tag(0); Text(Duration.seconds(900).formatted(.units(allowed:[.minutes]))).tag(15); Text("Hourly").tag(60)
            } label: { Label("Library refresh",systemImage:"arrow.clockwise") }
            Picker(selection:$sort) {
                Text("Server order").tag("")
                ForEach(["Song","Artist","Album","Genre"],id:\.self) { Text(NSLocalizedString($0,comment:"")) }
            } label: { Label("Default song order",systemImage:"arrow.up.arrow.down") }
        }
    }
    func libraryTools(_ server:Server) -> some View {
        Group {
            Section("Sync") {
                if !server.isDemo {
                    Toggle("Automatically save queue",isOn:Binding(get:{ Options.enabled("queueSync."+server.scope) },set:{ value in
                        playbackRevision &+= 1
                        Options.store.set(value,forKey:"queueSync."+server.scope)
                        player.stopUpload()
                        if value { player.checkpoint() }
                    }))
                    Text("Replaces your Navidrome queue every 30 seconds during playback and on pause.").font(.footnote)
                    Toggle("Play saved queue on launch when idle",isOn:Binding(get:{ Options.enabled("queueRestore."+server.scope) },set:{ playbackRevision &+= 1; Options.store.set($0,forKey:"queueRestore."+server.scope) }))
                    if !player.syncStatus.isEmpty { Text(player.syncStatus).font(.caption) }
                    Button { confirmUpload = true } label: { Label("Save queue to Navidrome",systemImage:"square.and.arrow.down") }.disabled(player.queue.isEmpty)
                        .confirmationDialog("Replace the queue saved on Navidrome?",isPresented:$confirmUpload,titleVisibility:.visible) {
                            Button("Replace saved queue") {
                                let ids = player.queue.map(\.id)
                                let selected = player.index, elapsed = player.seconds
                                run { try await server.saveQueue(ids,selected,elapsed); note = "Queue saved." }
                            }
                        }
                    Button {
                        run {
                            guard let q = try await server.savedQueue(),let songs = q.entry,!songs.isEmpty else { note = "No saved queue."; return }
                            player.resumeSaved(q,on:server)
                            dismiss()
                        }
                    } label: { Label("Resume saved queue",systemImage:"play.circle") }
                }
                Button { run {
                    marks = try await server.get("getBookmarks").bookmarks?.bookmark ?? []
                    if marks.isEmpty { note = "No bookmarks." }
                } } label: { Label("Load bookmarks",systemImage:"bookmark") }
                ForEach(marks,id:\.entry.id) { mark in
                    Button {
                        player.pendingSeek = mark.position/1000
                        player.start([mark.entry],0,server); dismiss()
                    } label: { Label(mark.entry.label+" · "+String(Int(mark.position/1000))+"s",systemImage:"bookmark.fill") }.swipeActions {
                        Button("Delete",role:.destructive) { run {
                            _ = try await server.get("deleteBookmark",["id":mark.entry.id])
                            marks.removeAll { $0.entry.id == mark.entry.id }
                        } }
                    }
                }
            }
            Section("Library tools") {
                Button { run {
                    lists = try await server.get("getPlaylists").playlists?.playlist ?? []
                    if lists.isEmpty { note = "Create a playlist with + in the inside library." }
                } } label: { Label("Manage playlists",systemImage:"music.note.list") }
                ForEach(lists) { list in
                    NavigationLink { PlaylistEditor(server:server,list:list) { lists = [] } } label: { Label(list.label,systemImage:list.readonly == true ? "lock" : "music.note.list") }.disabled(list.readonly == true)
                }
            }
        }
    }
    @ViewBuilder func downloads(_ server:Server) -> some View {
        Section { RecentDownloadsButton(server:server) }
        Section {
            Toggle("Offline mode",isOn:$offline).onChange(of:offline) { _,enabled in
                if enabled { player.reset(); dismiss() }
            }
        } footer: { Text("Play only music on this device. Switching offline stops playback and cancels pending downloads.") }
        Section {
            deliveryPicker
            if cache {
                if !permanent || waitForCache { Picker("Cache quality",selection:$cacheRate) {
                    ForEach([32,48,64,80,96,112,128,160,192,224,256,320],id:\.self) { Text("\($0) kbps MP3").tag($0) }
                }
                }
                Stepper("Save ahead: \(ahead)",value:$ahead,in:0...12)
                Stepper("Save behind: \(behind)",value:$behind,in:0...6)
                if !waitForCache { Toggle("Keep as permanent downloads",isOn:$permanent) }
                if permanent && !waitForCache { Text("Downloads original files over Wi-Fi. Permanent files have no cache limit.").font(.footnote) }
            }
        } header: { Text("On this iPhone") }
        SettingsTransferRows(server:server,note:$note)
        Section("Storage") {
            Toggle(isOn:Binding(get:{wifiOnly == 1},set:{wifiOnly = $0 ? 1:0})) { Label("Wi-Fi only downloads",systemImage:"wifi") }
            if cache {
                Picker(selection:$cap) {
                    ForEach([128,512,1024,4096],id:\.self) { Text("\($0) MB").tag($0) }
                } label: { Label("Cache limit",systemImage:"externaldrive") }.onChange(of:cap) { _,_ in media.trim(server) }
            }
            Button { media.trim(server,clear:true); note = "Cache cleared. Downloads kept." } label: { Label("Clear temporary cache",systemImage:"trash") }
        }
        LocalTracks(server:server,player:player) { dismiss() }
    }
    var deliveryPicker:some View {
        Group {
            Picker("Song playback",selection:Binding(get:{cache ? (waitForCache ? 2 : 1) : 0},set:{ value in
                waitForCache = value == 2
                cache = value != 0
            })) {
                Text("Stream directly").tag(0)
                Text("Stream and cache").tag(1)
                Text("Cache before playing").tag(2)
            }
            Text(!cache ? "Use downloads first, otherwise stream without saving." : waitForCache ? "On Wi-Fi, wait for the full cached copy before playback. Stream if caching fails or on cellular. Live radio always streams." : "Start right away and save copies in the background on Wi-Fi.").font(.footnote).foregroundStyle(.secondary)
        }
    }
    func quality(_ title:String,_ icon:String,_ binding:Binding<Int>) -> some View {
        Picker(selection:binding) {
            Text("Server default").tag(-1)
            Text("FLAC (lossless)").tag(-2)
            Text("Original").tag(0)
            ForEach([32,48,64,80,96,112,128,160,192,224,256,320],id:\.self) { Text("\($0) kbps \(preferAAC ? "AAC" : "MP3")").tag($0) }
        } label: { Label(NSLocalizedString(title,comment:""),systemImage:icon) }
    }
    var playback:some View {
        Group {
            Section("Audio") {
                if s?.isDemo == false {
                LabeledContent { Text(media.wifi ? "Wi-Fi":"Cellular / other") } label: { Label("Network profile",systemImage:"wifi") }
                Toggle("Prefer AAC when transcoding",isOn:$preferAAC)
                quality("Wi-Fi","wifi",$wifi); quality("Cellular / other","antenna.radiowaves.left.and.right",$mobile)
                Text("Applies to network streams. Downloads take priority. FLAC requires server support. The demo plays original audio.").font(.footnote)
                Toggle(isOn:$normalize) { Label("ReplayGain normalization",systemImage:"slider.horizontal.3") }.onChange(of:normalize) { _,_ in player.adjustGain() }
                if normalize { Toggle("Prefer album gain",isOn:$albumGain).onChange(of:albumGain) { _,_ in player.adjustGain() } }
                }
                Toggle(isOn:$gapless) { Label("Gapless playback",systemImage:"arrow.right.to.line") }.onChange(of:gapless) { _,_ in player.prepareNext() }
                Text("Prepares the next track in the player for a smooth transition. This does not save an offline copy.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Playback") {
                if s?.isDemo == false {
                Toggle("Continuous playback",isOn:$continuous).onChange(of:continuous) { _,on in
                    if on { player.extendQueue() } else if player.station == nil { player.stopStation() }
                }
                Text("Adds music from your server when you reach the last song. Repeat takes priority.").font(.footnote)
                    if scrobble { Stepper("Report after \(threshold)% or 4 minutes",value:$threshold,in:10...90,step:10) }
                    Toggle(isOn:$scrobble) { Label("Sync play history",systemImage:"clock.arrow.circlepath") }
                    if scrobble { Stepper("Minimum listening: \(minimum) s",value:$minimum,in:0...120,step:5) }
                    if let s { Toggle("Report now playing",isOn:Binding(get:{ Options.enabled("nowPlaying."+s.scope) },set:{ value in
                        playbackRevision &+= 1
                        Options.store.set(value,forKey:"nowPlaying."+s.scope)
                    }))
                    Text("Sends a separate now-playing notification to this server when playback starts.").font(.footnote) }
                }
                Picker(selection:Binding(get:{player.repeatMode},set:{player.repeatMode = $0})) {
                    ForEach(Player.RepeatMode.allCases,id:\.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: { Label("Repeat",systemImage:"repeat") }
                SleepTimerButton(player:player)
                if let date = player.sleepUntil { Text(NSLocalizedString("Stops at ",comment:"") + date.formatted(date:.omitted,time:.shortened)) }
            }
        }
    }
    var style: some View {
        Section("Player") {
            Picker(selection:$lcd) { Text("Blue").tag(0); Text("Sage").tag(1); Text("Silver").tag(2) } label: { Label("LCD",systemImage:"rectangle.inset.filled") }
            Picker(selection:$wheel) { Text("Slow").tag(38); Text("Standard").tag(26); Text("Fast").tag(16) } label: { Label("Wheel sensitivity",systemImage:"dial.medium") }
            Toggle(isOn:Binding(get:{ hapticsEnabled && strength > 0 },set:{ enabled in
                hapticsEnabled = enabled
                if enabled && strength == 0 { strength = 100 }
            })) { Label("Haptics",systemImage:"iphone.radiowaves.left.and.right") }
            if hapticsEnabled && strength > 0 {
                Picker(selection:$strength) { Text("Light").tag(45); Text("Strong").tag(100) } label: { Label("Strength",systemImage:"slider.horizontal.3") }
                Button {
                    guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
                        note = "This device does not support haptics."; return
                    }
                    run {
                        let generator = UIImpactFeedbackGenerator(style:.heavy)
                        for _ in 0..<3 {
                            generator.prepare()
                            try await Task.sleep(for:.milliseconds(300))
                            generator.impactOccurred(intensity:Options.strength)
                        }
                        note = "If you didn’t feel three taps, enable Vibration in Settings → Accessibility → Touch and System Haptics in Sounds & Haptics."
                    }
                } label: { Label("Test haptics",systemImage:"waveform") }
            }
            Picker(selection:$art) { Text("Low").tag(200); Text("Standard").tag(600); Text("High").tag(1200) } label: { Label("Artwork",systemImage:"photo") }
        }
    }
    @Environment(\.openURL) private var openURL
    private func rateApp() {
        run {
            let result = try await AppTransaction.shared
            guard case .verified(let purchase) = result,
                  purchase.environment == .production,
                  let id = purchase.appID, id > 0,
                  let url = URL(string:"https://apps.apple.com/app/id\(id)?action=write-review") else {
                note = "Reviews are available in the App Store version of Open Pod."
                return
            }
            openURL(url)
        }
    }

    private func feedback(_ label:String,_ icon:String,_ category:String,_ question:String) -> some View {
        var url = URLComponents(string:"https://github.com/gruenwelt/open-pod/issues/new")!
        url.queryItems = [URLQueryItem(name:"title",value:"[\(category)] "),
                          URLQueryItem(name:"body",value:"This issue will be public. Leave out server addresses, passwords, tokens and personal details.\n\n"+question)]
        return Link(destination:url.url!) { Label(NSLocalizedString(label,comment:""),systemImage:icon) }
    }
    private var aboutSection: some View {
        Section("About") {
            LabeledContent {
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            } label: { Label("Version",systemImage:"info.circle") }
            Link(destination:URL(string:"https://github.com/gruenwelt/open-pod")!) { Label("Source on GitHub",systemImage:"chevron.left.forwardslash.chevron.right") }
            NavigationLink {
                ScrollView { Text((try? String(contentsOf:Bundle.main.url(forResource:"License",withExtension:"txt") ?? URL.documentsDirectory,encoding:.utf8)) ?? "MIT License").padding() }.navigationTitle("License").keepNavigationBarVisible()
            } label: { Label("MIT license",systemImage:"doc.text") }
            Button(action:rateApp) { Label("Rate Open Pod",systemImage:"star") }.tint(.primary)
        }
    }
}

extension View {
    // Use one native toolbar action so the system draws a single control at every size.
    func podDone(visible:Bool = true, _ close:@escaping () -> Void) -> some View {
        self.toolbar {
            if visible {
                ToolbarItem(placement:.confirmationAction) { Button("Done", action:close) }
            }
        }.keepNavigationBarVisible()
    }

    // Keep navigation titles and Done/Back buttons visible while lists scroll on iOS 27+.
    @ViewBuilder func keepNavigationBarVisible() -> some View {
        if #available(iOS 27.0, *) {
            navigationBarTitleDisplayMode(.inline).toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct PlaybackActionsView:View {
    @ObservedObject var player:Player
    @State private var problem = ""
    @State private var waiting = false
    var body:some View {
        List {
            Section {
                VStack(alignment:.leading,spacing:9) {
                    Label(player.track?.label ?? "Open Pod",systemImage:"waveform").font(.headline).lineLimit(1)
                    if let song = player.track { Text(song.credit).font(.caption).lineLimit(1) }
                    HStack {
                        key(.previous,"backward.fill","Previous")
                        key(.toggle,player.playing ? "pause.fill":"play.fill","Play or pause")
                        key(.next,"forward.fill","Next")
                    }
                    HStack {
                        key(.shuffle,"shuffle","Shuffle library")
                        key(.downloads,"arrow.down.circle.fill","Play downloads")
                        key(.favorites,"heart.fill","Play favorites")
                    }
                }.padding().foregroundStyle(.white).background(LinearGradient(colors:[.purple,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } footer: { Text("Try the controls here. Shuffle, downloads and favorites start a new queue.") }
            Section("Home Screen") {
                Text("Touch and hold the Home Screen, choose Edit, then Add Widget. Search for Open Pod controls and choose a size.")
            }
        }.navigationTitle("Widgets").keepNavigationBarVisible()
            .alert("Open Pod",isPresented:Binding(get:{ !problem.isEmpty },set:{ if !$0 { problem = "" } })) { Button("OK") {} } message:{ Text(problem) }
    }
    func key(_ action:PodAction,_ icon:String,_ label:String) -> some View {
        Button {
            waiting = true
            Task {
                defer { waiting = false }
                do { try await player.runAction(action,fromWidget:true) }
                catch { problem = error.localizedDescription }
            }
        } label: {
            Image(systemName:icon).frame(maxWidth:.infinity,minHeight:44).background(.white.opacity(0.17),in:Capsule())
        }.buttonStyle(.plain).accessibilityLabel(Text(label)).disabled(waiting)
    }
}

struct ShortcutHelp:Identifiable,View {
    let kind:String
    let name:String
    var id:String { kind+name }
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                Section("Create a personal shortcut") {
                    Text("1. Open Shortcuts, tap + and search for Open Pod.")
                    Text("2. Choose "+(kind == "Song" ? "Play a song" : kind == "Station" ? "Play radio station" : "Play library collection and select "+kind)+".")
                    Text("3. Choose or enter “"+name+"”.").textSelection(.enabled)
                    Button("Copy name") { UIPasteboard.general.string = name }
                    Text("4. Name the shortcut with the phrase you want to say to Siri.")
                    ShortcutsLink()
                }
            }.navigationTitle("Siri Shortcut").navigationBarTitleDisplayMode(.inline)
            .podDone { dismiss() }
        }
    }
}

struct SiriPreferences:View {
    let server:Server
    @AppStorage("siriMusic") var music = "resume"
    @AppStorage("siriPause") var pause = false
    @AppStorage("siriRadioFavorites") var radioFavorites = false
    @AppStorage("siriPriority") var priority = "Automatic"
    @AppStorage private var station:String
    @AppStorage private var playlist:String
    @State private var stations:[Reply.Radio] = []
    @State private var lists:[Record] = []
    @State private var problem = ""
    init(server:Server) {
        self.server = server
        _station = AppStorage(wrappedValue:"","siriStation."+server.scope)
        _playlist = AppStorage(wrappedValue:"","siriPlaylist."+server.scope)
    }
    var body:some View {
        List {
            Section {
                Picker("Play music",selection:$music) {
                    Text("Resume").tag("resume")
                    Text("Shuffle").tag("shuffle")
                    Text("Playlist").tag("playlist")
                }
                if music == "playlist" {
                    Picker("Playlist",selection:$playlist) {
                        Text("Choose a playlist").tag("")
                        ForEach(lists) { Text($0.label).tag($0.label) }
                    }
                }
                Picker("Play radio",selection:$station) {
                    Text("Last played").tag("")
                    ForEach(stations) { Text($0.displayName).tag($0.id) }
                }
                Picker("Play favorites",selection:$radioFavorites) {
                    Text("Songs").tag(false)
                    Text("Radio stations").tag(true)
                }
                Picker("Search priority",selection:$priority) {
                    ForEach(["Automatic","Song","Artist","Album","Playlist","Station"],id:\.self) { Text($0) }
                }
                Toggle("Start music automatically",isOn:Binding(get:{ !pause },set:{ pause = !$0 }))
                if !problem.isEmpty { Text(problem).font(.footnote) }
                Button("Reset Siri preferences") {
                    music = "resume"; pause = false; radioFavorites = false; priority = "Automatic"; station = ""; playlist = ""
                }
            } header: { Text("Playback defaults") } footer: {
                Text("Priority applies to names without a media type. Turn off automatic playback to load new music paused. Resume and live radio always start playing.")
            }
            Section("Try saying") {
                examples("Music",["Play Skyfall","Play artist Adele","Play album 25 by Adele","Play my driving playlist","Play something new","Shuffle music"])
                examples("Radio",["Play radio","Play my last radio station","Play a station"])
                examples("Playback",["Resume playback","Play favorites","Play downloads","Next song","Previous song","Toggle playback"])
            }
            Section("Personal shortcuts") {
                Text("In Shortcuts, tap + and search for Open Pod. Choose an action and name it with your own phrase, like “Morning radio”.")
                ShortcutsLink()
            }
        }.navigationTitle("Siri & Shortcuts").keepNavigationBarVisible()
        .task {
            do { stations = try await server.radioStations() } catch { problem = "Could not load stations." }
            do { lists = try await server.get("getPlaylists").playlists?.playlist ?? [] } catch { problem += " Could not load playlists." }
        }
    }
    func examples(_ title:String,_ phrases:[String]) -> some View {
        DisclosureGroup(title) {
            ForEach(phrases,id:\.self) { phrase in Text("“"+phrase+" in Open Pod”") }
        }
    }
}

struct SongDownloadButton:View {
    let server:Server
    let song:Record
    var selected = false
    @ObservedObject private var transfers = Transfers.shared
    @ObservedObject private var media = Media.shared
    @State private var failure:String?
    var body:some View {
        let saved = media.saved(server,song) || media.isKept(server,song)
        let job = transfers.job(for:server,song)
        let pending = job != nil && job?.failure == nil
        let title = saved ? "Downloaded" : pending ? "Downloading original" : job == nil ? "Download original":"Retry download"
        Button {
            do { try transfers.enqueue(server,song) }
            catch { failure = error.localizedDescription }
        } label:{
            Group {
                if pending {
                    if let progress = job?.fraction {
                        ZStack {
                            Circle().stroke(.secondary.opacity(0.3),lineWidth:2)
                            Circle().trim(from:0,to:progress).stroke(lineWidth:2).rotationEffect(.degrees(-90))
                        }.frame(width:17,height:17)
                    } else { ProgressView().controlSize(.small) }
                } else {
                    Image(systemName:saved ? "checkmark.circle.fill" : job == nil ? "arrow.down.circle" : "arrow.clockwise.circle")
                        .font(.system(size:17))
                }
            }.frame(width:44,height:44).contentShape(Rectangle())
                .foregroundStyle(selected ? Color.white : saved ? Color.green : Color.secondary)
        }.buttonStyle(.plain).disabled(saved || pending)
            .accessibilityLabel(NSLocalizedString(title,comment:"") + ", " + song.label)
            .accessibilityIdentifier("SongDownload")
            .alert("Downloads",isPresented:Binding(get:{ failure != nil },set:{ if !$0 { failure=nil } })) {
                Button("OK") { failure=nil }
            } message: { Text(failure ?? "") }
    }
}

struct RecentDownloadsButton:View {
    let server:Server
    @State private var pending = [Record]()
    @State private var running = false
    @State private var message:String?
    @AppStorage("localPlayback") private var offline = false
    @AppStorage("hideExplicit") private var clean = false
    var body:some View {
        Button {
            running=true
            Task {
                defer { running=false }
                do {
                    let cache = server.catalogue
                    let songs: [Record]
                    if await cache.snapshot(server) != nil {
                        songs = try await cache.rows("Recently Added",server:server,plays:[])
                    } else {
                        songs = try await server.recentSongs(played:false)
                    }
                    let queued = Set(Transfers.shared.jobs.filter { $0.info.scope == server.scope && $0.failure == nil }.map { $0.info.song.id })
                    let media = Media.shared, source = server, hide = clean
                    let candidates = await Task.detached(priority:.utility) {
                        var seen = queued
                        return songs.filter { song in
                            (!hide || song.explicitStatus?.lowercased() != "explicit") &&
                            seen.insert(song.id).inserted && !media.saved(source,song) && !media.isKept(source,song)
                        }
                    }.value
                    if candidates.isEmpty { message = NSLocalizedString("No songs found to download.",comment:"") }
                    else { pending = candidates }
                } catch { message = error.localizedDescription }
            }
        } label:{
            HStack {
                Label {
                    Text(String(format:NSLocalizedString("Download latest %d songs",comment:""),Server.recentlyAddedLimit))
                } icon: { Image(systemName:"arrow.down.circle") }
                if running { ProgressView().controlSize(.small) }
            }
        }.disabled(offline || running)
        .alert("Recently added",isPresented:Binding(get:{ !pending.isEmpty },set:{ if !$0 { pending=[] } }),presenting:pending) { songs in
            Button("Cancel",role:.cancel) {}
            Button(songs.count == 1 ? NSLocalizedString("Download original",comment:"") :
                   String(format:NSLocalizedString("Download %d songs",comment:""),songs.count)) {
                running = true
                Task {
                    defer { running=false }
                    do {
                        for (index,song) in songs.enumerated() {
                            if !Media.shared.isKept(server,song) { try Transfers.shared.enqueue(server,song) }
                            if index.isMultiple(of:12) { await Task.yield() }
                        }
                    } catch { message = error.localizedDescription }
                }
            }
        } message:{ songs in
            let sizes = songs.compactMap(\.size)
            let total = sizes.reduce(0.0) { $0 + Double($1) }
            let size = sizes.count == songs.count && sizes.allSatisfy { $0 > 0 } && total < Double(Int64.max)
                ? ByteCountFormatter.string(fromByteCount:Int64(total),countStyle:.file)
                : NSLocalizedString("Size unknown",comment:"")
            Text(String(songs.count) + " " + NSLocalizedString(songs.count == 1 ? "Song":"Songs",comment:"") + " · " + size)
        }
        .alert("Downloads",isPresented:Binding(get:{ message != nil },set:{ if !$0 { message=nil } })) {
            Button("OK") { message=nil }
        } message: { Text(message ?? "") }
    }
}

private struct SettingsTransferRows:View {
    let server:Server
    @Binding var note:String
    @State private var jobs = [Transfers.Job]()
    private let transfers=Transfers.shared
    var body:some View {
        Section("Download manager") {
            if jobs.isEmpty { Label("No pending downloads",systemImage:"checkmark.circle") }
            ForEach(jobs) { job in
                VStack(alignment:.leading,spacing:8) {
                    Text(job.info.song.label).font(.headline)
                    if let failure = job.failure {
                        Text(failure).font(.caption)
                        Button("Retry") { do { try transfers.enqueue(server,job.info.song) } catch { note=error.localizedDescription } }
                    } else {
                        ProgressView(value:job.fraction)
                    }
                    Button(job.failure == nil ? "Cancel" : "Dismiss",role:.destructive) { transfers.discard(job) }
                }.buttonStyle(.borderless)
            }
        }
        .task(id:server.scope) {
            let scope=server.scope
            for await values in transfers.$jobs.throttle(for:.milliseconds(250),scheduler:DispatchQueue.main,latest:true).values {
                jobs=values.filter { $0.info.scope == scope }
            }
        }
    }
}

private struct KaraokePreferences:View {
    let server:Server?
    @AppStorage("karaokeAI") private var askRemoval = true
    @AppStorage("karaokeText") private var textSize = 32.0

    var body:some View {
        List {
            Section {
                Toggle("Ask to remove vocals",isOn:$askRemoval)
            } footer: {
                VStack(alignment:.leading,spacing:6) {
                    Text("Existing backing tracks play immediately. New ones are created on this device only when you choose Remove vocals.")
                    VocalRemovalNotice()
                }
            }
            Section {
                NavigationLink { KaraokeModelSettings() } label: {
                    Label("AI models", systemImage:"arrow.down.circle")
                }.accessibilityIdentifier("KaraokeModels")
                if let server, !server.isDemo {
                    NavigationLink { KaraokeStorage(server:server) } label: {
                        Label("Karaoke storage",systemImage:"internaldrive")
                    }.accessibilityIdentifier("KaraokeStorage")
                }
            }
            if let server, !server.isDemo { KaraokeFolderLink(server:server) }
            Section {
                Stepper(value:$textSize,in:20...48,step:2) {
                    LabeledContent("Lyric text size",value:String(Int(textSize)))
                }.accessibilityIdentifier("KaraokeTextSize")
            }
            Section {
                Link(destination:URL(string:"https://github.com/J0R6IT0/navidrome-lyrics-plugin#readme")!) {
                    HStack {
                        Label { Text(verbatim:"nd-lyrics") } icon: { Image(systemName:"puzzlepiece.extension") }
                        Spacer()
                        Image(systemName:"arrow.up.right.square").accessibilityHidden(true)
                    }
                }.accessibilityIdentifier("KaraokeLyricsPlugin")
            } header: {
                Text("Recommended Navidrome plugin")
            } footer: {
                Text("Install nd-lyrics on your server and choose “Best sync level” to prefer word timing. Providers may receive song details. Tap nd-lyrics for setup instructions.")
            }
        }.navigationTitle("Karaoke").keepNavigationBarVisible()
    }
}
