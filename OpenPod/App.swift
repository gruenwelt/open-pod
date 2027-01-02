import SwiftUI
import UIKit
import CoreHaptics
import Intents

@MainActor final class WheelFeedback: ObservableObject {
    private var tickGenerator: UIImpactFeedbackGenerator?
    private var pressGenerator: UIImpactFeedbackGenerator?
    private var edgeGenerator: UIImpactFeedbackGenerator?

    func attach(to view: UIView) {
        if #available(iOS 17.5, *) {
            tickGenerator = UIImpactFeedbackGenerator(style: .rigid, view: view)
            pressGenerator = UIImpactFeedbackGenerator(style: .heavy, view: view)
            edgeGenerator = UIImpactFeedbackGenerator(style: .medium, view: view)
        } else {
            tickGenerator = UIImpactFeedbackGenerator(style: .rigid)
            pressGenerator = UIImpactFeedbackGenerator(style: .heavy)
            edgeGenerator = UIImpactFeedbackGenerator(style: .medium)
        }
        prepare()
    }

    func prepare() {
        tickGenerator?.prepare()
        pressGenerator?.prepare()
        edgeGenerator?.prepare()
    }

    func tick() {
        if Options.strength > 0 { tickGenerator?.impactOccurred(intensity: 0.85 * Options.strength) }
        tickGenerator?.prepare()
    }

    func press() {
        if Options.strength > 0 { pressGenerator?.impactOccurred(intensity: Options.strength) }
        pressGenerator?.prepare()
    }

    /// Double tap that tells the user the list has reached its end and keeps turning.
    func edge() {
        guard Options.strength > 0 else { return }
        let intensity = 0.9 * Options.strength
        edgeGenerator?.impactOccurred(intensity: intensity)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.edgeGenerator?.impactOccurred(intensity: intensity)
            self?.edgeGenerator?.prepare()
        }
    }
}

private struct FeedbackSurface: UIViewRepresentable {
    let feedback: WheelFeedback
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        feedback.attach(to: view)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

typealias ViewState<Value> = SwiftUI.State<Value>
import AVFoundation
import Combine

final class DownloadLifecycle:NSObject,UIApplicationDelegate {
    func application(_ application:UIApplication,handlerFor intent:INIntent) -> Any? {
        intent is INPlayMediaIntent ? PodMediaHandler() : nil
    }
    func application(_ application:UIApplication,handleEventsForBackgroundURLSession identifier:String,completionHandler:@escaping ()->Void) {
        Transfers.shared.completion = completionHandler
        _ = Transfers.shared.session
    }
}

@main struct OpenPodApp: App {
    @UIApplicationDelegateAdaptor(DownloadLifecycle.self) var lifecycle
    init() { Transfers.shared.restore() }
    @StateObject private var player = Player.shared
    var body: some Scene { WindowGroup { Deck(player:player) } }
}

@MainActor final class Player: ObservableObject {
    static let shared = Player()
    var librarySource:Server?
    private(set) var audio = AVQueuePlayer()
    private var primed:AVQueuePlayer?
    private var outgoing:AVQueuePlayer?
    private var ramp:Task<Void,Never>?
    private var fadeLevel:Float = 1
    func applySpeed() {
        let speed:Float = radio ? 1 : SoundControl.speed
        audio.defaultRate = speed
        if playing && audio.rate > 0 { audio.rate = speed }
        updateLockScreen()
    }
    private func endFade() {
        ramp?.cancel()
        ramp = nil
        outgoing?.pause()
        outgoing = nil
        fadeLevel = 1
        adjustGain()
    }
    private func transitionIfReady(_ t:Double) {
        let length = Double(Options.number("fadeTime",0))
        guard length > 0, !radio,!repeatOne,playing, audio.rate > 0, duration > length*2,
              duration-t <= length,duration-t > 0.1,let next = primed,
              next.currentItem?.status == .readyToPlay,let item = next.currentItem,
              queue.indices.contains(index+1) else { return }
        PlaybackEvents.shared.add("Crossfade started")
        let interval = (duration-t)/Double(audio.rate)
        endFade()
        let old = audio
        let gain = old.volume
        if let observer { old.removeTimeObserver(observer); self.observer = nil }
        transition = nil; end = nil; status = nil
        outgoing = old
        primed = nil
        audio = next
        index += 1
        fadeLevel = 0
        activate(item)
        next.play()
        didSelectItem.send()
        ramp = Task { [weak self] in
            for n in 1...40 {
                do { try await Task.sleep(for:.seconds(interval/40)) } catch { return }
                guard let self,!Task.isCancelled,self.outgoing === old else { return }
                self.fadeLevel = Float(n)/40
                old.volume = gain*(1-self.fadeLevel)
                self.adjustGain()
            }
            self?.endFade()
        }
    }
    // One event per selection, including replays, independent of title or artwork edits.
    let didSelectItem = PassthroughSubject<Void, Never>()
    private var interruptions: AnyCancellable?
    private var resumeAfterInterruption = false

