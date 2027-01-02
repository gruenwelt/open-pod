import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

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
    @StateObject private var session = KaraokeSession()
    @State private var panel:KaraokePanel?
    @State private var started = false
    @State private var oldIdle = false
    @State private var songs:[Record] = []
    @State private var availability:[String:KaraokeFiles.Availability] = [:]
    @State private var backing = Set<String>()
    @State private var localBacking = Set<String>()
    @AppStorage("karaokeAI") private var askRemoval = true
    private func hasBacking(_ song:Record) -> Bool {
        backing.contains(song.id) || localBacking.contains(song.id)
    }
    @State private var timedOnly = false
    @State private var backingOnly = false
    @State private var folderRevision = 0
    @State private var refreshAll = false
    @State private var folderFailed = false
    @State private var fetching = false
    @State private var failed = false
    @State private var reload = 0
    @State private var query = ""
    @State private var selectingFolder = false
    @State private var linked = false
    @State private var micIssue = ""
    @State private var importIssue = false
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
                    case .controls: controls(server)
                    }
                }.preferredColorScheme(.dark).tint(mint)
            }
        }
        .task(id:"\(server?.scope ?? "")-\(reload)-\(showingLibrary)") {
            guard let server else { return }
            if !started {
                started = true
                linked = UserDefaults.standard.data(forKey:KaraokeFiles.folderKey(server)) != nil
                if let initial { choose(initial,server); return }
            }
            guard showingLibrary else { return }
            await loadSongs(server)
        }
        .task(id:folderRevision) {
            guard let server,!songs.isEmpty else { backing = []; localBacking = []; return }
            let saved = await KaraokeAI.records(server)
            guard !Task.isCancelled else { return }
            let keys = Set(saved.map(KaraokeAI.key))
            localBacking = Set(songs.filter { keys.contains(KaraokeAI.key($0)) }.map(\.id))
            guard linked else { backing = []; return }
            do {
                let found = try await KaraokeFiles.preparedIDs(songs,server:server)
                try Task.checkCancellation()
                backing = found
                folderFailed = false
            } catch {
                if !Task.isCancelled { backing = []; folderFailed = true }
            }
        }
        .onAppear {
            oldIdle = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            session.close()
            UIApplication.shared.isIdleTimerDisabled = oldIdle
        }
        .onReceive(mic.$error.dropFirst()) { message in
            if panel == nil && !message.isEmpty { micIssue = message }
        }
        .onChange(of:scene) { _,state in
            if state == .active { folderRevision += 1 }
            if state == .background { session.pause(); mic.stop() }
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
                        .padding(.horizontal,12).frame(height:38)
                        .foregroundStyle(duet == session.duet ? night : Color.white)
                        .background(duet == session.duet ? mint : Color.clear,in:Capsule())
                }.accessibilityAddTraits(duet == session.duet ? .isSelected : [])
            }
        }.padding(3).background(.white.opacity(0.09),in:Capsule()).buttonStyle(.plain)
    }

    private var showingLibrary:Bool { session.song == nil || panel == .songs }

    private func matches(_ song:Record) -> Bool {
        guard let status = availability[song.id], status != .missing else { return false }
        return (!timedOnly || status == .timed) && (!backingOnly || hasBacking(song)) &&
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
                .font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal,10).frame(height:34)
                .foregroundStyle(enabled.wrappedValue ? night : color)
                .background(enabled.wrappedValue ? color : color.opacity(0.12),in:Capsule())
                .frame(minHeight:44).contentShape(Rectangle())
        }.accessibilityAddTraits(enabled.wrappedValue ? .isSelected : [])
    }

    private var songFilters:some View {
        HStack(spacing:7) {
            filterButton("Timed lyrics","clock.fill",availableGreen,$timedOnly)
            filterButton("Backing track","mic.slash.fill",availableGreen,$backingOnly)
            Spacer(minLength:0)
            if fetching {
                ProgressView().controlSize(.small).frame(width:44,height:44).accessibilityLabel("Checking lyrics")
            } else {
                icon("arrow.clockwise","Refresh") { refreshAll = true; reload += 1 }
            }
        }
    }

    private func badges(_ song:Record) -> some View {
        let timed = availability[song.id] == .timed
        let ready = hasBacking(song)
        return HStack(spacing:9) {
            Image(systemName:timed ? "clock.fill" : "clock")
                .foregroundStyle(timed ? availableGreen : Color.white.opacity(0.28))
            Image(systemName:ready ? "mic.slash.fill" : "mic.slash")
                .foregroundStyle(ready ? availableGreen : Color.white.opacity(0.28))
        }.font(.system(size:15,weight:.medium)).accessibilityHidden(true)
    }

    private func songStatus(_ song:Record) -> Text {
        let label = availability[song.id] == .timed ? Text("Timed lyrics") : Text("Plain lyrics")
        return hasBacking(song) ? label + Text(", ") + Text("Backing track") : label
    }

    private func library(_ server:Server,embedded:Bool) -> some View {
        let filtered = songs.filter(matches)
        return VStack(spacing:12) {
            HStack {
                icon(embedded ? "chevron.down" : "xmark", "Done") {
                    if embedded { panel = nil } else { dismiss() }
                }
                Spacer()
                modes
                Spacer()
                if embedded {
                    Color.clear.frame(width:44,height:44)
                } else {
                    icon("slider.horizontal.3","Karaoke settings") { panel = .controls }
                }
            }.padding(.horizontal,8).padding(.top,8)
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search library",text:$query).autocorrectionDisabled()
                if !query.isEmpty { icon("xmark.circle.fill","Clear") { query="" } }
            }.padding(.horizontal,14).frame(height:46)
                .background(.white.opacity(0.09),in:RoundedRectangle(cornerRadius:15)).padding(.horizontal,18)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    if query.isEmpty {
                        if !embedded {
                            HStack {
                                VStack(alignment:.leading,spacing:5) {
                                    Text("Karaoke").font(.system(size:36,weight:.bold,design:.rounded))
                                    Text("Choose a song").font(.subheadline).foregroundStyle(.white.opacity(0.74))
                                }
                                Spacer()
                                HStack(spacing:4) {
                                    ForEach(Array([14,26,44,32,63,41,21,35,52,29,17].enumerated()),id:\.offset) { i,h in
                                        Capsule().fill(i < 6 ? mint : rose).frame(width:5,height:CGFloat(h))
                                    }
                                }.accessibilityHidden(true)
                            }.padding(.horizontal,18).frame(height:106)
                            .background(LinearGradient(colors:[.indigo.opacity(0.55),.purple.opacity(0.25)],startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:22))
                            .padding(.bottom,14)
                            if !player.radio,let song = player.track, player.server?.scope == server.scope, matches(song) {
                                heading("Now playing")
                                row(song,server)
                            }
                        }
                        if session.queue.contains(where:matches) {
                            heading("Party queue")
                            ForEach(session.queue.indices.filter { matches(session.queue[$0]) },id:\.self) { i in
                                let song = session.queue[i]
                                HStack {
                                    Button {
                                        guard session.queue.indices.contains(i) else { return }
                                        choose(session.queue.remove(at:i),server)
                                    } label: { songLabel(song,server) }
                                    .accessibilityValue(songStatus(song))
                                    icon("minus.circle","Remove") {
                                        if session.queue.indices.contains(i) { session.queue.remove(at:i) }
                                    }
                                }
                            }
                        }
                        heading("Songs")
                    }
                    songFilters
                    if folderFailed { Text("Unable to open folder.").font(.caption).foregroundStyle(rose) }
                    if backingOnly && !linked && !embedded && filtered.isEmpty && !fetching && query.isEmpty {
                        if askRemoval && !server.isDemo {
                            Text("Existing backing tracks play immediately. New ones are created on this device only when you choose Remove vocals.")
                                .font(.footnote).foregroundStyle(.secondary).padding(.top,8)
                        }
                        Button { panel = .controls } label: {
                            Label("Choose prepared folder",systemImage:"folder").foregroundStyle(rose)
                        }.frame(minHeight:44)
                    } else if fetching && filtered.isEmpty {
                        Text("Checking lyrics").foregroundStyle(.secondary).padding(.vertical,8)
                    } else if failed && !fetching {
                        Button { reload += 1 } label: { Label("Retry",systemImage:"arrow.clockwise") }.padding()
                    } else if filtered.isEmpty { Text("No songs found.").padding() }
                    ForEach(filtered) { song in row(song,server) }
                }.buttonStyle(.plain).padding(.horizontal,20).padding(.bottom,28)
            }.scrollDismissesKeyboard(.immediately)
        }
    }
    private func heading(_ title:LocalizedStringKey) -> some View {
        Text(title).font(.headline).foregroundStyle(mint).padding(.top,10).padding(.bottom,5)
    }
    private func songLabel(_ song:Record,_ server:Server) -> some View {
        HStack(spacing:12) {
            CoverThumb(server:server,record:song,symbol:"music.note")
                .frame(width:42,height:42).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
            VStack(alignment:.leading,spacing:3) {
                Text(song.label).font(.body.weight(.medium)).lineLimit(1)
                if !song.credit.isEmpty { Text(song.credit).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1) }
            }
            Spacer(minLength:4)
            badges(song)
        }.frame(minHeight:60).contentShape(Rectangle())
    }
    private func row(_ song:Record,_ server:Server) -> some View {
        let added = session.queue.contains { $0.id == song.id }
        return HStack {
            Button {
                session.queue.removeAll { $0.id == song.id }
                choose(song,server)
            } label: { songLabel(song,server) }
                .accessibilityLabel(Text(song.label)).accessibilityValue(songStatus(song)).accessibilityHint("Play")
            icon(added ? "checkmark.circle.fill" : "plus.circle",added ? "Remove from queue" : "Add to queue") {
                if added { session.queue.removeAll { $0.id == song.id } }
                else { session.queue.append(song) }
            }.foregroundStyle(added ? mint : Color.white.opacity(0.76))
                .accessibilityValue(Text(song.label))
        }.overlay(alignment:.bottom) { Divider().overlay(.white.opacity(0.08)) }
    }

    private func stage(_ song:Record,_ server:Server) -> some View {
        GeometryReader { geo in
            let compact = geo.size.height < 500
            VStack(spacing:compact ? 2 : 10) {
                HStack(spacing:5) {
                    icon("xmark","End karaoke") { dismiss() }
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
                    VStack(spacing:16) {
                        switch session.preparation {
                        case .ask:
                            Text("Remove vocals from this song?")
                                .font(.headline).multilineTextAlignment(.center)
                            Button {
                                session.answerRemoval(true)
                            } label: {
                                Label("Remove vocals",systemImage:"mic.slash.fill")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(night)
                            }.buttonStyle(.borderedProminent).tint(availableGreen).controlSize(.large)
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
                    }.padding(.horizontal).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
                else if !session.error.isEmpty {
                    VStack(spacing:12) {
                        Text(LocalizedStringKey(session.error))
                        Button("Retry") { session.select(song,on:server,player:player,original:true) }.buttonStyle(.bordered)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if session.finished {
                    VStack(spacing:14) {
                        Image(systemName:"music.mic").font(.largeTitle).foregroundStyle(mint)
                        Text("Song complete").font(.title.bold())
                        Text(session.result).font(.title2.monospacedDigit())
                        Button("Choose a song") { panel = .songs }.buttonStyle(.bordered)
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

    private func controls(_ server:Server) -> some View {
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
                        Stepper("Timing: \(Int(session.timing)) ms",value:$session.timing,in:-5000...5000,step:100)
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
                if !server.isDemo { KaraokeRemovalSettings() }
                Section {
                    Stepper("Text size: \(Int(textSize))",value:$textSize,in:20...48,step:2)
                    Button { selectingFolder = true } label: { Label("Choose prepared folder",systemImage:"folder") }
                    if linked {
                        Button("Disconnect folder",role:.destructive) {
                            UserDefaults.standard.removeObject(forKey:KaraokeFiles.folderKey(server))
                            linked = false
                            backingOnly = false
                            backing = []
                            folderFailed = false
                            folderRevision += 1
                        }
                    }
                    if importIssue { Text("Unable to open folder.").foregroundStyle(rose) }
                } footer: {
                    Text("Optional. Select the Companion output in Files. Changes apply when you start a song.")
                }
                KaraokeLyricsPlugin()
            }
            .navigationTitle("Karaoke settings").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("Done") { panel = nil }.buttonStyle(.borderedProminent)
                }
            }
            .keepNavigationBarVisible()
            .fileImporter(isPresented:$selectingFolder,allowedContentTypes:[.folder]) { result in
                do {
                    try KaraokeFiles.link(try result.get(),server:server)
                    linked = true
                    backing = []
                    folderRevision += 1
                    importIssue = false
                } catch { importIssue = true }
            }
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

struct KaraokeRemovalSettings:View {
    @AppStorage("karaokeAI") private var askRemoval = true
    var body:some View {
        Section {
            Toggle("Ask to remove vocals",isOn:$askRemoval)
        } footer: {
            Text("Existing backing tracks play immediately. New ones are created on this device only when you choose Remove vocals.")
        }
    }
}

struct KaraokeLyricsPlugin:View {
    var body:some View {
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
    }
}
