import AVFoundation
import Combine

@MainActor final class KaraokeSession: ObservableObject {
    let audio = AVPlayer()
    let mic = KaraokeMic()
    @Published var song:Record?
    @Published var collection=KaraokeCollection()
    @Published var completed:KaraokeRun?
    private var library:Server?
    private var restoring=false
    func restoreQueue(_ songs:[Record],_ server:Server) {
        guard library?.scope != server.scope else {return}
        library=server
        collection=KaraokeCollection.load(server)
        let map=Dictionary(songs.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
        restoring=true
        queue=collection.queue.compactMap{map[$0]}
        restoring=false
    }
    func favorite(_ song:Record,_ server:Server) {
        if !collection.favorites.insert(song.id).inserted {collection.favorites.remove(song.id)}
        collection.save(server)
    }
    @Published var queue:[Record] = [] {
        didSet {
            if let library,!restoring {
                collection.queue=queue.map(\.id)
                collection.save(library)
            }
        }
    }
    private func complete(_ song:Record,_ source:Server) {
        if library == nil { collection=KaraokeCollection.load(source) }
        let run=KaraokeRun(song:song,score:score,split:split)
        completed=run
        collection.record(run)
        collection.save(source)
    }
    @Published var lines:[SingingLine] = []
    @Published var duet = false {
        didSet {
            if oldValue != duet {
                if !duet && mic.split { mic.stop() }
                resetScore()
            }
        }
    }
    @Published var assignments:[Int:Singer] = [:]
    @Published var seconds = 0.0
    @Published var duration = 0.0
    @Published var playing = false
    @Published var loading = false
    @Published var lyricsLoading = false
    private var autoStart = false
    private var seekID = UUID()
    @Published var finished = false
    @Published var error = ""
    @Published var packWarning = false
    @Published private(set) var preparation:KaraokePreparation?
    private var decision:AsyncStream<Bool>.Continuation?

    // A choice belongs to the current load only, including when a queue advances.
    func answerRemoval(_ remove:Bool) {
        guard preparation == .ask, let decision else { return }
        self.decision = nil
        preparation = nil
        decision.yield(remove)
        decision.finish()
    }

    private func askForRemoval() async -> Bool {
        let (answers,reply) = AsyncStream<Bool>.makeStream()
        decision = reply
        preparation = .ask
        for await answer in answers { return answer }
        return false
    }

    var originalVolume:Float {
        get { 1-reduction }
        set { reduction = 1-max(0,min(1,newValue)) }
    }
    @Published var speed:Float = 1 {
        didSet { if playing && !loading { audio.rate = speed } }
    }
    @Published var musicVolume:Float = 1 {
        didSet { audio.volume = max(0,min(1,musicVolume)) }
    }
    @Published var speakerBoost:Float = 0.45 {
        didSet { applyBoost(mic.running && mic.speaker) }
    }
    private var routeObserver:AnyCancellable?
    private func applyBoost(_ active:Bool) {
        if let item = audio.currentItem { PodSetSpeakerBoost(item,active ? speakerBoost : 0) }
    }
    private var preparedReduction:Float = 1
    private var centerReduction:Float = 0
    @Published var reduction:Float = 0 {
        didSet {
            if hasStems { preparedReduction = reduction } else { centerReduction = reduction }
            updateMix()
        }
    }
    @Published var stereo = false
    @Published var reference = [Double]()
    @Published var score = SingingScore()
    @Published var timing = 0.0
    func adjustTiming(_ value:Double) {
        timing=value
        guard let song,let server,!server.isDemo else {return}
        KaraokeFolder.storeAdjustment(value,song,server)
        if KaraokeFolder.options(server)?.timing == true {
            Task { _ = await KaraokeFolder.shared.opened(song,server:server) }
        }
    }
    @Published var loopStart:Double?
    @Published var loopEnd:Double?
    @Published private(set) var hasStems = false
    private var voice:AVCompositionTrack?
    private var offset = 0.0
    private var loader:Task<Void,Never>?
    private var textTask:Task<Void,Never>?
    private var seeking = false
    private var generation = UUID()
    private var server:Server?
    private var end:AnyCancellable?
    private var splitObserver:AnyCancellable?

    init() {
        routeObserver = mic.$running.combineLatest(mic.$speaker)
            .map { $0 && $1 }.removeDuplicates().sink { [weak self] in self?.applyBoost($0) }
        splitObserver = mic.$split.removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self, !self.finished else { return }
            self.resetScore()
        }
    }
    @Published var result = ""
    var split:Bool { duet && mic.split }
    var lyricTime:Double { seconds*1000 + offset + timing }
    var current:Int? { SingingLine.current(lines,at:lyricTime) }
    var timed:Bool { lines.contains { $0.start != nil } }
    var canScore:Bool { !reference.isEmpty }
    var countdown:Int? {
        guard playing, let first = lines.first?.start else { return nil }
        let wait = first-lyricTime
        return wait > 0 && wait <= 5000 ? Int(ceil(wait/1000)) : nil
    }
    func part(_ index:Int) -> Singer {
        guard lines.indices.contains(index) else { return .both }
        return assignments[index] ?? lines[index].part
    }
    func jumpToLine(_ index:Int) {
        guard lines.indices.contains(index),let t = lines[index].start else { return }
        seek((t-offset-timing)/1000)
    }
    func resetScore() { score = SingingScore(); result = ""; completed=nil }
    func clearLoop() { loopStart = nil; loopEnd = nil }
    func markLoop() {
        if let start = loopStart {
            if loopEnd != nil { clearLoop() }
            else if seconds >= start+1 { loopEnd = seconds; seek(start) }
        } else { loopStart = seconds }
    }

