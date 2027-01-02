import SwiftUI
import AVFoundation

private let availableGreen = Color(red:0.29,green:0.89,blue:0.47)
private let mint = Color(red:0.39,green:0.96,blue:0.82)
private let rose = Color(red:1,green:0.53,blue:0.73)
private let night = Color(red:0.046,green:0.048,blue:0.105)

private enum KaraokePanel:String, Identifiable {
    case songs, controls
    var id:String { rawValue }
}

struct KaraokeRoom:View {
    @ObservedObject var player:Player
    let server:Server?
    var initial:Record?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var downloads = KaraokeDownloads.shared
    @StateObject private var session = KaraokeSession()
    @State private var panel:KaraokePanel?
    @State private var action:KaraokeAction?
    @State private var transcriber = KaraokeTranscriber()
    @State private var generating = false
    @State private var filter:SingingFilter = .all
    @State private var editing:Record?
    @State private var planner:KaraokePlan?
    @State private var history=false
    @State private var missingOnly = true
    @State private var started = false
    @State private var oldIdle = false
    @State private var songs:[Record] = []
    @State private var alternateVersions = Set<String>()
    @State private var availability:[String:KaraokeFiles.Availability] = [:]
    @State private var sharedLyrics:[String:KaraokeFiles.Availability] = [:]
    @State private var localBacking = Set<String>()
    @AppStorage("karaokeAI") private var askRemoval = true
    private func hasBacking(_ song:Record) -> Bool {
        localBacking.contains(song.id)
    }
    @State private var timedOnly = false
    @State private var backingOnly = false
    @State private var folderRevision = 0
    @State private var refreshAll = false
    @State private var fetching = false
    @State private var failed = false
    @State private var reload = 0
    @State private var query = ""
    @State private var songListQuery = ""
    @State private var micIssue = ""
    @AppStorage("karaokeText") private var textSize = 32.0
    private var mic:KaraokeMic { session.mic }

    var body: some View {
        ZStack {
            night.ignoresSafeArea()
            RadialGradient(colors:[Color.indigo.opacity(0.42),.clear],center:.topLeading,
                           startRadius:0,endRadius:530).ignoresSafeArea()
            RadialGradient(colors:[rose.opacity(0.13),.clear],center:.bottomTrailing,
                           startRadius:0,endRadius:360).ignoresSafeArea()
            if let server {
                if let song = session.song {
                    stage(song,server)
                } else {
                    library(server,embedded:false)
                }
            } else {
                VStack(spacing:16) {
                    Image(systemName:"music.mic").font(.largeTitle).foregroundStyle(mint)
                    Text("Connect your own server")
                    Button("Done") { dismiss() }.buttonStyle(.bordered)
                }
            }
        }
        .foregroundStyle(.white).tint(mint).preferredColorScheme(.dark)
        .buttonStyle(.plain)
        .sheet(item:$panel) { item in
            if let server {
                Group {
                    switch item {
                    case .songs: library(server,embedded:true).foregroundStyle(.white).background(night)
                    case .controls: controls
                    }
                }.preferredColorScheme(.dark).tint(mint)
            }
        }
        .task(id:"\(server?.scope ?? "")-\(reload)-\(showingLibrary)") {
            guard let server else { return }
            if !started {
                started = true
                if let initial { choose(initial,server); return }
            }
            guard showingLibrary else { return }
            await loadSongs(server)
        }
        .task(id:folderRevision) {
            guard let server,!songs.isEmpty else { localBacking = []; sharedLyrics = [:]; return }
            let saved = await KaraokeAI.records(server)
            guard !Task.isCancelled else { return }
            let keys = Set(saved.map(KaraokeAI.key))
            localBacking = Set(songs.filter { keys.contains(KaraokeAI.key($0)) }.map(\.id))
            let shared = await KaraokeFolder.shared.available(songs,server:server)
            guard !Task.isCancelled else {return}
            localBacking.formUnion(shared)
            let words = await KaraokeFolder.shared.lyricStatuses(songs,server:server)
            guard !Task.isCancelled else {return}
            sharedLyrics = words
        }
        .onAppear {
            oldIdle = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            session.close()
            Task { await transcriber.release() }
            UIApplication.shared.isIdleTimerDisabled = oldIdle
        }
        .onReceive(NotificationCenter.default.publisher(for:.karaokeModelRemoved)) { _ in
            Task { await transcriber.release() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await transcriber.release() }
        }
        .onReceive(mic.$error.dropFirst()) { message in
            if panel == nil && !message.isEmpty { micIssue = message }
        }
        .onChange(of:panel == nil) { _,closed in
            if closed && showingLibrary {folderRevision += 1}
        }
        .onChange(of:scene) { _,state in
            if state == .active { folderRevision += 1 }
            if state == .background { session.pause(); mic.stop(); Task { await transcriber.release() } }
        }
        .onChange(of:player.playing) { _,playing in
            if playing { session.pause(); mic.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { event in
            if event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                session.pause(); mic.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { event in
            if event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                session.pause(); mic.stop()
            } else { mic.checkRoute() }
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.mediaServicesWereResetNotification)) { _ in
            session.pause(); mic.stop()
        }
    }

    private func choose(_ song:Record,_ server:Server) {
        if session.song == nil { songListQuery = query }
        panel = nil
        query = ""
        session.select(song,on:server,player:player)
    }

    private func icon(_ name:String,_ label:LocalizedStringKey,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Image(systemName:name).font(.system(size:18,weight:.semibold))
                .frame(width:44,height:44).contentShape(Rectangle())
        }.accessibilityLabel(Text(label)).buttonStyle(.plain)
    }