    init() {
        audio.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        interruptions = NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)
            .receive(on:DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self,
                      let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue:raw) else { return }
                if type == .began {
                    resumeAfterInterruption = playing
                    if playing { audio.pause(); playing = false; checkpoint() }
                } else if type == .ended {
                    let flags = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let resume = resumeAfterInterruption
                    resumeAfterInterruption = false
                    if resume && !playing && AVAudioSession.InterruptionOptions(rawValue:flags).contains(.shouldResume) {
                        toggle()
                    }
                }
            }
    }

    func activateSession() throws {
        resumeAfterInterruption = false
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback { try session.setCategory(.playback) }
        try session.setActive(true)
    }

    private lazy var lockControls = LockControls(player:self)
    func updateLockScreen() { lockControls.update(self) }
    @Published var repeatOne = false
    @Published var sleepUntil:Date?
    @Published var radio = false
    @Published var radioNowPlaying: String? { didSet { if radio { updateLockScreen() } } }
    private var radioMetadataTask: Task<Void,Never>?
    @Published var outputVolume:Float = 1 { didSet { adjustGain() } }
    var sleeper:Task<Void,Never>?
    var observer:Any?
    var listened = 0.0
    var lastTick = 0.0
    var submitted = false
    var lastSaved = -1
    private var upload:Task<Void,Never>?
    private var lastUpload = Date.distantPast
    @Published var syncStatus = ""
    func stopUpload() {
        upload?.cancel()
        upload = nil
        lastUpload = .distantPast
        syncStatus = ""
    }
    func checkpoint() {
        guard !finished,recordedStart,!radio,let song = track,let server,!server.isDemo,seconds.isFinite else { return }
        let mark = ResumePoint(song:song,seconds:seconds)
        if let data = try? JSONEncoder().encode(mark) { Options.store.set(data,forKey:"resume."+server.scope) }
        guard Options.enabled("queueSync."+server.scope), !Options.enabled("localPlayback"),
              upload == nil, !queue.isEmpty, Date().timeIntervalSince(lastUpload) >= 30 || audio.rate == 0 else { return }
        let ids = queue.map(\.id)
        let selected = index, elapsed = seconds
        lastUpload = Date()
        upload = Task {
            do {
                try Task.checkCancellation()
                try await server.saveQueue(ids,selected,elapsed)
                guard !Task.isCancelled else { return }
                syncStatus = "Saved at " + Date().formatted(date:.omitted,time:.standard)
            } catch {
                guard !Task.isCancelled else { return }
                syncStatus = "Save failed. Will retry during playback."
            }
            upload = nil
        }
    }
    var pendingSeek = 0.0
    private var scrubTask: Task<Void,Never>?
    var upcoming:AVPlayerItem?
    var generation = UUID()
    func sleep(_ minutes:Int) {
        sleeper?.cancel()
        sleepUntil = minutes > 0 ? Date().addingTimeInterval(Double(minutes*60)) : nil
        guard minutes > 0 else { return }
        sleeper = Task {
            do { try await Task.sleep(for:.seconds(minutes*60)) } catch { return }
            resumeAfterInterruption = false; audio.pause(); playing = false; sleepUntil = nil
        }
    }
    func adjustGain() {
        let factor = Options.enabled("normalize") ? pow(10.0,((Options.enabled("albumGain") ? track?.replayGain?.albumGain : nil) ?? track?.replayGain?.trackGain ?? 0)/20) : 1
        audio.volume = fadeLevel * min(1,outputVolume * Float(factor))
    }
    private var loadingItem: Task<Void,Never>?
    private var preparingNext: Task<Void,Never>?
    private var finished = false
    private var warming:Task<Void,Never>?
    func prepareNext() {
        primed = nil
        warming?.cancel()
        if let server, !server.isDemo, !radio, Options.enabled("cacheAudio"), Media.shared.wifi,
           !Options.enabled("localPlayback") {
            let count = Options.number("ahead",2)
            let pending = Array(queue.dropFirst(index).prefix(count+1)) + Array(queue.prefix(index).suffix(Options.number("behind",0)).reversed())
            warming = Task {
                try? await Task.sleep(for:.seconds(2))
                for song in pending {
                    guard !Task.isCancelled,Media.shared.wifi,Options.enabled("cacheAudio") else {return}
                    guard !Options.enabled("localPlayback"),!Media.shared.saved(server,song) else { continue }
                    if Options.enabled("keepCache") && !Options.enabled("waitForCache") { try? Transfers.shared.enqueue(server,song,wifiOnly:true) }
                    else { try? await Media.shared.save(server,song,cache:true) }
                }
            }
        }
        preparingNext?.cancel()
        if let upcoming, audio.currentItem !== upcoming { audio.remove(upcoming) }
        upcoming = nil
        guard (Options.enabled("gapless") || Options.number("fadeTime",0)>0), !radio, !repeatOne, let server,queue.indices.contains(index+1),let current = audio.currentItem else { return }
        let song = queue[index+1]
        preparingNext = Task { [weak self] in
            guard let item = try? await Media.shared.playbackItem(server,song),
                  !Task.isCancelled, let self, self.audio.currentItem === current,
                  self.audio.canInsert(item,after:current) else { return }
            await SoundControl.apply(item)
            guard !Task.isCancelled,self.audio.currentItem === current else { return }
            if Options.number("fadeTime",0)>0 {
                let next = AVQueuePlayer(items:[item])
                next.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
                next.volume = 0
                self.primed = next
                return
            }
            self.upcoming = item
            self.audio.insert(item,after:current)
        }
    }
    func syncTime() {
        guard !finished, let item = audio.currentItem, item !== upcoming else { return }
        let t = item.currentTime().seconds
        if t.isFinite && t != seconds { seconds = t }
    }
    func progress(_ t:Double) {
        guard !finished, t.isFinite, !radio,let server,let song = track else { return }
        recordStart()
        if recordedStart && Int(t)/5 != lastSaved {
            lastSaved = Int(t)/5
            checkpoint()
        }
        let delta = t-lastTick
        lastTick = t
        if delta > 0 && delta < 3 && playing { listened += delta }
        let threshold = min(240,(song.duration ?? 480)*Double(Options.number("threshold",50))/100)
        guard !submitted, listened >= max(threshold,Double(Options.number("minPlay",0))), listened > 0 else { return }
        submitted = true
        if !Options.enabled("localPlayback") && !server.isDemo && Options.enabled("scrobble") {
            PlayHistory.record(song.id,on:server)
        }
    }
    func station(_ station:Reply.Radio,_ s:Server) throws {
        try tuneStation(station,on:s,list:[])
    }
    /// Plays a station and remembers the browsed order so Next and Previous
    /// move through the same list.
    func station(_ station:Reply.Radio,_ s:Server,list:[Reply.Radio]) throws {
        try tuneStation(station,on:s,list:list)
    }
    private func tuneStation(_ station:Reply.Radio,on s:Server,list:[Reply.Radio]) throws {
        let raw = station.streamUrl.trimmingCharacters(in:.whitespacesAndNewlines)
        let url:URL
        if s.isDemo {
            url = DemoLibrary.audio(DemoLibrary.tracks[demoIndex].id)
        } else {
        guard let remote = URL(string:raw), let scheme = remote.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = remote.host, !host.isEmpty else {
            throw ConnectionIssue("Radio station has an invalid stream URL.")
        }
        url = remote
        }
        try activateSession()
        checkpoint()
        reset(keepHistory: true)
        stationObserver = audio.observe(\.timeControlStatus,options:[.new]) { [weak self] _,_ in
            Task { @MainActor in
                guard let self,self.radio,self.server?.scope == s.scope,self.track?.id == station.id,self.audio.timeControlStatus == .playing else { return }
                self.stationObserver = nil
                let history = [station.id] + RadioFolder.history(s.scope).filter { $0 != station.id }
                Options.store.set(Array(history.prefix(12)),forKey:"recentRadio."+s.scope)
                Options.store.set(station.id,forKey:"lastRadio."+s.scope)
                Options.store.set(true,forKey:"radioLast."+s.scope)
                self.historyRevision &+= 1
            }
        }
        radio = true; server = s; track = station.record
        stationList = list
        stationPosition = list.firstIndex { $0.id == station.id } ?? 0
        if list.isEmpty { lookupStations(startingAt:station.id) }
        let item = AVPlayerItem(url:url)
        audio.insert(item,after:nil)
        watch(item)
        audio.play(); playing = true
        didSelectItem.send()
        if s.isDemo { radioNowPlaying = "Open Pod Studio – " + DemoLibrary.tracks[demoIndex].label }
        else { startRadioMetadata(url, id: station.id) }
        Task { [weak self,weak item] in
            guard let item, self?.audio.currentItem === item else { return }
            await SoundControl.apply(item,meterOnly:true)
        }
    }
    private var stationObserver:NSKeyValueObservation?
    @Published var historyRevision = 0
    private var stationList = [Reply.Radio]()
    private var stationPosition = 0
    private var demoIndex = 0
    private var stationLookup: Task<Void,Never>?
    var canStepStation: Bool { radio && server != nil }
    /// The remembered station order used by Next/Previous and CarPlay Up Next.
    var radioLineup: [Reply.Radio] { radio ? stationList : [] }
    /// Upcoming songs after the current queue position, in playback order.
    var upNextSongs: [Record] { CarQueue.upcoming(queue: queue, index: index) }
    private func lookupStations(startingAt id:String) {
        stationLookup?.cancel()
        stationLookup = nil
        guard let s = server else { return }
        stationLookup = Task { [weak self] in
            let loaded = try? await s.radioStations()
            guard !Task.isCancelled, let self, self.radio, self.server?.scope == s.scope,
                  let loaded, !loaded.isEmpty, self.stationList.isEmpty, self.track?.id == id else { return }
            RadioFavorites.shared.use(s)
            self.stationList = RadioFavorites.shared.sorted(loaded)
            self.stationPosition = self.stationList.firstIndex { $0.id == id } ?? 0
            self.stationLookup = nil
            self.updateLockScreen()
        }
    }
    private func skipStation(_ delta:Int) {
        guard radio, let s = server else { return }
        guard !stationList.isEmpty else {
            guard stationLookup == nil else { return }
            let current = track?.id ?? ""
            stationLookup = Task { [weak self] in
                let loaded = try? await s.radioStations()
                guard !Task.isCancelled, let self, self.radio, self.server?.scope == s.scope,
                      let loaded, !loaded.isEmpty, self.track?.id == current else { return }
                RadioFavorites.shared.use(s)
                self.stationList = RadioFavorites.shared.sorted(loaded)
                self.stationPosition = self.stationList.firstIndex { $0.id == current } ?? 0
                self.stationLookup = nil
                self.stepStation(delta)
            }
            return
        }
        stepStation(delta)
    }
    private func stepStation(_ delta:Int) {
        guard radio, let s = server, stationList.count > 1, stationList.indices.contains(stationPosition) else { return }
        let count = stationList.count
        let next = ((stationPosition + delta) % count + count) % count
        guard next != stationPosition else { return }
        do { try tuneStation(stationList[next],on:s,list:stationList) }
        catch { issue = error.localizedDescription }
    }
    private func startRadioMetadata(_ url: URL, id: String) {
        stopRadioMetadata()
        radioMetadataTask = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                let received = await RadioMetadata.stream(for:url) { [weak self] title in
                    Task { @MainActor in
                        guard let self, self.radio, self.track?.id == id else { return }
                        self.radioNowPlaying = title
                    }
                }
                guard !Task.isCancelled else { break }
                if received { misses = 0 } else { misses += 1 }
                if misses >= 3 { break }
                do { try await Task.sleep(for:.seconds(received ? 3 : 15)) } catch { break }
            }
        }
    }
    private func stopRadioMetadata() {
        radioMetadataTask?.cancel()
        radioMetadataTask = nil
    }
    @Published var track: Record? {
        didSet {
            if track?.id != oldValue?.id || track?.coverArt != oldValue?.coverArt { loadArtwork() }
        }
    }
    @Published private(set) var artwork: UIImage?
    private var artworkKey = ""
    private var artworkTask: Task<Void,Never>?
    private func loadArtwork() {
        guard let song = track, let source = server, !radio || song.coverArt != nil else {
            artworkTask?.cancel()
            artworkTask = nil
            artworkKey = ""
            if artwork != nil { artwork = nil }
            updateLockScreen()
            return
        }
        let key = source.scope + "|" + song.id + "|" + (song.coverArt ?? "")
        guard key != artworkKey else { return }
        artworkTask?.cancel()
        artworkKey = key
        if let cached = ArtworkLoader.shared.cached(song,on:source,size:600) {
            artwork = cached
            updateLockScreen()
            return
        }
        artwork = nil
        updateLockScreen()
        artworkTask = Task { [weak self] in
            let local = Media.shared.saved(source,song) ? Media.shared.file(source,song,false) : nil
            let image = await ArtworkLoader.shared.image(for:song,on:source,size:600,local:local)
            guard !Task.isCancelled, let self, self.artworkKey == key else { return }
            self.artwork = image
            self.updateLockScreen()
        }
    }
    @Published var playing = false { didSet { if !playing { endFade() }; updateLockScreen() } }
    @Published var seconds = 0.0
    @Published var issue = ""
    @Published var issueTitle = ""
    @Published var issueIcon = ""

    /// Shows an empty or actionable state as a panel. `issue` carries the body text.
    func reportIssue(_ message: String, title: String = "Open Pod", icon: String = "") {
        issueTitle = title
        issueIcon = icon
        issue = message
    }

    func clearIssue() {
        issue = ""
        issueTitle = ""
        issueIcon = ""
    }
    @Published var queue = [Record]()
    @Published private(set) var shuffle = false
    private var originalPositions = [Int]()
    func enqueue(_ song:Record,on source:Server,next:Bool) {
        guard !radio,!finished,server?.scope == source.scope,queue.indices.contains(index) else { start([song],0,source);return }
        let position = next ? index+1 : queue.count
        originalPositions.insert(queue.count,at:position)
        queue.insert(song,at:position)
        prepareNext()
        updateLockScreen()
    }

    // Reorder only queue metadata. The current AVPlayerItem and clock stay intact.
    func setShuffle(_ enabled:Bool) {
        guard shuffle != enabled else { return }
        shuffle = enabled
        defer { prepareNext() }
        guard queue.indices.contains(index) else { return }
        if enabled {
            shuffleAroundCurrent()
        } else {
            let current = originalPositions[index]
            let restored = originalPositions.indices.sorted { originalPositions[$0] < originalPositions[$1] }
            queue = restored.map { queue[$0] }
            originalPositions = Array(queue.indices)
            index = current
        }
    }

    private func shuffleAroundCurrent() {
        let order = [index] + queue.indices.filter { $0 != index }.shuffled()
        originalPositions = order.map { originalPositions[$0] }
        queue = order.map { queue[$0] }
        index = 0
    }
    @Published var repeatQueue = false
    enum RepeatMode:Int, CaseIterable {
        case off, queue, song
        var next:Self { switch self { case .off: .queue; case .queue: .song; case .song: .off } }
        var symbol:String { self == .song ? "repeat.1" : "repeat" }
        var title:String {
            switch self {
            case .off: NSLocalizedString("Off",comment:"")
            case .queue: NSLocalizedString("Queue",comment:"")
            case .song: NSLocalizedString("Song",comment:"")
            }
        }
    }
    var repeatMode:RepeatMode {
        get { repeatOne ? .song : repeatQueue ? .queue : .off }
        set {
            repeatOne = newValue == .song
            repeatQueue = newValue == .queue
            prepareNext()
            updateLockScreen()
        }
    }
    func cycleRepeat() { repeatMode = repeatMode.next }
    @Published var sessionPlays = [String:Record]()
    @Published var playRevision = 0
    var recordedStart = false
    func recordStart() {
        guard !radio, !recordedStart, audio.timeControlStatus == .playing, var song = track else { return }
        PlaybackEvents.shared.add("Playback started")
        recordedStart = true
        if let server { Options.store.set(false,forKey:"radioLast."+server.scope) }
        if let server, !server.isDemo, !Options.enabled("localPlayback"), Options.enabled("nowPlaying."+server.scope) {
            let id = song.id
            Task { _ = try? await server.get("scrobble",["id":id,"submission":"false"]) }
        }
        song.played = ISO8601DateFormatter().string(from:Date())
        song.resultType = nil
        sessionPlays[song.id] = song
        playRevision &+= 1
    }
    var index = 0
    var server: Server?
    private var transition: AnyCancellable?
    var duration:Double {
        PlaybackTiming.duration(stream:audio.currentItem?.duration.seconds,metadata:track?.duration,elapsed:seconds)
    }
    var end: AnyCancellable?
    var status: AnyCancellable?

    @Published var station:MixSeed?
    private var refill:Task<Void,Never>?
    func stopStation() {
        refill?.cancel()
        refill = nil
        station = nil
    }
    func extendQueue() {
        guard refill == nil, !radio, !repeatOne, !repeatQueue, !finished,
              !Options.enabled("localPlayback"), let server, let track,
              station != nil || Options.enabled("continuous"), index == queue.count-1 else { return }
        let seed = station ?? .song(track)
        let history = queue.suffix(20).map(\.id)
        refill = Task {
            let more = try? await server.mix(seed,history:history)
            guard !Task.isCancelled else { return }
            refill = nil
            guard let more, !finished, !repeatOne, !repeatQueue, !Options.enabled("localPlayback"),
                  index == queue.count-1, self.track?.id == track.id else { return }
            let count = queue.count
            originalPositions.append(contentsOf:count..<(count+more.count))
            queue.append(contentsOf:more)
            prepareNext()
            updateLockScreen()
        }
    }
    func start(_ list: [Record], _ position: Int, _ source: Server, mix:MixSeed? = nil) {
        stopStation()
        station = mix
        stopScrub()
        radio = false
        stopRadioMetadata(); radioNowPlaying = nil
        queue = list
        server = source
        index = position
        originalPositions = Array(list.indices)
        if shuffle && queue.indices.contains(index) { shuffleAroundCurrent() }
        load()
    }
    private var recovered = false
    private func recoverStream() {
        guard let server,!radio,!recovered,!Options.enabled("localPlayback"),Routes.shared.list(server).count > 1 else {
            playing = false
            PlaybackEvents.shared.add("Stream failed")
            issue = "Stream failed. Check your connection and server transcoding."
            return
        }
        let token = generation
        let route = Routes.shared.current(server)
        PlaybackEvents.shared.add("Trying another server address")
        recovered = true
        Task {
            do {
                try await Routes.shared.resolve(server,force:true,excluding:route)
                guard token == generation,playing else { return }
                pendingSeek = seconds
                load(retry:true)
            } catch {
                guard token == generation else { return }
                playing = false
                issue = error.localizedDescription
            }
        }
    }
    func load(retry:Bool = false) {
        endFade(); primed = nil
        recovered = retry
        guard let server, queue.indices.contains(index) else { return }
        #if os(iOS)
        do {
            try activateSession()
        } catch { issue = error.localizedDescription; return }
        #endif
        generation = UUID()
        if loadingItem != nil { pendingSeek = 0 }
        loadingItem?.cancel(); loadingItem = nil
        preparingNext?.cancel(); preparingNext = nil
        finished = false
        transition = nil; end = nil; status = nil
        upcoming = nil
        audio.removeAllItems()
        let song = queue[index]
        audio.pause()
        track = song; seconds = pendingSeek; recordedStart = false; playing = true
        didSelectItem.send()
        loadingItem = Task { [weak self] in
            do {
                let item = try await Media.shared.playbackItem(server,song)
                await SoundControl.apply(item)
                guard !Task.isCancelled, let self else { return }
                self.loadingItem = nil
                self.audio.insert(item,after:nil)
                self.activate(item)
                if self.pendingSeek > 0 { self.seek(self.pendingSeek); self.pendingSeek = 0 }
                if self.playing { self.audio.play() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.loadingItem = nil; self.recoverStream()
            }
        }
    }
    func activate(_ item:AVPlayerItem) {
        recordedStart = false; lastSaved = -1
        track = queue[index]; seconds = 0; listened = 0; lastTick = 0; submitted = false
        adjustGain()
        if observer == nil {
            observer = audio.addPeriodicTimeObserver(forInterval:CMTime(seconds:1,preferredTimescale:600),queue:.main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let item = self.audio.currentItem, item !== self.upcoming else { return }
                    self.progress(item.currentTime().seconds)
                    self.transitionIfReady(item.currentTime().seconds)
                }
            }
        }
        audio.defaultRate = SoundControl.speed
        watch(item)
        extendQueue()
        updateLockScreen()
        prepareNext()
    }
    func watch(_ item:AVPlayerItem) {
        generation = UUID()
        let token = generation
        // Queue advancement and end notifications can arrive in either order.
        transition = audio.publisher(for: \.currentItem, options:[.new])
            .receive(on:DispatchQueue.main).sink { [weak self] _ in
                guard let self, self.generation == token else { return }
                self.adoptNext()
            }
        end = NotificationCenter.default.publisher(for:AVPlayerItem.didPlayToEndTimeNotification,object:item)
            .receive(on:DispatchQueue.main).sink { [weak self] _ in
                guard let self, self.generation == token else { return }
                if self.radio {
                    if let s = self.server, s.isDemo, self.stationList.indices.contains(self.stationPosition) {
                        self.demoIndex = (self.demoIndex + 1) % DemoLibrary.tracks.count
                        do { try self.tuneStation(self.stationList[self.stationPosition],on:s,list:self.stationList); return }
                        catch { self.reportIssue(error.localizedDescription) }
                    }
                    self.playing = false
                    return
                }
                if self.repeatOne { self.load(); return }
                if self.upcoming != nil {
                    self.adoptNext()
                } else { self.skip(1) }
            }
        status = item.publisher(for:\.status).receive(on:DispatchQueue.main).sink { [weak self] state in
            guard self?.generation == token else { return }
            if state == .failed { self?.recoverStream() }
        }
    }
    private func adoptNext() {
        guard let next = upcoming, audio.currentItem === next, queue.indices.contains(index+1) else { return }
        upcoming = nil
        index += 1
        activate(next)
        didSelectItem.send()
    }
    func skip(_ delta: Int) {
        if radio { skipStation(delta); return }
        guard !queue.isEmpty else { return }
        if delta == 1, let next = upcoming, audio.items().dropFirst().first === next, next.status == .readyToPlay {
            audio.advanceToNextItem()
            adoptNext()
            audio.play()
            return
        }
        if index + delta >= queue.count && repeatQueue {
            if shuffle && queue.count > 1 {
                shuffleAroundCurrent()
                let first = queue.removeFirst()
                queue.append(first)
                let position = originalPositions.removeFirst()
                originalPositions.append(position)
            }
            index = 0; load(); return
        }
        if index + delta >= queue.count {
            loadingItem?.cancel(); loadingItem = nil; pendingSeek = 0
            stopScrub()
            audio.pause()
            finished = true
            seconds = duration
            playing = false
            if let server { Options.store.removeObject(forKey:"resume."+server.scope) }
            return
        }
        index = max(0,index + delta)
        load()
    }
    /// Jumps directly to an item in the current music queue (CarPlay Up Next).
    func jump(to position: Int) {
        guard !radio, queue.indices.contains(position) else { return }
        loadingItem?.cancel(); loadingItem = nil
        pendingSeek = 0
        stopScrub()
        index = position
        load()
    }
    func seek(_ value: Double) {
        guard !radio, value.isFinite else { return }
        endFade()
        seconds = max(0,min(duration > 0 ? duration : value,value))
        if loadingItem != nil { pendingSeek = seconds; return }
        if finished && audio.currentItem == nil {
            pendingSeek = seconds
            load()
            playing = false
            return
        }
        finished = false
        audio.seek(to:CMTime(seconds:seconds,preferredTimescale:600))
        updateLockScreen()
    }
    /// Repeatedly seeks the current track forward or backward while a wheel button is held.
    func beginScrub(_ direction: Int) {
        guard !radio, track != nil, duration > 0, duration.isFinite else { return }
        stopScrub()
        scrubTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.radio, self.duration > 0 else { return }
                self.seek(self.seconds + Double(direction * 5))
                do { try await Task.sleep(for:.milliseconds(250)) } catch { break }
            }
        }
    }
    func stopScrub() {
        scrubTask?.cancel()
        scrubTask = nil
    }
    func resumeSaved(_ saved:Reply.Queue,on source:Server) {
        guard let songs = saved.entry,!songs.isEmpty else { return }
        setShuffle(false)
        loadingItem?.cancel(); loadingItem = nil
        pendingSeek = max(0,saved.position ?? 0)/1000
        start(songs,saved.selected,source)
    }
    func toggle() {
        guard track != nil else { return }
        if loadingItem != nil { playing.toggle(); return }
        if (finished || audio.currentItem == nil) && !radio { load(); return }
        if playing { audio.pause(); checkpoint() } else {
            do { try activateSession(); audio.play() }
            catch { issue = error.localizedDescription; return }
        }
        playing.toggle()
    }
    func reset(keepHistory: Bool = false) {
        endFade(); audio.defaultRate = 1
        stopStation()
        stationObserver = nil
        stationList = []; stationPosition = 0
        stationLookup?.cancel(); stationLookup = nil
        stopUpload()
        primed = nil
        warming?.cancel()
        generation = UUID()
        if loadingItem != nil { pendingSeek = 0 }
        loadingItem?.cancel(); loadingItem = nil
        preparingNext?.cancel(); preparingNext = nil
        finished = false
        transition = nil; end = nil; status = nil
        stopRadioMetadata(); radioNowPlaying = nil
        stopScrub()
        resumeAfterInterruption = false
        sleep(0); radio = false; generation = UUID()
        if let observer { audio.removeTimeObserver(observer); self.observer = nil }
        audio.pause(); audio.removeAllItems(); upcoming = nil; pendingSeek = 0; seconds = 0
        track = nil; server = nil; queue = []; playing = false
        if !keepHistory { sessionPlays.removeAll() }
        originalPositions = []; shuffle = false; index = 0
    }
}