    func refreshLyrics(_ record:Record,_ source:Server) {
        let token=generation
        textTask?.cancel()
        textTask=Task { [weak self] in
            guard let lyrics=await KaraokeFolder.shared.opened(record,server:source),
                  let self,!Task.isCancelled,generation==token,song?.id==record.id else {return}
            lyricsLoading=false
            timing=KaraokeFolder.adjustment(record,source)
            offset=lyrics.offset ?? 0
            lines=SingingLine.lines(lyrics)
        }
    }

    func select(_ record:Record, on source:Server, player:Player, original:Bool = false) {
        if player.playing { player.toggle() }
        stopSong()
        server = source
        song = record
        seconds = 0
        duration = max(0,record.duration ?? 0)
        lines = []
        assignments = [:]
        timing = KaraokeFolder.adjustment(record,source)
        offset = 0
        finished = false
        result = ""
        error = ""
        packWarning = false
        preparation = nil
        loading = true
        autoStart = true
        lyricsLoading = true
        resetScore()
        let token = generation
        textTask = Task { [weak self] in
            let lyrics = await KaraokeFiles.lyrics(record,server:source)
            guard let self, !Task.isCancelled, self.generation == token else { return }
            if let lyrics {
                self.lyricsLoading = false
                self.offset = lyrics.offset ?? 0
                self.lines = SingingLine.lines(lyrics)
            }
            let saved = await KaraokeFolder.shared.opened(record,server:source)
            guard !Task.isCancelled, self.generation == token else {return}
            self.lyricsLoading = false
            self.timing = KaraokeFolder.adjustment(record,source)
            if let saved {
                self.offset = saved.offset ?? 0
                self.lines = SingingLine.lines(saved)
            }
        }
        loader = Task { [weak self] in
            guard let self else { return }
            do {
                var ready:AVPlayerItem?
                if !original && !source.isDemo {
                    var available = KaraokeAI.cached(record,server:source)
                    if available == nil {
                        available = await KaraokeFolder.shared.restore(record,server:source)
                        try Task.checkCancellation()
                    }
                    if let pair = available {
                        do {
                            ready = try await attach(pair,token:token)
                            packWarning = false
                        } catch { if !Task.isCancelled { packWarning = true } }
                    } else if KaraokeAI.asksBeforePreparing, (record.duration ?? 0) <= 600 {
                        packWarning = false
                        let approved = await askForRemoval()
                        try Task.checkCancellation()
                        guard generation == token else { return }
                        if approved {
                            do {
                                let pair = try await KaraokeAI.prepare(record,server:source) { [weak self] step in
                                    Task { @MainActor in
                                        guard let self, self.generation == token, self.loading else { return }
                                        self.preparation = step
                                    }
                                }
                                Task { await KaraokeFolder.shared.saveAudio(record,server:source) }
                                ready = try await attach(pair,token:token)
                            } catch { if !Task.isCancelled { packWarning = true } }
                        }
                    }
                }
                try Task.checkCancellation()
                if ready == nil {
                    let item = try await Media.shared.playbackItem(source,record)
                    await SoundControl.apply(item,meterOnly:true)
                    ready = item
                }
                guard let item = ready,!Task.isCancelled,generation == token else { return }
                if autoStart && !mic.running {
                    if #available(iOS 27, *) {
                        let session = AVAudioSession.sharedInstance()
                        if session.category != .playback { try session.setCategory(.playback) }
                        _ = try await session.activate(options:[])
                        guard !Task.isCancelled, generation == token else { return }
                    } else { try player.activateSession() }
                }
                item.audioTimePitchAlgorithm = .timeDomain
                audio.replaceCurrentItem(with:item)
                reduction = hasStems ? preparedReduction : centerReduction
                applyBoost(mic.running && mic.speaker)
                end = NotificationCenter.default.publisher(for:AVPlayerItem.didPlayToEndTimeNotification,object:item)
                    .receive(on:DispatchQueue.main).sink { [weak self] _ in
                        guard let self,self.generation == token, self.playing else { return }
                        if let a = self.loopStart,self.loopEnd != nil {
                            self.seek(a); self.resume()
                        } else {
                            self.complete(record,source)
                            if !self.queue.isEmpty { self.next(player);return }
                            self.playing = false; self.finished = true
                            self.seconds = self.duration
                            self.result = self.score.summary(split:self.split)
                            self.mic.stop()
                        }
                    }
                loading = false
                preparation = nil
                if autoStart { resume() }
            } catch {
                if !Task.isCancelled { fail() }
            }
        }
    }

    private func attach(_ pair:(KaraokeFiles.Pack,URL),token:UUID) async throws -> AVPlayerItem {
        let (pack,folder) = pair
        let (item,lead) = try await KaraokeFiles.composition(folder)
        await SoundControl.apply(item,meterOnly:true)
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        voice = lead
        hasStems = true
        if pack.pitch.filter({ $0 > 0 }).count >= 5 { reference = pack.pitch }
        return item
    }

    private func fail() {
        loading = false
        pause()
        mic.stop()
        error = "Couldn’t play this track."
    }
    private func updateMix() {
        guard let item = audio.currentItem else { return }
        if let voice {
            let parameters = AVMutableAudioMixInputParameters(track:voice)
            parameters.setVolume(1-reduction,at:.zero)
            let mix = AVMutableAudioMix()
            let backing = item.audioMix?.inputParameters.filter { $0.trackID != voice.trackID } ?? []
            mix.inputParameters = [parameters] + backing
            item.audioMix = mix
        } else {
            stereo = PodReduceCenter(item,reduction)
        }
    }
    func next(_ player:Player) {
        guard let server, !queue.isEmpty else { return }
        select(queue.removeFirst(),on:server,player:player)
    }
    func seek(_ target:Double) {
        guard !loading, duration > 0, target.isFinite else { return }
        let token = generation
        seeking = true
        let request = UUID()
        seekID = request
        seconds = min(duration,max(0,target))
        finished = false
        audio.seek(to:CMTime(seconds:seconds,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token,self.seekID == request else { return }
                self.seeking = false
            }
        }
    }
    func pause() { autoStart = false; audio.pause(); playing = false }
    func resume() {
        guard audio.currentItem != nil, error.isEmpty else { return }
        if finished { resetScore(); seek(0) }
        audio.playImmediately(atRate:speed)
        playing = true
    }
    func tick() {
        guard let item = audio.currentItem, !seeking, !loading, error.isEmpty else { return }
        if item.status == .failed { fail(); return }
        let time = audio.currentTime().seconds
        if !stereo && !hasStems { stereo = PodReduceCenter(item,reduction) }
        if item.duration.seconds.isFinite, item.duration.seconds > 0 { duration = item.duration.seconds }
        guard playing, time.isFinite, time >= 0 else { return }
        if let a = loopStart, let b = loopEnd, time >= b { seek(a); return }
        seconds = time
        let bin = Int(time*10)
        if mic.fresh, audio.rate > 0, reference.indices.contains(bin) {
            let singer = timed ? (current.map(part) ?? .both) : .both
            score.record(bin:bin,target:reference[bin],voices:mic.readings,part:singer,split:split)
        }
    }
    private func stopSong() {
        generation = UUID()
        loader?.cancel()
        decision?.finish()
        decision = nil
        preparation = nil
        textTask?.cancel()
        end = nil
        pause()
        audio.replaceCurrentItem(with:nil)
        voice = nil
        hasStems = false
        stereo = false
        reference = []
        clearLoop()
        seeking = false
    }
    func close() {
        stopSong()
        mic.stop()
        song = nil
    }
}