    private var modes:some View {
        HStack(spacing:3) {
            ForEach([false,true],id:\.self) { duet in
                Button { session.duet = duet } label: {
                    Label(duet ? "Duet" : "Solo",systemImage:duet ? "person.2.fill" : "person.fill")
                        .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal,12).frame(minHeight:38)
                        .foregroundStyle(duet == session.duet ? night : Color.white)
                        .background(duet == session.duet ? mint : Color.clear,in:Capsule())
                }.accessibilityAddTraits(duet == session.duet ? .isSelected : [])
            }
        }.padding(3).background(.white.opacity(0.09),in:Capsule()).buttonStyle(.plain).layoutPriority(1)
    }

    private var showingLibrary:Bool { session.song == nil || panel == .songs }

    private func lyricStatus(_ song:Record) -> KaraokeFiles.Availability {
        let local = availability[song.id] ?? .missing
        let saved = sharedLyrics[song.id] ?? .missing
        return saved == .missing ? local : saved
    }

    private func matches(_ song:Record) -> Bool {
        let status = lyricStatus(song)
        guard status != .missing else { return false }
        switch filter {
        case .all:break
        case .ready:guard status == .words && hasBacking(song) else {return false}
        case .favorites:guard session.collection.favorites.contains(song.id) else{return false}
        case .recent:guard session.collection.runs.contains(where:{$0.songID==song.id}) else{return false}
        case .queue:guard session.queue.contains(where:{$0.id==song.id}) else{return false}
        }
        return (!timedOnly || status.timedLyrics) && (!backingOnly || hasBacking(song)) &&
            (query.isEmpty || (song.label+" "+song.credit).localizedStandardContains(query))
    }

    private func loadSongs(_ server:Server) async {
        fetching = true
        failed = false
        let offline = Options.enabled("localPlayback")
        do {
            var found = offline ? Media.shared.offlineSongs(server) : try await server.allSongs()
            if offline { found += await KaraokeAI.records(server) }
            try Task.checkCancellation()
            var seen = Set<String>()
            songs = found.filter { seen.insert($0.id).inserted && !(Options.enabled("hideExplicit") && $0.explicitStatus == "explicit") }
                .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            let versions = Dictionary(grouping:songs) { [$0.label, $0.artist ?? ""] }
            alternateVersions = Set(versions.values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
            session.restoreQueue(songs,server)
            let saved = await KaraokeFiles.cachedStatuses(songs,server:server,offline:offline)
            try Task.checkCancellation()
            availability = saved
            folderRevision += 1
            if !offline && !server.isDemo {
                var pending = songs.filter { refreshAll || saved[$0.id] == nil }
                refreshAll = false
                var failures = 0
                while !pending.isEmpty {
                    try Task.checkCancellation()
                    // Prioritize searches, the current song and prepared tracks during the first scan.
                    let term = query
                    let current = player.track?.id
                    let priority = pending.lazy.filter { item in
                        term.isEmpty ? (item.id == current || hasBacking(item)) :
                            (item.label+" "+item.credit).localizedStandardContains(term)
                    }.prefix(3)
                    var batch = Array(priority)
                    if batch.count < 3 {
                        for item in pending.prefix(3) where !batch.contains(where:{ $0.id == item.id }) {
                            if batch.count < 3 { batch.append(item) }
                        }
                    }
                    let taking = Set(batch.map(\.id))
                    pending.removeAll { taking.contains($0.id) }
                    await withTaskGroup(of:(String,KaraokeFiles.Availability?).self) { group in
                        for item in batch {
                            group.addTask {
                                do {
                                    let lyrics = try await KaraokeFiles.onlineLyrics(item,server:server)
                                    return (item.id,KaraokeFiles.Availability(lyrics))
                                } catch { return (item.id,nil) }
                            }
                        }
                        for await (id,value) in group {
                            guard !Task.isCancelled else { continue }
                            if let value { availability[id] = value; failures = 0 }
                            else { failures += 1; failed = true }
                        }
                    }
                    if failures >= 6 { break }
                    if !pending.isEmpty { try await Task.sleep(for:.milliseconds(100)) }
                }
            }
        } catch { if !Task.isCancelled { failed = true } }
        if !Task.isCancelled { fetching = false }
    }

    private func filterButton(_ title:LocalizedStringKey,_ symbol:String,_ color:Color,_ enabled:Binding<Bool>) -> some View {
        Button { enabled.wrappedValue.toggle() } label: {
            Label(title,systemImage:symbol)
                .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal,12).frame(minHeight:34)
                .foregroundStyle(enabled.wrappedValue ? night : color)
                .background(enabled.wrappedValue ? color : color.opacity(0.12),in:Capsule())
                .frame(minHeight:44).contentShape(Rectangle())
        }.accessibilityAddTraits(enabled.wrappedValue ? .isSelected : [])
    }

    private var songFilters:some View {
        HStack(spacing:7) {
            filterButton("Timed lyrics","clock.fill",availableGreen,$timedOnly)
            filterButton("Backing track","mic.slash.fill",availableGreen,$backingOnly)
        }
    }

    private func badges(_ song:Record) -> some View {
        let timed = lyricStatus(song).timedLyrics
        let ready = hasBacking(song)
        return HStack(spacing:0) {
            icon(timed ? "clock.fill":"clock",timed ? "Redo word timing":"Generate word timing") {
                action=KaraokeAction(song:song,timing:true,ready:ready,timed:timed)
            }.foregroundStyle(lyricStatus(song) == .words ? availableGreen : timed ? Color.yellow : Color.white.opacity(0.55))
                .accessibilityValue(Text(song.label)).accessibilityIdentifier("SongTiming").accessibilityHint(lyricStatus(song) == .words ? "Word timing" : timed ? "Line timing" : "Generate word timing")
            icon(ready ? "mic.slash.fill":"mic.slash",ready ? "Backing track":"Remove vocals") {
                action=KaraokeAction(song:song,timing:false,ready:ready,timed:timed)
            }.foregroundStyle(ready ? availableGreen : Color.white.opacity(0.55))
                .accessibilityValue(Text(song.label)).accessibilityIdentifier("SongBacking")
        }
    }

    private func songStatus(_ song:Record) -> Text {
        let label = lyricStatus(song) == .words ? Text("Word timing") : lyricStatus(song).timedLyrics ? Text("Line timing") : Text("Plain lyrics")
        return hasBacking(song) ? label + Text(", ") + Text("Backing track") : label
    }

    private func filteredSongs()->[Record] {
        if filter == .queue {return session.queue.filter(matches)}
        if filter == .recent {
            let map=Dictionary(songs.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
            var seen=Set<String>()
            return session.collection.runs.compactMap{seen.insert($0.songID).inserted ? map[$0.songID] : nil}.filter(matches)
        }
        return songs.filter(matches)
    }
    private func library(_ server:Server,embedded:Bool) -> some View {
        let filtered = generating ? songs.filter { song in
            (!missingOnly || (lyricStatus(song) == .missing && (availability[song.id] != nil || Options.enabled("localPlayback")))) &&
            (query.isEmpty || (song.label+" "+song.credit).localizedStandardContains(query))
        } : filteredSongs()
        return VStack(spacing:6) {
            HStack(spacing:4) {
                icon(embedded ? "chevron.down" : "xmark", "Close") {
                    if embedded { panel = nil } else { dismiss() }
                }
                Text(generating ? "Generate lyrics" : "Karaoke")
                    .font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.75)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength:0)
                if generating {
                    Button("Done") { generating = false }
                        .font(.body.weight(.semibold)).foregroundStyle(mint)
                        .frame(minHeight:44).padding(.trailing,8)
                        .accessibilityIdentifier("KaraokeGenerate")
                } else if !server.isDemo {
                    icon("clock.arrow.circlepath","Score history"){history=true}
                        .disabled(session.collection.runs.isEmpty)
                        .opacity(session.collection.runs.isEmpty ? 0.5 : 1)
                    icon("checklist","Prepare playlist"){
                        let usingQueue = filter == .all && query.isEmpty && !timedOnly && !backingOnly
                        planner=KaraokePlan(songs:usingQueue ? session.queue : filtered,chooseList:true)
                    }.foregroundStyle(mint).accessibilityIdentifier("PrepareList")
                }
            }.padding(.horizontal,8).padding(.top,4)
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search library",text:$query).autocorrectionDisabled().submitLabel(.search)
                if !query.isEmpty { icon("xmark.circle.fill","Clear") { query="" } }
            }.padding(.leading,14).padding(.trailing,4).frame(minHeight:44)
                .background(.white.opacity(0.09),in:RoundedRectangle(cornerRadius:14)).padding(.horizontal,16)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    if generating {
                        Toggle("Missing lyrics only",isOn:$missingOnly).tint(mint)
                            .padding(.bottom,10).accessibilityIdentifier("OnlyMissingLyrics")
                        Text("Choose a song to create an editable draft. Nothing is generated until you confirm.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.bottom,10)
                    } else {
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment:.leading,spacing:4))
                            : AnyLayout(HStackLayout(spacing:8))
                        layout {
                            modes
                            if !typeSize.isAccessibilitySize { Spacer(minLength:0) }
                            if !server.isDemo {
                                Button { generating = true } label: {
                                    Label("Generate lyrics",systemImage:"text.badge.plus")
                                        .font(.subheadline.weight(.semibold))
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal:false,vertical:true)
                                        .foregroundStyle(mint).frame(minWidth:44,minHeight:44)
                                }.accessibilityIdentifier("KaraokeGenerate")
                            }
                        }.padding(.vertical,4)
                        HStack(spacing:8) {
                            Menu {
                                Picker("Filters",selection:$filter) {
                                    ForEach(SingingFilter.allCases,id:\.self) { mode in Text(mode.title).tag(mode) }
                                }
                            } label: {
                                Label(filter.title, systemImage:"line.3.horizontal.decrease.circle")
                                    .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                    .frame(minHeight:44)
                            }.foregroundStyle(mint).accessibilityIdentifier("SingingFilter")
                            Spacer(minLength:0)
                            if fetching {
                                ProgressView().controlSize(.small).frame(width:44,height:44).accessibilityLabel("Checking lyrics")
                            } else {
                                icon("arrow.clockwise","Refresh") { refreshAll = true; reload += 1 }
                            }
                        }
                        songFilters.padding(.bottom,4)
                    }
                    if !generating && query.isEmpty && filter == .all {
                        if !embedded {
                            if !player.radio,let song = player.track, player.server?.scope == server.scope, matches(song) {
                                heading("Now playing")
                                row(song,server)
                            }
                        }
                        if session.queue.contains(where:matches) {
                            heading("Party queue")
                            ForEach(session.queue.indices.filter { matches(session.queue[$0]) },id:\.self) { i in
                                let song = session.queue[i]
                                HStack(spacing:0) {
                                    Button {
                                        guard session.queue.indices.contains(i) else { return }
                                        choose(session.queue.remove(at:i),server)
                                    } label: { songLabel(song,server) }
                                    .accessibilityValue(songStatus(song))
                                    badges(song)
                                    icon("minus.circle","Remove") {
                                        if session.queue.indices.contains(i) { session.queue.remove(at:i) }
                                    }
                                }
                            }
                        }
                    }
                    if !generating {
                        if !server.isDemo && filter == .ready {
                            Text("A green clock means word timing. Yellow means line timing.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !generating && backingOnly && askRemoval && !server.isDemo && !embedded && filtered.isEmpty && !fetching && !failed && query.isEmpty {
                        Text("Existing backing tracks play immediately. New ones are created on this device only when you choose Remove vocals.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.top,8)
                    } else if fetching && filtered.isEmpty {
                        Text("Checking lyrics").foregroundStyle(.secondary).padding(.vertical,8)
                    } else if failed && !fetching {
                        Button { reload += 1 } label: { Label("Retry",systemImage:"arrow.clockwise") }.padding()
                    } else if filtered.isEmpty { Text("No songs found.").padding() }
                    ForEach(filtered) { song in
                        if generating {
                            Button {
                                action = KaraokeAction(song:song,timing:false,ready:hasBacking(song),
                                    timed:lyricStatus(song).timedLyrics, draft:true)
                            } label: {
                                HStack {
                                    songLabel(song,server)
                                    Image(systemName:"text.badge.plus").foregroundStyle(mint)
                                }
                            }.accessibilityIdentifier("DraftSong").accessibilityLabel(Text(song.label))
                        } else { row(song,server) }
                    }
                }.buttonStyle(.plain).padding(.horizontal,16).padding(.bottom,28)
            }.scrollDismissesKeyboard(.immediately)
        }
        .sheet(isPresented:$history){
            KaraokeHistory(collection:session.collection,songs:songs){choose($0,server)}
        }
        .sheet(item:$editing,onDismiss:{folderRevision+=1}) {song in
            KaraokeEditor(song:song,server:server,pause:pauseForTools,refresh:{reload+=1;folderRevision+=1;if session.song?.id == song.id {session.refreshLyrics(song,server)}})
        }
        .sheet(item:$planner,onDismiss:{folderRevision+=1;reload+=1}) {plan in
            KaraokePreparationView(plan:plan,server:server,transcriber:transcriber,pause:pauseForTools)
        }
        .sheet(item:$action,onDismiss:{folderRevision+=1}) { request in
            KaraokeActionView(request:request,server:server,transcriber:transcriber,pause:{
                if player.playing {player.toggle()}
                session.pause()
                mic.stop()
            },play:{
                choose(request.song,server)
            },refresh:{
                folderRevision+=1
                if request.draft { generating = false }
                if session.song?.id == request.song.id {
                    session.refreshLyrics(request.song,server)
                }
            }).preferredColorScheme(.dark).tint(mint)
        }
    }
    private func pauseForTools(){
        if player.playing {player.toggle()}
        session.pause()
        mic.stop()
    }
    private func heading(_ title:LocalizedStringKey) -> some View {
        Text(title).font(.headline).foregroundStyle(mint).padding(.top,10).padding(.bottom,5)
    }
    private func songLabel(_ song:Record,_ server:Server) -> some View {
        HStack(spacing:9) {
            CoverThumb(server:server,record:song,symbol:"music.note")
                .frame(width:42,height:42).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
                .overlay(alignment:.bottomTrailing){
                    if hasBacking(song) && lyricStatus(song) == .words {
                        Image(systemName:"star.fill").font(.caption).foregroundStyle(.yellow).padding(3).background(night,in:Circle()).accessibilityLabel("Karaoke ready")
                    }
                }
            VStack(alignment:.leading,spacing:3) {
                Text(song.label).font(.subheadline.weight(.semibold)).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                if !song.credit.isEmpty {
                    let multiple = alternateVersions.contains(song.id)
                    Text(multiple ? song.credit : (song.artist.flatMap { $0.isEmpty ? nil : $0 } ?? song.credit))
                        .font(.caption).foregroundStyle(.white.opacity(0.72)).lineLimit(multiple ? 2 : 1)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
            Spacer(minLength:4)
        }.padding(.vertical,8).frame(minHeight:62).contentShape(Rectangle()).multilineTextAlignment(.leading)
    }
    private func row(_ song:Record,_ server:Server) -> some View {
        let added = session.queue.contains { $0.id == song.id }
        return HStack(spacing:0) {
            Button {
                session.queue.removeAll { $0.id == song.id }
                choose(song,server)
            } label: { songLabel(song,server) }
                .accessibilityLabel(Text(song.label)).accessibilityValue(songStatus(song)).accessibilityHint("Play")
            badges(song)
            icon(added ? "checkmark.circle.fill" : "plus.circle",added ? "Remove from queue" : "Add to queue") {
                if added { session.queue.removeAll { $0.id == song.id } }
                else { session.queue.append(song) }
            }.foregroundStyle(added ? mint : Color.white.opacity(0.76))
                .accessibilityValue(Text(song.label))
            if !server.isDemo {
                Menu {
                    Button {planner=KaraokePlan(songs:[song])} label:{Label("Prepare for karaoke",systemImage:"checklist")}.accessibilityIdentifier("PrepareTrack")
                    Button {editing=song} label:{Label("Edit lyrics",systemImage:"pencil")}.accessibilityIdentifier("EditLyrics")
                    Button {session.favorite(song,server)} label:{
                        if session.collection.favorites.contains(song.id) {Label("Remove from favorites",systemImage:"heart.slash")}
                        else {Label("Add to favorites",systemImage:"heart")}
                    }.accessibilityIdentifier("KaraokeFavorite")
                }label:{Image(systemName:"ellipsis").frame(width:44,height:44).contentShape(Rectangle())}.accessibilityLabel("More options").accessibilityValue(Text(song.label)).accessibilityIdentifier("SongOptions")
            }
        }.overlay(alignment:.bottom) { Divider().overlay(.white.opacity(0.08)) }
    }

    private func stage(_ song:Record,_ server:Server) -> some View {
        GeometryReader { geo in
            let compact = geo.size.height < 500
            VStack(spacing:compact ? 2 : 10) {
                HStack(spacing:5) {
                    icon("xmark","Back") {
                        query = songListQuery
                        session.close()
                    }.accessibilityIdentifier("KaraokeBackToSongs")
                    VStack(spacing:2) {
                        Text(song.label).font(.headline).lineLimit(1)
                        if !compact { Text(song.artist ?? "").font(.caption).foregroundStyle(.white.opacity(0.72)).lineLimit(1) }
                    }.frame(maxWidth:.infinity)
                    icon("list.bullet","Party queue") { panel = .songs }
                        .overlay(alignment:.topTrailing) {
                            if session.queue.contains(where:matches) {
                                Text("\(session.queue.count)").font(.caption2.bold()).padding(4)
                                    .foregroundStyle(night).background(mint,in:Circle()).allowsHitTesting(false)
                            }
                        }
                }
                LiveVoiceBar(mic:mic,session:session)
                if session.loading {
                    ViewThatFits(in:.vertical) {
                        preparation(song,server,compact:compact).fixedSize(horizontal:false,vertical:true)
                        ScrollView { preparation(song,server,compact:compact) }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
                else if !session.error.isEmpty {
                    VStack(spacing:12) {
                        Text(LocalizedStringKey(session.error))
                        Button("Retry") { session.select(song,on:server,player:player,original:true) }.buttonStyle(.bordered)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if session.finished {
                    ScrollView {
                        VStack(spacing:14) {
                            Text("Song complete").font(.title.bold())
                            if let run=session.completed {KaraokeSummary(run:run,best:session.collection.best[KaraokeCollection.key(run)])}
                            HStack{
                                Button("Sing again"){session.select(song,on:server,player:player)}
                                Button("Choose a song"){panel = .songs}
                            }.buttonStyle(.bordered)
                            if !session.queue.isEmpty {Button("Play next"){session.next(player)}}
                        }.padding(.horizontal,24)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if session.lyricsLoading {
                    ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if session.lines.isEmpty {
                    ContentUnavailableView("No lyrics available.",systemImage:"quote.bubble")
                } else {
                    SingingText(session:session,size:compact ? min(27,textSize) : textSize)
                }
                if session.packWarning { Text("Couldn’t load prepared audio. Playing original.").font(.caption).foregroundStyle(rose) }
                if !compact,session.duet {
                    HStack(spacing:22) {
                        Label("Singer A",systemImage:"person.fill").foregroundStyle(mint)
                        Label("Singer B",systemImage:"person.fill").foregroundStyle(rose)
                    }.font(.caption.bold())
                }
                transport(compact:compact)
            }.padding(.horizontal,compact ? 12 : 18).padding(.vertical,compact ? 0 : 8)
        }
        .onReceive(Timer.publish(every:0.06,on:.main,in:.common).autoconnect()) { _ in session.tick() }
        .alert("Microphone",isPresented:Binding(get:{ !micIssue.isEmpty },set:{ if !$0 { micIssue = "" } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(LocalizedStringKey(micIssue)) }
    }

    private func preparation(_ song:Record,_ server:Server,compact:Bool) -> some View {
        VStack(spacing:compact ? 8 : 16) {
            switch session.preparation {
            case .ask:
                Group {
                    if downloads.states[.vocals] == nil {
                        ProgressView()
                    } else if downloads.states[.vocals] != .ready {
                        MissingKaraokeModel(assets:[.vocals])
                    } else {
                        Text("Remove vocals from this song?")
                            .font(.headline).multilineTextAlignment(.center)
                        VocalRemovalNotice()
                            .font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                        Button {
                            session.answerRemoval(true)
                        } label: {
                            Label("Remove vocals",systemImage:"mic.slash.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(night)
                        }.buttonStyle(.borderedProminent).tint(availableGreen).controlSize(.large)
                    }
                }.task { await downloads.check(.vocals) }
            case .model: ProgressView("Preparing AI model")
            case .source: ProgressView("Loading song")
            case .rendering(let value):
                ProgressView(value:value) {
                    Text("Removing vocals")
                } currentValueLabel: { Text(value,format:.percent.precision(.fractionLength(0))) }
                .frame(maxWidth:300)
            case nil: ProgressView()
            }
            Button("Play original") {
                if session.preparation == .ask { session.answerRemoval(false) }
                else { session.select(song,on:server,player:player,original:true) }
            }.buttonStyle(.bordered).controlSize(.large)
        }.padding(.horizontal).padding(.vertical,4).frame(maxWidth:.infinity)
    }

    private func transport(compact:Bool) -> some View {
        VStack(spacing:compact ? 0 : 6) {
            HStack {
                Text(clock(session.seconds))
                Slider(value:Binding(get:{session.seconds},set:session.seek),in:0...max(1,session.duration))
                    .accessibilityLabel("Playback position")
                Text(clock(session.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
            HStack {
                MicButton(mic:mic)
                Spacer()
                icon("arrow.counterclockwise","Restart") {
                    if player.playing { player.toggle() }
                    session.resetScore(); session.clearLoop(); session.seek(0); session.resume()
                }
                Spacer()
                Button {
                    if session.playing { session.pause() }
                    else {
                        if player.playing { player.toggle() }
                        session.resume()
                    }
                } label: {
                    Image(systemName:session.playing ? "pause.fill":"play.fill")
                        .font(.system(size:22,weight:.bold)).foregroundStyle(night)
                        .frame(width:compact ? 48:62,height:compact ? 48:62).background(mint,in:Circle())
                }.accessibilityLabel("Play or pause").accessibilityIdentifier("KaraokePlayback")
                Spacer()
                icon("forward.fill","Next") { session.next(player) }
                    .disabled(session.queue.isEmpty).opacity(session.queue.isEmpty ? 0.35 : 1)
                Spacer()
                icon("slider.horizontal.3","Karaoke settings") { panel = .controls }
            }
        }.disabled(session.loading || !session.error.isEmpty)
    }
    private func clock(_ t:Double) -> String {
        String(format:"%d:%02d",Int(t)/60,Int(t)%60)
    }

    private var controls:some View {
        NavigationStack {
            Form {
                Section {
                    modes.frame(maxWidth:.infinity)
                    if session.duet { Text("Hold a lyric line to assign it to A, B or both. Unassigned lines alternate.").font(.footnote) }
                }
                if session.song != nil {
                    Section { MicControls(mic:mic,session:session) } header: { Text("Sound") }
                    Section {
                        if session.hasStems {
                            HStack {
                                Label("Original vocals",systemImage:"waveform")
                                Spacer()
                                Text(Double(session.originalVolume),format:.percent.precision(.fractionLength(0))).monospacedDigit()
                            }
                            Slider(value:$session.originalVolume,in:0...1)
                                .accessibilityLabel("Original vocals")
                        } else {
                            Label("Center reduction",systemImage:"waveform")
                            Slider(value:$session.reduction,in:0...1).disabled(!session.stereo)
                                .accessibilityLabel("Vocal reduction")
                            Text(session.stereo ? "Reduces centered sounds, including some instruments." : "Stereo audio or prepared tracks required.").font(.footnote)
                        }
                        HStack {
                            Text("Speed")
                            Slider(value:$session.speed,in:0.6...1.2,step:0.05).accessibilityLabel("Speed")
                            Text("\(Int((session.speed*100).rounded()))%").monospacedDigit()
                        }
                        Stepper("Timing: \(Int(session.timing)) ms",value:Binding(get:{session.timing},set:session.adjustTiming),in:-5000...5000,step:100)
                        Button { session.markLoop() } label: {
                            HStack {
                                Label(session.loopStart == nil ? "Set loop start" : session.loopEnd == nil ? "Set loop end" : "Clear loop",systemImage:"repeat")
                                Spacer()
                                if let a = session.loopStart { Text(clock(a)) }
                                if let b = session.loopEnd { Text(clock(b)) }
                            }
                        }.disabled(session.loopStart != nil && session.loopEnd == nil && session.seconds < (session.loopStart ?? 0)+1)
                        if session.loopStart != nil && session.loopEnd == nil { Button("Clear loop") { session.clearLoop() } }
                    } header: { Text("Practice") }
                }
            }
            .navigationTitle("Karaoke settings").navigationBarTitleDisplayMode(.inline)
            .podDone { panel = nil }
        }
    }
}

private struct SingingText:View {
    @ObservedObject var session:KaraokeSession
    let size:Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func color(_ i:Int) -> Color {
        guard session.duet else { return mint }
        switch session.part(i) {
        case .a: return mint
        case .b: return rose
        case .both: return .white
        }
    }

    private func words(_ line:SingingLine, index:Int, active:Bool) -> Text {
        let normal = Color.white.opacity(active ? 0.94 : session.timed ? 0.53 : 0.92)
        guard active, !line.cues.isEmpty else {
            return Text(line.text).foregroundColor(active ? color(index) : normal)
        }
        guard let r = line.highlight(at:session.lyricTime) else { return Text(line.text).foregroundColor(normal) }
        var text = AttributedString(line.text)
        if let range = Range(r,in:text) {
            text[range].foregroundColor = night
            text[range].backgroundColor = color(index)
        }
        return Text(text).foregroundColor(normal)
    }

    var body: some View {
        let active = session.current
        GeometryReader { geo in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:22) {
                        ForEach(session.lines.indices,id:\.self) { i in
                            let line = session.lines[i]
                            let selected = active == i
                            HStack(alignment:.firstTextBaseline,spacing:12) {
                                if session.duet {
                                    Text(session.part(i).rawValue).font(.caption.bold()).foregroundStyle(color(i))
                                        .frame(width:34,height:25).background(color(i).opacity(0.14),in:Capsule())
                                }
                                words(line,index:i,active:selected)
                                    .font(.system(size:size,weight:selected ? .heavy:.bold,design:.rounded))
                                    .fixedSize(horizontal:false,vertical:true)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,6)
                            .contentShape(Rectangle()).id(i)
                            .onTapGesture { if session.timed { session.jumpToLine(i) } }
                            .contextMenu {
                                if session.duet {
                                    ForEach(Singer.allCases,id:\.self) { singer in
                                        Button(singer.rawValue) { session.assignments[i] = singer; session.resetScore() }
                                    }
                                }
                            }.accessibilityElement(children:.combine)
                        }
                    }.padding(.vertical,session.timed ? max(12,geo.size.height*0.39) : 22)
                }
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.black,location:0.1),
                    .init(color:.black,location:0.9),.init(color:.clear,location:1)],startPoint:.top,endPoint:.bottom))
                .onChange(of:active,initial:true) { old,now in
                    guard !session.lines.isEmpty else { return }
                    withAnimation(reduceMotion || old == nil ? nil : .easeInOut(duration:0.25)) {
                        reader.scrollTo(now ?? 0,anchor:.center)
                    }
                }
                .overlay(alignment:.topTrailing) {
                    if let beat = session.countdown {
                        Text("\(beat)").font(.title2.bold().monospacedDigit()).foregroundStyle(night)
                            .frame(width:44,height:44).background(mint,in:Circle())
                    }
                }
            }
        }
        .id(session.song?.id)
    }
}

private struct MicButton:View {
    @ObservedObject var mic:KaraokeMic
    var body:some View {
        Button {
            if mic.running || mic.requesting { mic.stop() }
            else { Task { await mic.start() } }
        } label: {
            Image(systemName:mic.running ? "mic.fill":"mic.slash")
                .font(.title3).foregroundStyle(mic.running ? night : Color.white)
                .frame(width:44,height:44).background(mic.running ? mint : .white.opacity(0.1),in:Circle())
        }.accessibilityLabel("Microphone").accessibilityValue(mic.running ? Text("On") : Text("Off"))
    }
}

private struct VocalStatus:View {
    @ObservedObject var mic:KaraokeMic
    @ObservedObject var session:KaraokeSession
    var body:some View {
        if mic.running {
            HStack(spacing:16) {
                ForEach(mic.readings.indices,id:\.self) { i in
                    let input = mic.readings[i]
                    HStack(spacing:8) {
                        if mic.split { Text(i == 0 ? "A" : "B").bold() }
                        ProgressView(value:input.level).tint(i == 0 ? mint : rose)
                        Text(input.note).monospacedDigit()
                        if let value = session.score.percent(i) { Text("\(value)%").bold() }
                    }.font(.caption)
                }
            }.frame(minHeight:20)
        }
    }
}

private struct LiveVoiceBar:View {
    @ObservedObject var mic:KaraokeMic
    @ObservedObject var session:KaraokeSession
    var body:some View {
        if mic.running {
            VStack(spacing:4) {
                HStack(spacing:12) {
                    Button { mic.setMonitoring(!mic.monitoring) } label: {
                        Label(mic.monitoring ? "Mute voice" : "Hear my voice",
                              systemImage:mic.monitoring ? "speaker.wave.2.fill" : "speaker.slash")
                            .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                            .padding(.horizontal,10).frame(height:32)
                            .foregroundStyle(mic.monitoring ? night : mint)
                            .background(mic.monitoring ? mint : .white.opacity(0.1),in:Capsule())
                            .frame(minHeight:44).contentShape(Rectangle())
                    }
                    VocalStatus(mic:mic,session:session).frame(maxWidth:.infinity)
                }
                if mic.feedbackMuted { Text("Possible feedback. Voice muted.").font(.caption).foregroundStyle(rose) }
            }
        }
    }
}

private struct MicControls:View {
    @ObservedObject var mic:KaraokeMic
    @ObservedObject var session:KaraokeSession
    private func level(_ title:LocalizedStringKey,_ symbol:String,_ value:Binding<Float>) -> some View {
        HStack(spacing:10) {
            Image(systemName:symbol).frame(width:22).foregroundStyle(mint).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:0) {
                HStack {
                    Text(title).font(.subheadline)
                    Spacer()
                    Text(value.wrappedValue,format:.percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.accessibilityHidden(true)
                Slider(value:value,in:0...1,step:0.01).accessibilityLabel(Text(title))
            }
        }
    }
    var body:some View {
        Toggle("Microphone",isOn:Binding(get:{ mic.running },set:{ value in
            if value { Task { await mic.start() } } else { mic.stop() }
        })).disabled(mic.requesting)
        Toggle("Hear my voice",isOn:Binding(get:{ mic.monitoring },set:{ value in
            if value && !mic.running { Task { await mic.start(hearVoice:true) } }
            else { mic.setMonitoring(value) }
        })).disabled(mic.requesting)
        if mic.feedbackMuted { Text("Possible feedback. Voice muted.").foregroundStyle(rose) }
        level("Music volume","music.note", $session.musicVolume)
        level("Voice volume","mic.fill", $mic.voiceVolume)
        level("Reverb","waveform", $mic.reverb)
        if mic.running {
            VocalStatus(mic:mic,session:session)
            if mic.speaker { level("Speaker boost","speaker.wave.3", $session.speakerBoost) }
            Text("\(mic.outputName) · \(mic.bufferMS) ms I/O buffer").font(.caption).foregroundStyle(.secondary)
            if session.duet && mic.stereoUSB {
                Toggle("Two separate USB microphones",isOn:Binding(get:{mic.split},set:{ value in
                    Task { await mic.start(split:value) }
                }))
            }
            if mic.echoCancelled { Text("Echo cancellation active").font(.footnote) }
        }
        Text("Start with low volume. Mute your voice if you hear a whistle. Audio stays on this device.").font(.footnote)
        if !session.canScore { Text("Scoring needs a prepared vocal guide.").font(.footnote) }
        else if session.duet && !mic.split { Text("Shared mic gives one score. Separate scores require two USB mic channels.").font(.footnote) }
        if !mic.error.isEmpty { Text(LocalizedStringKey(mic.error)).foregroundStyle(rose) }
    }
}

struct VocalRemovalNotice:View {
    var body:some View {
        Text("Vocal removal uses UVR-MDX-Net Inst HQ 3, a small AI model (about 32 MB) that runs on your iPhone. Older iPhones may take longer.")
            .accessibilityIdentifier("VocalRemovalNotice")
    }
}