struct Page {
    var title: String
    var rows: [Record]
    var action: String
    var stations = [Reply.Radio]()
    var cursor = 0
    var radioFolder: RadioFolder = .root
    // Retain the full directory for navigating folders, and the exact displayed
    // order for playback, including Recent and Favorites.
    var playableStations = [Reply.Radio]()
    private let editionLabels:[String:String]

    init(title:String,rows:[Record],action:String,stations:[Reply.Radio] = [],cursor:Int = 0,
         radioFolder:RadioFolder = .root,playableStations:[Reply.Radio] = []) {
        self.title = title
        self.rows = rows
        self.action = action
        self.stations = stations
        self.cursor = cursor
        self.radioFolder = radioFolder
        self.playableStations = playableStations
        editionLabels = action == "songs" ? Self.editions(rows) : [:]
    }

    private static func editions(_ songs:[Record]) -> [String:String] {
        var labels = [String:String]()
        let groups = Dictionary(grouping:songs) { [$0.label, $0.artist ?? ""] }
        for group in groups.values where group.count > 1 {
            var seen = Set<String>()
            let tracks = group.filter { seen.insert($0.id).inserted }
            guard tracks.count > 1 else { continue }
            let versions = Dictionary(grouping:tracks) { song in
                var parts = [song.album,song.artist].compactMap { $0 }.filter { !$0.isEmpty }
                if let disc = song.discNumber, let number = song.track { parts.append("#\(disc).\(number)") }
                else if let number = song.track { parts.append("#\(number)") }
                if let duration = song.duration, duration.isFinite, (0...864000).contains(duration) {
                    parts.append(String(format:"%d:%02d",Int(duration)/60,Int(duration)%60))
                }
                return parts.joined(separator:" · ")
            }
            for (name,items) in versions {
                for (i,song) in items.enumerated() {
                    labels[song.id] = items.count == 1 ? name : "\(i+1)/\(items.count) · \(name)"
                }
            }
        }
        return labels
    }

    func subtitle(_ row:Record) -> String? { editionLabels[row.id] ?? row.resultType ?? row.artist }

    static func radio(_ stations:[Reply.Radio],folder:RadioFolder = .root,favorites:Set<String> = [],recent:[String] = [],showAll:Bool = false) -> Page {
        let folders = folder == .root ? RadioFolder.folders(stations,recent:recent,showAll:showAll).map { Record(id:$0.id,name:$0.title) } : []
        let visible = folder.stations(in:stations,favorites:favorites,recent:recent,showAll:showAll)
        let entries = visible.map {
            Record(id:$0.id,name:$0.displayName,artist:$0.tagLine.isEmpty ? nil : $0.tagLine,coverArt:$0.coverArt)
        }
        return Page(title:folder.title,rows:folders+(folder == .root ? [Record(id:"radio:saved",name:"Saved Songs")] : [])+entries,action:"radio",stations:stations,radioFolder:folder,playableStations:visible)
    }
}
// Read the cover's own window, even while a CarPlay scene is connected.
private struct CoverOrientation: UIViewControllerRepresentable {
    @Binding var topOnRight: Bool
    final class Reader: UIViewController {
        var changed: ((Bool) -> Void)?
        func readOrientation() {
            guard let orientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation,
                  orientation.isLandscape else { return }
            changed?(orientation == .landscapeLeft)
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            readOrientation()
        }
        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: { [weak self] _ in self?.readOrientation() },
                                completion: { [weak self] _ in self?.readOrientation() })
        }
    }
    func makeUIViewController(context: Context) -> Reader {
        let reader = Reader()
        reader.changed = { value in
            DispatchQueue.main.async { if topOnRight != value { topOnRight = value } }
        }
        return reader
    }
    func updateUIViewController(_ controller: Reader, context: Context) {}
}

struct Deck: View {
    @State private var coverTopOnRight = false
    @AppStorage("localPlayback") private var offline = false
    @AppStorage("radioMeter") var radioMeter = false
    @AppStorage("songMeter") var songMeter = false
    @AppStorage("lyricsOnCover") private var showLyrics = false
    @AppStorage("showInfo") private var showInfo = true
    @AppStorage("showStars") private var showStars = false
    @AppStorage("playerFinish") private var skin = 0
    @AppStorage("wheelTint") private var wheelTint = 0
    @ObservedObject var player: Player
    @AppStorage("appearance") private var appearance = PodTheme.system
    @AppStorage("demoChoice") private var demoChoice = ""
    @AppStorage("serverDisconnected") private var disconnected = false
    @AppStorage("welcomeComplete") private var welcomed = false
    @Environment(\.colorScheme) private var scheme
    private var dark:Bool { scheme == .dark }
    @ViewState private var preferences = false
    @ViewState private var demoTour = ProcessInfo.processInfo.arguments.contains("-practiceWheel")
    @State private var karaoke = false
    @ViewState private var showAirPlay = false
    @ViewState private var prefsRevision = 0
    @ViewState private var libraryPosition = LibraryPosition()
    @ViewState private var toolsFor:Record?
    @ViewState private var pendingCollection: CollectionScope?
    @ViewState private var playlistRequest: CollectionScope?
    @ObservedObject private var media = Media.shared
    @AppStorage("lcd") private var lcd = 0
    @ViewState private var server = Vault.read()
    @ViewState private var signingIn = false
    @ViewState private var panelHeight: CGFloat?
    @ViewState private var probeResult = ""
    @ViewState private var loginError = ""
    @ViewState private var address = ""
    @ViewState private var user = ""
    @ViewState private var explore = false
    @ViewState private var useKey = false
    @ViewState private var password = ""
    static func menu(_ title:String,_ items:[String],_ cursor:Int = 0) -> Page {
        Page(title:title,rows:items.map { Record(id:$0,name:$0) },action:"menu",cursor:cursor)
    }
    @ViewState private var pages = [Deck.menu("Open Pod",["Playlists","Browse","Favorites","Radio","Search","Now playing","Karaoke","AirPlay","Settings"],1)]
    @ViewState private var busy = false
    @ViewState private var searching = false
    @ViewState private var query = ""
    @StateObject private var feedback = WheelFeedback()
    @ViewState private var radioPanel:RadioPanel?
    @AppStorage("showAllRadio") private var showAllRadio = false
    @ObservedObject private var radioFavorites = RadioFavorites.shared
    @ViewState private var shortcutHelp:ShortcutHelp?
    @ViewState private var angle: Double?
    @ViewState private var volumeUntil: Date?
    @State private var frontLyrics: (key:String, lyrics:Reply.Lyrics)?
    private var frontLyricsKey:String? {
        guard showLyrics, page.action == "playing", !player.radio, !offline,
              let server, let song = player.track else { return nil }
        return server.scope + "|" + song.id
    }
    var page: Page { pages.last! }
    var ink:Color { dark ? Color(red:0.81,green:0.87,blue:1) : Color(red:0.19,green:0.17,blue:0.36) }
    @ViewState private var source = "Library"
    var body: some View {
        ZStack {
            PlayerFinish(index:skin).ignoresSafeArea().allowsHitTesting(false)
            if offline, !demoTour, let server {
                OfflineShelf(player:player,server:server)
            } else if !welcomed || demoTour {
                GeometryReader { geo in
                    let safe = geo.safeAreaInsets
                    let full = CGSize(width:geo.size.width + safe.leading + safe.trailing,
                                      height:geo.size.height + safe.top + safe.bottom)
                    DemoTour(phone:DuoLayout.isRegularPhone(full)) {
                        welcomed = true
                        demoTour = false
                    }
                }
            } else if server == nil && demoChoice.isEmpty && !disconnected {
                ScrollView {
                    VStack(spacing:18) {
                        Image(systemName:"music.note.list").font(.largeTitle).foregroundStyle(.purple)
                        Text("Choose your library").font(.title.bold())
                        Text("Offline demo details")
                            .foregroundStyle(.secondary)
                        Button("Virtual demo server") { startDemoLibrary() }
                            .buttonStyle(.borderedProminent)
                        Button("Connect your own server") { demoChoice = "skip"; signingIn = true }
                        Button("No thanks") { demoChoice = "skip" }
                        Text("You can connect later in Settings.").font(.footnote).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center).padding(24).frame(maxWidth:420)
                }.frame(maxWidth:.infinity).background(Color(uiColor:.systemGroupedBackground))
            } else {
            GeometryReader { bounds in
                let safe = bounds.safeAreaInsets
                let full = CGSize(width:bounds.size.width + safe.leading + safe.trailing,
                                  height:bounds.size.height + safe.top + safe.bottom)
                if DuoLayout.phoneLandscape(full) {
                    InsideLibrary(karaoke:$karaoke, player:player, server:server, position:libraryPosition, settingsRevision:prefsRevision,
                        connect:{ signingIn = true },
                        preferences:{ preferences = true }, favoriteChanged:applyFavorite,
                        showNowPlaying:now, phoneLandscape:true).id(server?.scope)
                } else if DuoLayout.isRegularPhone(full) {
                    portraitPlayer(in:bounds.size)
                } else {
                    GeometryReader { geo in
                        if DuoLayout.showsLibrary(geo.size) {
                            InsideLibrary(karaoke:$karaoke, player:player, server:server, position:libraryPosition, settingsRevision:prefsRevision,
                                connect:{ signingIn = true },
                                preferences:{ preferences = true }, favoriteChanged:applyFavorite,
                                showNowPlaying:now).id(server?.scope)
                                .padding(geo.safeAreaInsets)
                        } else {
                            let size = geo.size
                            let wide = size.width > size.height
                            let scale = min(min(size.width,size.height)/344, max(size.width,size.height)/500)
                            // Preserve the portrait stack's physical centers, gap and optical offset.
                            let lcd: CGFloat = 188, dial: CGFloat = 272, gap: CGFloat = 13
                            let displayCenter = 1 - (dial + gap)/2
                            let wheelCenter = 1 + (lcd + gap)/2
                            let direction: CGFloat = coverTopOnRight ? -1 : 1
                            ZStack {
                                screen(width:wide ? lcd : 234,height:wide ? 234 : lcd,showClock:!wide)
                                    .offset(x:wide ? displayCenter * direction : 0,y:wide ? 0 : displayCenter)
                                wheel.frame(width:dial,height:dial).colorInvertIfDark(dark && wheelTint == 0)
                                    .offset(x:wide ? wheelCenter * direction : 0,y:wide ? 0 : wheelCenter)
                            }
                                .scaleEffect(scale)
                                .frame(width:size.width,height:size.height)
                                .background(CoverOrientation(topOnRight:$coverTopOnRight).allowsHitTesting(false))
                                .disabled(busy).buttonStyle(.plain)
                        }
                    }.ignoresSafeArea()
                }
            }.ignoresSafeArea(.keyboard)
            .allowsHitTesting(!modalVisible)
            .accessibilityHidden(modalVisible)
            }
            if modalVisible {
                Color.black.opacity(0.20).ignoresSafeArea()
                // Keep one set of fields mounted when the keyboard reduces the
                // available height in landscape, so editing keeps its focus.
                ScrollView {
                    panel.onGeometryChange(for:CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth:316,maxHeight:panelHeight)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:30))
                .overlay(RoundedRectangle(cornerRadius:30).stroke(.white.opacity(0.75),lineWidth:1))
                .shadow(color:.black.opacity(0.18),radius:18,y:6)
                .padding(16)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .ignoresSafeArea(.container)
                .accessibilityAddTraits(.isModal)
            }
        }
        #if os(iOS)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        #endif
        .preferredColorScheme(appearance.scheme).tint(.blue)
        .onChange(of: offline) { _,_ in
            PlaybackEvents.shared.add(offline ? "Offline mode" : "Online mode")
            if offline { Transfers.shared.stopAll() }
            player.reset(); preferences = false; pages = [pages[0]]
        }
        .onChange(of: appearance) { _, value in PodTheme.applyToWindows(value) }
        .accessibilityHidden(karaoke)
        .fullScreenCover(isPresented:$karaoke) {
            KaraokeRoom(player:player,server:server)
        }
        .sheet(isPresented:$showAirPlay) {
            VStack(spacing:12) {
                Text("AirPlay").font(.headline)
                AudioPicker().frame(width:64,height:64)
                Text("Tap the AirPlay icon to choose a speaker.").font(.subheadline)
                Button("Done") { showAirPlay = false }.buttonStyle(.bordered)
            }.presentationDetents([.height(240)])
        }
        .sheet(item:$radioPanel) { panel in
            if let server { RadioDiscovery(panel:panel,player:player,server:server) }
        }
        .sheet(item:$toolsFor) { song in
            if let server { NavigationStack { TrackTools(player:player,s:server,song:song,showsDone:true,onRating:{ id,score in
                for p in pages.indices {
                    for i in pages[p].rows.indices where pages[p].rows[i].id == id { pages[p].rows[i].userRating = score }
                }
            }) } }
        }
        .sheet(item:$playlistRequest) { request in
            if let server {
                AddToPlaylistView(server:server, collection:request)
                    .preferredColorScheme(appearance.scheme)
            }
        }
        .sheet(item:$shortcutHelp) { $0 }
        .confirmationDialog("",isPresented:Binding(get:{ pendingCollection != nil },set:{ if !$0 { pendingCollection = nil } }),titleVisibility:.hidden,presenting:pendingCollection) { request in
            Button(NSLocalizedString(request.playlistActionName,comment:"")) {
                pendingCollection = nil
                DispatchQueue.main.async { playlistRequest = request }
            }
            Button("Create Siri Shortcut") {
                let kind:String
                switch request { case .album: kind = "Album"; case .artist: kind = "Artist"; case .song: kind = "Song" }
                pendingCollection = nil
                DispatchQueue.main.async { shortcutHelp = ShortcutHelp(kind:kind,name:request.name) }
            }
            Button("Download locally") { pendingCollection = nil; startDownload(request) }
            Button("Cancel",role:.cancel) { pendingCollection = nil }
        } message: { request in
            Text(request.dialogTitle + "\n" + request.message)
        }
        .sheet(isPresented:$preferences,onDismiss:{ prefsRevision += 1 }) {
            Preferences(player:player,s:server,connectDemo:{ startDemoLibrary() },connect:{ signingIn = true },disconnect:{ openItem("Disconnect") },showDemo:{ if player.playing { player.toggle() }; demoTour = true }).equatable()
        }
        .onChange(of:signingIn) { _,open in
            loginError = ""
            password = ""
            if open {
                useKey = server?.usesAPIKey == true
                address = server?.address ?? ""
                user = server?.user ?? ""
                if server?.isDemo == true { address = ""; user = ""; password = "" }
            }
        }
        .onReceive(Timer.publish(every:0.5,on:.main,in:.common).autoconnect()) { _ in
            player.recordStart()
            player.syncTime()
        }
        .task(id:server?.scope) {
            guard let server,!server.isDemo,!Options.enabled("localPlayback") else { return }
            Task { await PlayHistory.flush(server) }
            await server.detectExtensions()
            guard Options.enabled("queueRestore."+server.scope),player.track == nil,
                  let saved = try? await server.savedQueue(), !Task.isCancelled,
                  !Options.enabled("localPlayback"),player.track == nil,player.librarySource?.scope == server.scope else { return }
            player.resumeSaved(saved,on:server)
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
            if let server { Task { await PlayHistory.flush(server) } }
        }
        .sheet(isPresented:$explore) {
            if let server { NavigationStack { ExploreLibrary(server:server,player:player).toolbar { Button("Done") { explore = false } } } }
        }
        .onAppear { player.librarySource = server; radioFavorites.use(server) }
        .task(id:server?.scope) { PodShortcuts.updateAppShortcutParameters() }
        .onChange(of:player.historyRevision) { _,_ in refreshRadioPages() }
        .onChange(of:showAllRadio) { _,all in
            if all,let index = pages.firstIndex(where:{ if case .country = $0.radioFolder { return true }; return false }) {
                pages.removeSubrange(index...)
            }
            refreshRadioPages()
        }
        .onChange(of:radioFavorites.ids) { _,_ in refreshRadioPages() }
        .onChange(of:server?.scope) { _,_ in radioFavorites.use(server) }
    }
    var modalVisible: Bool { signingIn || searching || !player.issue.isEmpty }

    var panel: some View {
        VStack(spacing:signingIn || searching ? 13 : 9) {
            if signingIn {
                Text("Navidrome").font(.headline)
                VStack(spacing:8) {
                    if !SavedAccounts.all.isEmpty {
                        Menu("Saved accounts") {
                            ForEach(SavedAccounts.all,id:\.scope) { account in
                                Button(account.user+" · "+account.address) {
                                    address = account.address; user = account.user; useKey = account.usesAPIKey == true; password = account.password
                                    connectServer()
                                }
                            }
                        }
                    }
                    if !SavedHosts.list.isEmpty {
                        Menu("Recent servers") {
                            ForEach(SavedHosts.list,id:\.self) { host in
                                Button(host) { address = host; password = ""; user = "" }
                            }
                        }
                    }
                    HStack {
                    TextField("https://music.example.com",text:$address)
                        .keyboardType(.URL).textContentType(.URL).accessibilityLabel("Server address")
                    if !address.isEmpty { Button { address = ""; password = "" } label: { Image(systemName:"xmark.circle.fill").frame(width:44,height:44) }.accessibilityLabel("Clear address") }
                    }
                    TextField("Username",text:$user).textContentType(.username)
                    Toggle("Use API key",isOn:Binding(get:{useKey},set:{ useKey = $0; password = "" }))
                    SecureField(useKey ? "API key" : "Password",text:$password).textContentType(.password)
                }.disabled(busy)
                .onChange(of:user) { _,_ in clearDemoPasswordIfNeeded() }
                .onChange(of:address) { _,_ in probeResult = ""; clearDemoPasswordIfNeeded() }
                Button("Check address without signing in") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
                    let target = address
                    busy = true
                    probeResult = "Checking…"
                    Task {
                        defer { busy = false }
                        do {
                            let host = try Server(target,"probe","unused")
                            let session = URLSession(configuration:.ephemeral,delegate:NoServerRedirect(),delegateQueue:nil)
                            defer { session.invalidateAndCancel() }
                            guard let url = URL(string:host.address + "/rest/ping.view?f=json&v=1.16.1&c=OpenPod" + (host.isDemo ? "&u=demo" : "")) else { throw URLError(.badURL) }
                            let (data,_) = try await session.data(for:URLRequest(url:url,timeoutInterval:10))
                            let json = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                            probeResult = json?["subsonic-response"] != nil ? "Server reached. Login not tested." : "Unexpected server response."
                        } catch { probeResult = error.localizedDescription }
                    }
                }.disabled(busy || address.isEmpty).accessibilityValue(probeResult)
                if !probeResult.isEmpty { Text(probeResult).font(.footnote).accessibilityIdentifier("routeResult") }

                if !loginError.isEmpty {
                    Text(loginError).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
                } else {
                    Text(address.lowercased().hasPrefix("http:") ? "HTTP exposes login tokens. Use only on a trusted local network." : "Use your server address, including any port or base path.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") { signingIn = false }.buttonStyle(PanelButton())
                    Button(busy ? "Connecting…" : "Connect",action:connectServer)
                        .buttonStyle(PanelButton(primary:true))
                        .disabled(address.isEmpty || user.isEmpty || password.isEmpty)
                }.disabled(busy)
            } else if searching {
                Text("Search library").font(.headline)
                TextField("Song, artist or album",text:$query).submitLabel(.search)
                    .onSubmit { searching = false; searchLibrary() }
                HStack {
                    Button("Cancel") { searching = false }.buttonStyle(PanelButton())
                    Button("Search") { searching = false; searchLibrary() }.buttonStyle(PanelButton(primary:true))
                }
            } else {
                HStack(spacing:8) {
                    if !player.issueIcon.isEmpty {
                        Image(systemName:player.issueIcon).font(.title3).foregroundStyle(.primary).accessibilityHidden(true)
                    }
                    Text(NSLocalizedString(player.issueTitle.isEmpty ? "Open Pod" : player.issueTitle,comment:"")).font(.headline)
                }
                Text(NSLocalizedString(player.issue,comment:"")).font(.subheadline).fixedSize(horizontal:false,vertical:true)
                Button("OK") { player.clearIssue() }.buttonStyle(PanelButton(primary:true))
            }
        }
        .multilineTextAlignment(.center).textFieldStyle(.roundedBorder)
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .padding(18).frame(maxWidth:.infinity)
    }

    struct PanelButton: ButtonStyle {
        var primary = false
        func makeBody(configuration:Configuration) -> some View {
            configuration.label.font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth:.infinity,minHeight:44)
                .foregroundStyle(primary ? Color.white : Color.primary)
                .background(primary ? Color.indigo : Color.gray.opacity(0.21),in:Capsule())
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }

    private func clearDemoPasswordIfNeeded() {
        guard server?.isDemo == true, password == Server.demo.password else { return }
        if address != Server.demo.address || user != Server.demo.user { password = "" }
    }

    private func startDemoLibrary() {
        guard server == nil else { return }
        disconnected = false
        demoChoice = "allow"
        let sample = Server.demo
        offline = false
        player.librarySource = sample
        server = sample
        pages = [pages[0]]
        preferences = false
        signingIn = false
    }
    func connectServer() {
        loginError = ""; busy = true
        Task {
            defer { busy = false }
            do {
                let s = try Server(address.trimmingCharacters(in:.whitespacesAndNewlines),user,password,apiKey:useKey)
                try await s.validateLogin()
                try Vault.save(s)
                SavedHosts.remember(s)
                player.reset()
                Transfers.shared.stopAll(); server?.endDemo()
                query = ""
                password = ""; libraryPosition = LibraryPosition(); prefsRevision += 1; player.librarySource = s; server = s; signingIn = false; pages = [pages[0]]
            } catch { loginError = error.localizedDescription + " (\((error as NSError).code))" }
        }
    }
    // On regular iPhones the wheel and LCD share the same side margins.
    // Use safe-area height so the bottom control clears the home indicator.
    private func portraitPlayer(in size: CGSize) -> some View {
        let diameter: CGFloat = 304
        let scale = max(0.1, min(size.width / 344, size.height / 560))
        let height = size.height / scale
        let margin = min(12, max(8, (height - 560) / 8))
        let gap = min(20, max(14, height * 0.029))
        let lcdHeight = height - diameter - gap - margin * 2
        return VStack(spacing: gap) {
            screen(width: diameter, height: lcdHeight, expanded: true)
            wheel.frame(width: diameter, height: diameter)
                .colorInvertIfDark(dark && wheelTint == 0)
        }
        .scaleEffect(scale)
        .frame(width:size.width,height:size.height)
        .disabled(busy).buttonStyle(.plain)
    }

    private func screen(width:CGFloat,height:CGFloat,expanded:Bool = false,showClock:Bool = true) -> some View {
        let header:CGFloat = player.track == nil ? (expanded ? 32 : 23) : (expanded ? 44 : 32)
        let contentHeight = height - 12 - header - 1
        let row:CGFloat = expanded ? max(44,contentHeight/8) : 28
        return display(expanded:expanded,showClock:showClock,header:header,rowHeight:row,scrolls:!expanded || CGFloat(page.rows.count)*row > contentHeight + 0.5)
            .padding(6).frame(width:width,height:height)
            .background(dark ? (lcd == 1 ? Color(red:0.11,green:0.18,blue:0.14) : lcd == 2 ? Color(white:0.13) : Color(red:0.07,green:0.11,blue:0.22)) : lcd == 1 ? Color(red:0.85,green:0.87,blue:0.74) : lcd == 2 ? Color(white:0.89) : Color(red:0.84,green:0.88,blue:1))
            .clipShape(RoundedRectangle(cornerRadius:expanded ? 13 : 8))
            .overlay(RoundedRectangle(cornerRadius:expanded ? 13 : 8).strokeBorder(Color(white:0.46),lineWidth:2.6))
    }

    private func displayHeader(showClock:Bool,header:CGFloat) -> some View {
        VStack(spacing:0) {
            HStack(spacing:1) {
                if showClock {
                    TimelineView(.everyMinute) { clock in
                        Text(clock.date,style:.time).font(.system(size:11,weight:.bold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }.frame(width:51,alignment:.leading)
                }
                HStack(spacing:4) {
                    if page.title == "Open Pod" {
                        Image("WheelLogo").resizable().scaledToFit()
                            .frame(width:14,height:18).accessibilityHidden(true)
                    }
                    Text(NSLocalizedString(page.title,comment:""))
                        .font(.system(size:17,weight:.heavy)).lineLimit(1)
                        .minimumScaleFactor(0.66)
                }.frame(maxWidth:.infinity)
                HStack(spacing:3) {
                    if busy || media.batchName != nil { ProgressView() }
                    else if page.action == "playing", let song = player.track {
                        let favorite = player.radio ? radioFavorites.isFavorite(song.id) : song.starred != nil
                        Button { if player.radio { toggleRadioFavorite(song.id) } else { toggleFavorite(song) } } label: {
                            Image(systemName:favorite ? "heart.fill" : "heart").frame(width:44,height:header).contentShape(Rectangle())
                        }.accessibilityLabel(favorite ? "Remove from favorites" : "Add to favorites")
                    }
                    else if player.track != nil { Button { now() } label:{ Image(systemName:"waveform").frame(width:44,height:header).contentShape(Rectangle()) }.accessibilityLabel("Now playing") }
                    BatteryGauge()
                }.frame(width:player.track == nil ? 51 : 72,alignment:.trailing)
            }.frame(height:header).padding(.horizontal,4)
            Rectangle().frame(height:1)
        }
    }

    private var playbackTime: some View {
        Text(String(format:"%d:%02d   /   %d:%02d",Int(player.seconds)/60,Int(player.seconds)%60,Int(player.duration)/60,Int(player.duration)%60)).monospacedDigit()
    }

    @ViewBuilder private func transport(lyrics:Bool) -> some View {
        if let deadline = volumeUntil {
            HStack {
                Image(systemName:player.outputVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                ProgressView(value:player.outputVolume).tint(ink)
                Text(player.outputVolume.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            }.padding(.horizontal,8).frame(height:44)
            .task(id:deadline) {
                do { try await Task.sleep(for:.seconds(max(0,deadline.timeIntervalSinceNow))) } catch { return }
                if volumeUntil == deadline { volumeUntil = nil }
            }.onDisappear { volumeUntil = nil }
        } else if player.radio {
            Text(server?.isDemo == true ? "Demo" : "Live radio").font(.caption)
        } else {
            Slider(value:Binding(get:{player.seconds},set:{player.seek($0)}),in:0...max(1,player.duration))
                .accessibilityLabel("Playback position")
            if !lyrics { playbackTime }
        }
    }

    private func lyricsFooter(_ song:Record,expanded:Bool) -> some View {
        HStack(spacing:0) {
            TrackPress(action:{toolsFor=song},hold:{feedback.press(); toolsFor=song}) {
                VStack(spacing:1) {
                    MovingLabel(value:song.label,size:expanded ? 17 : 14,bold:true)
                    playbackTime.font(.caption)
                }.frame(minHeight:44)
            }
            Button { showLyrics = false } label: {
                Image(systemName:"xmark.circle.fill").font(.title2)
                    .frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("Hide lyrics")
        }
    }

    @ViewBuilder private func display(expanded:Bool,showClock:Bool,header:CGFloat,rowHeight:CGFloat,scrolls:Bool) -> some View {
        let key = frontLyricsKey
        let lyrics = key != nil && key == frontLyrics?.key ? frontLyrics?.lyrics : nil
        VStack(spacing:0) {
            if lyrics == nil { displayHeader(showClock:showClock,header:header) }
            if page.action == "playing", let song = player.track {
                if let lyrics, let lines = lyrics.line {
                    CoverLyrics(player:player,lines:lines,offset:lyrics.offset ?? 0)
                        .id(key)
                    transport(lyrics:true)
                    lyricsFooter(song,expanded:expanded)
                } else {
                    if player.radio ? radioMeter : songMeter {
                        PlaybackMeter(player:player)
                    } else if let image = player.artwork {
                        Image(uiImage:image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:7))
                            .padding(.vertical,4).frame(maxWidth:.infinity,maxHeight:.infinity)
                    } else {
                        Image(systemName:"music.note").font(.system(size:54)).frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                    if showStars,!player.radio {
                        Text(String(repeating:"★",count:min(5,max(0,song.userRating ?? 0)))+String(repeating:"☆",count:5-min(5,max(0,song.userRating ?? 0)))).font(.caption)
                    }
                    if player.radio {
                        MovingLabel(value:song.label,size:expanded ? 19 : 16,bold:true)
                        if let now = player.radioNowPlaying { MovingLabel(value:now,size:13).foregroundStyle(.secondary) }
                        else if showInfo { MovingLabel(value:song.credit,size:expanded ? 15 : 13).foregroundStyle(.secondary) }
                    } else {
                        TrackPress(action:{toolsFor=song},hold:{feedback.press(); toolsFor=song}) {
                            VStack(spacing:0) {
                                MovingLabel(value:song.label,size:expanded ? 19 : 16,bold:true)
                                if showInfo { MovingLabel(value:song.credit,size:expanded ? 15 : 13).foregroundStyle(.secondary) }
                            }.frame(minHeight:expanded ? 44 : 28)
                        }
                    }
                    transport(lyrics:false)
                }
            } else if page.action == "emptyPlaylist" || page.action == "emptyLists" {
                PlaylistHint(noLists:page.action == "emptyLists")
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if (page.radioFolder == .favorites || page.action == "emptyFavorites") && page.rows.isEmpty {
                FavoriteHint().frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack(spacing:2) {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(page.rows.indices,id:\.self) { i in
                                let item = page.rows[i]
                                let visibleLabel = page.action == "menu" ? NSLocalizedString(item.label,comment:"") : item.label
                                let canOpenTools = item.resultType == "Song" || (page.action == "songs" && item.resultType != "More")
                                TrackPress(action:{
                                    guard let current = page.rows.firstIndex(where:{ $0.id == item.id && $0.resultType == item.resultType }) else { return }
                                    feedback.press();select(current)
                                },hold:{
                                    if page.action == "lists" { shortcutHelp = ShortcutHelp(kind:"Playlist",name:item.label) }
                                    else if page.action == "radio", page.stations.contains(where:{ $0.id == item.id }) {
                                        feedback.press();toggleRadioFavorite(item.id)
                                    } else if let request=collectionTarget(for:item) {
                                        feedback.press();pendingCollection=request
                                    } else if canOpenTools {
                                        feedback.press();toolsFor=item
                                    }
                                }) {
                                    HStack(spacing:4) {
                                        if let server,item.coverArt != nil,["radio","lists","artists"].contains(page.action) {
                                            CoverThumb(server:server,record:item,symbol:"music.note")
                                        }
                                        VStack(alignment:.leading) {
                                            if i == page.cursor {
                                                MovingLabel(value:visibleLabel,size:17,heavy:true,tracking:0.6,leading:true)
                                            } else {
                                                Text(visibleLabel).font(.system(size:17,weight:.heavy)).tracking(0.6)
                                            }
                                            if page.action == "radio", player.radio, player.track?.id == item.id, let now = player.radioNowPlaying {
                                                if i == page.cursor {
                                                    MovingLabel(value:now,size:12,leading:true)
                                                } else {
                                                    Text(now).font(.caption)
                                                }
                                            } else if let detail = page.subtitle(item) {
                                                if i == page.cursor && page.action == "songs" {
                                                    MovingLabel(value:detail,size:12,leading:true)
                                                } else { Text(detail).font(.caption) }
                                            }
                                        }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                                        if item.starred != nil && (page.action == "songs" || item.resultType == "Song") {
                                            Image(systemName:"heart.fill").font(.caption).accessibilityLabel("Favorite")
                                        }
                                        if page.action == "radio", item.id == RadioFolder.favorites.id || radioFavorites.isFavorite(item.id) {
                                            Image(systemName:"heart.fill").font(.caption).accessibilityLabel("Favorite radio station")
                                        }
                                        if page.action == "menu" && item.label == "Shuffle songs" && player.shuffle {
                                            Image(systemName:"shuffle").accessibilityLabel("Shuffle on")
                                        }
                                        Image(systemName:page.action == "songs" && item.resultType != "More" ? "play.fill":"chevron.right").font(.system(size:11,weight:.heavy))
                                    }.padding(.horizontal,7).frame(minHeight:rowHeight).background(i == page.cursor ? ink : Color.clear).foregroundStyle(i == page.cursor ? (dark ? Color.black : Color.white) : ink)
                                }.id(i)
                            }
                        }
                    }.scrollIndicators(.hidden).task(id:page.cursor) { await Task.yield(); if !Task.isCancelled { reader.scrollTo(page.cursor,anchor:.center) } }
                }.id(pages.count)
                if scrolls {
                GeometryReader { bar in
                    let h = bar.size.height
                    let thumb = h * min(0.66,6 / CGFloat(max(1,page.rows.count)))
                    Rectangle().strokeBorder(ink,lineWidth:1.4)
                    Rectangle().fill(ink).frame(width:6,height:thumb)
                        .offset(x:2,y:2 + (h-thumb-4)*CGFloat(max(0,page.cursor-2))/CGFloat(max(1,page.rows.count-3)))
                }.frame(width:10)
                }
                }
            }
        }.foregroundStyle(ink)
        .task(id:key) {
            frontLyrics = nil
            guard let key, let server, let song = player.track else { return }
            let reply = try? await server.get("getLyricsBySongId",["id":song.id])
            guard !Task.isCancelled, let lyrics = reply?.lyricsList?.preferred else { return }
            frontLyrics = (key, lyrics)
        }
    }
    func silver(_ v:Double) -> Color { Color(red:v,green:v+0.02,blue:v+0.035) }
    var wheel: some View {
        GeometryReader { geo in
            let d = min(geo.size.width,geo.size.height)
            ZStack {
                WheelFace().colorMultiply(Finish.tint(wheelTint,dark:dark))
                Button { feedback.press(); if pages.count > 1 { pages.removeLast() } } label: { WheelMark(kind:.menu) }
                    .offset(y:-d*0.447).accessibilityLabel("Menu")
                HoldButton(action:{ feedback.press(); player.skip(-1) },
                           hold:{ feedback.press(); player.beginScrub(-1) },
                           release:{ player.stopScrub() }) { WheelMark(kind:.previous) }
                    .offset(x:-d*0.447).accessibilityLabel("Previous")
                HoldButton(action:{ feedback.press(); player.skip(1) },
                           hold:{ feedback.press(); player.beginScrub(1) },
                           release:{ player.stopScrub() }) { WheelMark(kind:.next) }
                    .offset(x:d*0.447).accessibilityLabel("Next")
                Button { feedback.press(); player.toggle() } label: { WheelMark(kind:.playPause) }
                    .offset(y:d*0.447).accessibilityLabel("Play or pause")
                HoldButton(action:{ feedback.press(); select(page.cursor) },
                           hold:{
                               if player.radio && page.action == "playing" {
                                   feedback.press(); radioPanel = .identify; return
                               }
                               guard let target = toolsTarget() else { return }
                               feedback.press()
                               toolsFor = target
                           }) {
                    Circle().fill(.linearGradient(colors:[.white,Color(white:0.94),Color(white:0.86),Color(white:0.75)],startPoint:.topTrailing,endPoint:.bottomLeading))
                        .overlay(Circle().strokeBorder(.white.opacity(0.75),lineWidth:1.1))
                        .overlay(Circle().stroke(Color(white:0.62),lineWidth:0.95))
                        .frame(width:d*0.278,height:d*0.278)
                        .shadow(color:.white,radius:1,y:1)
                        .colorMultiply(Finish.tint(wheelTint,dark:dark))
                }.accessibilityLabel("Select")
                    .accessibilityValue(Text(verbatim: wheelValue))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: adjustWheel(1)
                        case .decrement: adjustWheel(-1)
                        @unknown default: break
                        }
                    }
                    .accessibilityActions {
                        if player.radio && page.action == "playing" {
                            Button("Identify or save song") { radioPanel = .identify }
                        } else if let song = toolsTarget() {
                            Button("Track tools") { toolsFor = song }
                        } else if page.action == "radio", page.rows.indices.contains(page.cursor) {
                            let id = page.rows[page.cursor].id
                            if page.stations.contains(where:{ $0.id == id }) {
                                Button(radioFavorites.isFavorite(id) ? "Remove from favorites" : "Add to favorites") {
                                    toggleRadioFavorite(id)
                                }
                            }
                        }
                    }
            }.frame(width:d,height:d).foregroundStyle(Color(red:0.62,green:0.63,blue:0.66)).font(.system(size:12,weight:.bold,design:.rounded))
            .background(FeedbackSurface(feedback:feedback))
            .simultaneousGesture(DragGesture(minimumDistance:6).onChanged { v in
                let x = v.location.x-d/2, y = v.location.y-d/2
                guard hypot(x,y)>d*0.21 else { angle = nil; return }
                let a = Double(atan2(y,x))
                guard let old = angle else { feedback.prepare(); angle = a; return }
                let delta = atan2(sin(a-old),cos(a-old))
                if abs(delta) > Double(Options.number("wheel",26))/100 {
                    angle = a
                    let step = delta > 0 ? 1 : -1
                    adjustWheel(step)
                }
            }.onEnded { _ in angle = nil })
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }.aspectRatio(1,contentMode:.fit)
    }
    private var wheelValue: String {
        if page.action == "playing" {
            return NSLocalizedString("Volume",comment:"") + " " + Double(player.outputVolume).formatted(.percent.precision(.fractionLength(0)))
        }
        guard page.rows.indices.contains(page.cursor) else { return "" }
        let item = page.rows[page.cursor]
        if page.action == "songs", let detail = page.subtitle(item) { return item.label + ", " + detail }
        return page.action == "menu" ? NSLocalizedString(item.label,comment:"") : item.label
    }

    private func adjustWheel(_ step: Int) {
        if page.action == "playing" {
            let before = player.outputVolume
            player.outputVolume = min(20,max(0,(before * 20).rounded() + Float(step))) / 20
            volumeUntil = Date().addingTimeInterval(1.5)
            if player.outputVolume != before { feedback.tick() }
        } else {
            let next = max(0,min(page.rows.count-1,page.cursor+step))
            if next != page.cursor {
                pages[pages.count-1].cursor = next
                feedback.tick()
            } else if !page.rows.isEmpty {
                feedback.edge()
            }
        }
    }
    func toolsTarget() -> Record? {
        if page.action == "playing" { return player.radio ? nil : player.track }
        guard page.rows.indices.contains(page.cursor) else { return nil }
        let item = page.rows[page.cursor]
        let canOpenTools = item.resultType == "Song" || (page.action == "songs" && item.resultType != "More")
        return canOpenTools ? item : nil
    }
    func now() {
        guard player.track != nil else { player.issue = "Choose a song first."; return }
        if page.action != "playing" { pages.append(Page(title:"Now playing",rows:[],action:"playing")) }
    }
    func select(_ i:Int) {
        if page.action == "playing" { player.toggle(); return }
        guard page.rows.indices.contains(i) else { return }
        pages[pages.count-1].cursor = i
        let row = page.rows[i]
        switch page.action {
        case "radio":
            if row.id == "radio:saved" { radioPanel = .saved; return }
            if page.radioFolder == .root, let folder = RadioFolder.folders(page.stations,recent:stationHistory,showAll:showAllRadio).first(where:{ $0.id == row.id }) {
                pages.append(Page.radio(page.stations,folder:folder,favorites:radioFavorites.ids,recent:stationHistory,showAll:showAllRadio))
                return
            }
            guard let server,let station=page.playableStations.first(where:{$0.id==row.id}) else { return }
            do { try player.station(station,server,list:page.playableStations); now() }
            catch { player.issue = error.localizedDescription }
        case "menu": openItem(row.label)
        case "artists": fetch("getArtist",row.label,["id":row.id])
        case "genres": fetch("getAlbumList2",row.label,["type":"byGenre","genre":row.id,"size":"500"])
        case "albums": fetch("getAlbum",row.label,["id":row.id])
        case "lists": fetch("getPlaylist",row.label,["id":row.id])
        case "songs","results":
            if row.resultType == "Artist" { fetch("getArtist",row.label,["id":row.id]); return }
            if row.resultType == "Album" { fetch("getAlbum",row.label,["id":row.id]); return }
            guard let server else { return }
            let songs = page.rows.filter { $0.resultType == nil || $0.resultType == "Song" }
            player.start(songs,page.action == "results" ? i - (page.rows.count - songs.count) : i,server)
            now()
        default: break
        }
    }

    func applyFavorite(_ id:String,_ stamp:String?) {
        player.sessionPlays[id]?.starred = stamp
        for index in player.queue.indices where player.queue[index].id == id {
            player.queue[index].starred = stamp
        }
        if player.track?.id == id { player.track?.starred = stamp }
        for p in pages.indices where ["songs","results"].contains(pages[p].action) {
            for i in pages[p].rows.indices where pages[p].rows[i].id == id {
                pages[p].rows[i].starred = stamp
            }
        }
    }

    func collectionTarget(for item:Record) -> CollectionScope? {
        guard !item.id.isEmpty else { return nil }
        if page.action == "albums" || item.resultType == "Album" { return .album(id:item.id,name:item.label) }
        if page.action == "artists" || item.resultType == "Artist" { return .artist(id:item.id,name:item.label) }
        return nil
    }
    func startDownload(_ request:CollectionScope) {
        guard let server else { return }
        feedback.press()
        Task {
            do { _ = try await Media.shared.download(server,request) }
            catch { player.issue = error.localizedDescription }
        }
    }

    func toggleRadioFavorite(_ id:String) {
        radioFavorites.toggle(id)
    }

    private var stationHistory:[String] { server.map { RadioFolder.history($0.scope) } ?? [] }
    func refreshRadioPages() {
        for p in pages.indices where pages[p].action == "radio" {
            let current = pages[p].rows.indices.contains(pages[p].cursor) ? pages[p].rows[pages[p].cursor].id : nil
            let sorted = radioFavorites.sorted(pages[p].stations)
            let previous = pages[p].cursor
            pages[p] = Page.radio(sorted,folder:pages[p].radioFolder,favorites:radioFavorites.ids,recent:stationHistory,showAll:showAllRadio)
            if let current, let index = pages[p].rows.firstIndex(where:{ $0.id == current }) { pages[p].cursor = index }
            else { pages[p].cursor = min(previous,max(0,pages[p].rows.count-1)) }
        }
    }

    func toggleFavorite(_ song:Record) {
        guard let server, !busy else { return }
        busy = true
        let adding = song.starred == nil
        Task {
            defer { busy = false }
            do {
                _ = try await server.get(adding ? "star" : "unstar",["id":song.id])
                let stamp = adding ? ISO8601DateFormatter().string(from:Date()) : nil
                applyFavorite(song.id,stamp)
            } catch { player.issue = error.localizedDescription }
        }
    }

    func searchLibrary() {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        fetch("search3",term,["query":term,"artistCount":"15","albumCount":"25","songCount":"100"])
    }

    func openItem(_ item:String) {
        switch item {
        case "Library": break
        case "Browse":
            pages.append(Self.menu(item,["Artists","Albums","Songs","Genres"] + (server?.isDemo == true ? [] : ["Downloads"]) + ["Recently added","Recently played","Most played","Shuffle songs"] + (server?.isDemo == false && !offline ? ["Explore"] : [])))
        case "Explore": explore = true
        case "Favorites": pages.append(Self.menu(item,["Favorite songs","Favorite albums","Favorite artists"]))
        case "Karaoke": karaoke = true
        case "AirPlay": showAirPlay = true
        case "Settings": preferences = true
        case "Track tools":
            if player.radio { preferences = true } else { toolsFor = player.track }
        case "Disconnect":
            player.reset(); Transfers.shared.stopAll(); server?.endDemo(); libraryPosition = LibraryPosition(); prefsRevision += 1; player.librarySource = nil; self.server = nil; query = ""; pages = [pages[0]]; source = "Library"
            do { try Vault.clear(); SavedHosts.clear() }
            catch { player.issue = "Disconnected, but Keychain couldn’t remove the saved login (\((error as NSError).code)). It may return on restart." }
        case "Now playing":
            if player.radio { now(); return }
            guard player.track != nil else { player.issue = "Choose a song or use Browse → Shuffle songs."; return }
            pages.append(Self.menu(item,["Player","Track tools","Play queue","Shuffle songs"]))
        case "Player": now()
        case "Play queue":
            guard !player.queue.isEmpty else { player.issue = "Choose a song first."; return }
            pages.append(Page(title:item,rows:player.queue,action:"songs",cursor:player.index))
        default:
            guard server != nil else { signingIn = true; return }
            if item == "Recently added" || item == "Recently played" {
                fetch("recentSongs",item,["type":item == "Recently played" ? "recent":"newest"])
                return
            }
            let types = ["Albums":"alphabeticalByName","Most played":"frequent"]
            if let type = types[item] { fetch("getAlbumList2",item,["type":type,"size":"500"]); return }
            switch item {
            case "Radio": fetch("getInternetRadioStations",item)
            case "Downloads":
                guard let server else { return }
                let files = Media.shared.permanentSongs(server)
                if files.isEmpty { player.reportIssue("Press and hold a song in the library, then choose Download original.",title:"No downloads yet",icon:"arrow.down.circle") }
                else { pages.append(Page(title:item,rows:files,action:"songs")) }
            case "Artists": fetch("getArtists",item)
            case "Genres": fetch("getGenres",item)
            case "Songs": fetch("search3",item,["query":""])
            case "Playlists": fetch("getPlaylists",item)
            case "Favorite songs","Favorite albums","Favorite artists": fetch("getStarred2",item)
            case "Shuffle songs":
                if player.track == nil && !player.shuffle { fetch("getRandomSongs",item,["size":"50"]) }
                else { player.setShuffle(!player.shuffle) }
            case "Search": searching = true
            default: break
            }
        }
    }
    func fetch(_ method:String,_ title:String,_ args:[String:String] = [:]) {
        guard let server else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if method == "getInternetRadioStations" {
                    radioFavorites.use(server)
                    let stations = radioFavorites.sorted(try await server.radioStations())
                    guard self.server?.scope == server.scope else { return }
                    guard !stations.isEmpty else { player.reportIssue("Add a station on Navidrome to listen here.",title:"No radio stations",icon:"antenna.radiowaves.left.and.right"); return }
                    pages.append(Page.radio(stations,recent:stationHistory,showAll:showAllRadio))
                    return
                }
                if method == "recentSongs" {
                    let played = args["type"] == "recent"
                    var tracks = try await server.recentSongs(played:played)
                    if played { tracks = Server.orderedSongs(Array(player.sessionPlays.values) + tracks,played:true) }
                    guard !tracks.isEmpty else { player.reportIssue(played ? "Play a song to start your history." : "Add songs to your Navidrome library.",title:played ? "Nothing played yet" : "No new songs",icon:"clock"); return }
                    pages.append(Page(title:title,rows:tracks,action:"songs"))
                    return
                }
                if method == "search3", args["query"] == "" {
                    let tracks = try await server.allSongs().sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
                    guard self.server?.scope == server.scope else { return }
                    guard !tracks.isEmpty else { throw ConnectionIssue("No songs available.") }
                    pages.append(Page(title:title,rows:tracks,action:"songs"))
                    return
                }
                let r = try await server.get(method,args)
                guard self.server?.scope == server.scope else { return }
                var action = "songs"
                var rows: [Record] = []
                switch method {
                case "ping": player.issue = "Connected to Navidrome."; return
                case "getArtists": action = "artists"; rows = r.artistRows.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
                case "getArtist": action = "albums"; rows = r.artist?.album ?? []
                case "getGenres": action = "genres"; rows = r.genreRows
                case "getAlbumList2":
                    action = "albums"
                    rows = r.albumList2?.album ?? []
                    while rows.count > 0 && rows.count % 500 == 0 {
                        var next = args
                        next["offset"] = String(rows.count)
                        let more = try await server.get(method,next).albumList2?.album ?? []
                        guard !more.isEmpty, more.first?.id != rows.first?.id else { break }
                        rows += more
                    }
                case "getPlaylists": action = "lists"; rows = r.playlists?.playlist ?? []
                case "getPlaylist": rows = r.playlist?.entry ?? []
                case "getAlbum": rows = r.album?.song ?? []
                case "getStarred2":
                    if title == "Favorite albums" { action = "albums"; rows = r.starred2?.album ?? [] }
                    else if title == "Favorite artists" { action = "artists"; rows = r.starred2?.artist ?? [] }
                    else { rows = r.starred2?.song ?? [] }
                case "search3": action = "results"; rows = r.searchRows
                default: rows = r.randomSongs?.song ?? []
                }
                guard !rows.isEmpty else {
                    if method == "getStarred2" {
                        pages.append(Page(title:NSLocalizedString(title,comment:""),rows:[],action:"emptyFavorites"))
                    } else if method == "getPlaylist" || method == "getPlaylists" {
                        pages.append(Page(title:title,rows:[],action:method == "getPlaylist" ? "emptyPlaylist":"emptyLists"))
                    } else { player.reportIssue(title == "Most played" ? "Play songs to build your listening history." : method == "search3" && args["query"] != "" ? "Try another song, artist or album." : "No items are available in this collection.",title:title,icon:"music.note.list") }
                    return
                }
                if method == "getRandomSongs" { player.setShuffle(true); player.start(rows,0,server); now() }
                else { pages.append(Page(title:title,rows:rows,action:action)) }
            } catch { player.issue = error.localizedDescription }
        }
    }
}


private struct BatteryGauge: View {
    @ViewState private var level: Float = -1
    @ViewState private var charging = false
    private func refresh() {
        level = UIDevice.current.batteryLevel
        charging = UIDevice.current.batteryState == .charging
    }
    var body: some View {
        HStack(spacing:1) {
            ForEach(0..<5,id:\.self) { i in
                Rectangle().frame(width:3,height:8)
                    .opacity(Float(i) < level * 5 ? 1:0.12)
            }
        }.padding(1).border(.primary.opacity(0.7))
            .overlay(alignment:.trailing) { Rectangle().frame(width:2,height:5).offset(x:2) }
            .overlay {
                if level < 0 { Text("?").font(.system(size:10,weight:.bold)) }
                else if charging { Image(systemName:"bolt.fill").font(.system(size:10)).foregroundStyle(.yellow).shadow(radius:1) }
            }
            .accessibilityLabel(level < 0 ? "Battery unavailable" : "Battery \(Int(level * 100)) percent" + (charging ? ", charging" : ""))
            .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true; refresh() }
            .onDisappear { UIDevice.current.isBatteryMonitoringEnabled = false }
            .onReceive(NotificationCenter.default.publisher(for:UIDevice.batteryLevelDidChangeNotification)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for:UIDevice.batteryStateDidChangeNotification)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in refresh() }
    }
}

enum SavedHosts {
    static var list:[String] { Options.store.stringArray(forKey:"recentHosts") ?? [] }
    static func remember(_ s:Server) {
        guard !s.isDemo else {return}
        Options.store.set(Array(([s.address] + list.filter{$0 != s.address}).prefix(5)),forKey:"recentHosts")
    }
    static func clear(){ Options.store.removeObject(forKey:"recentHosts") }
}

struct OfflineShelf: View {
    @State private var karaoke = false
    @ObservedObject var player:Player
    let server:Server
    @AppStorage("localPlayback") var offline = true
    @State private var query = ""
    var body:some View {
        NavigationStack {
            List {
                Toggle("Offline mode",isOn:$offline)
                Button { karaoke = true } label: { Label("Karaoke",systemImage:"music.mic") }
                    .fullScreenCover(isPresented:$karaoke) { KaraokeRoom(player:player,server:server) }
                LocalTracks(server:server,player:player,query:query) {}
            }
            .navigationTitle("Downloads")
            .searchable(text:$query)
            .safeAreaInset(edge:.bottom) {
                if let song = player.track {
                    HStack(spacing:18) {
                        Text(song.label).font(.headline).lineLimit(1)
                        Spacer()
                        Button { player.skip(-1) } label:{Image(systemName:"backward.fill").frame(width:44,height:44)}
                        Button { player.toggle() } label:{Image(systemName:player.playing ? "pause.fill":"play.fill").frame(width:44,height:44)}
                        Button { player.skip(1) } label:{Image(systemName:"forward.fill").frame(width:44,height:44)}
                    }.font(.title2).padding().background(.regularMaterial)
                }
            }

        }
    }
}

struct LocalTracks:View {
    let server:Server
    @ObservedObject var player:Player
    var query = ""
    var onPlay:() -> Void
    @ObservedObject private var media = Media.shared
    @State private var saved:[Record] = []
    @State private var cached:[Record] = []
    @State private var problem = ""
    private func matches(_ song:Record) -> Bool {
        query.isEmpty || (song.label+" "+song.credit).localizedCaseInsensitiveContains(query)
    }
    var body:some View {
        Group {
            section("Downloaded",saved.filter(matches),false)
            section("Cached",cached.filter(matches),true)
        }
        .task(id:server.scope+String(media.revision)) {
            let source = server, store = media
            let lists = await Task.detached(priority:.userInitiated) {
                let songs = store.offlineSongs(source)
                let permanent = Set(store.permanentSongs(source).map(\.id))
                return (songs.filter { permanent.contains($0.id) },songs.filter { !permanent.contains($0.id) })
            }.value
            if !Task.isCancelled { (saved,cached) = lists }
        }
        .alert("Downloads",isPresented:Binding(get:{!problem.isEmpty},set:{_ in problem = ""})) { Button("OK") {} } message: { Text(problem) }
    }
    private func section(_ title:String,_ rows:[Record],_ temporary:Bool) -> some View {
        Section {
            if rows.isEmpty { Text(query.isEmpty ? "No songs here yet." : "No matches").foregroundStyle(.secondary) }
            ForEach(Array(rows.enumerated()),id:\.element.id) { index,song in
                HStack {
                    Button { player.start(rows,index,server); onPlay() } label: {
                        VStack(alignment:.leading) {
                            Text(song.label).font(.headline)
                            Text(song.credit).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if temporary {
                        Button("Keep offline") {
                            do { try media.keep(server,song) } catch { problem = error.localizedDescription }
                        }.buttonStyle(.bordered).font(.caption)
                    } else if media.isKept(server,song) && !media.saved(server,song) {
                        Text("Kept").font(.caption).foregroundStyle(.secondary)
                    }
                }.swipeActions(allowsFullSwipe:false) {
                    if !temporary {
                        Button("Remove",role:.destructive) {
                            do {
                                if media.saved(server,song) { try media.remove(server,song) }
                                else { try media.unkeep(server,song) }
                            } catch { problem = error.localizedDescription }
                        }
                    }
                }
            }
        } header: { Text(title+" · "+String(rows.count)) } footer: {
            if temporary { Text("Temporary copies may be cleared. Keep offline saves a copy at its current quality.") }
        }
    }
}
