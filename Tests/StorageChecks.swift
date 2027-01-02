import XCTest
import AVFoundation
@testable import OpenPod

final class StorageChecks:XCTestCase {
    func testMonitorFeedback() {
        let rate = 48000.0
        func frequency(_ hz:Double,_ amplitude:Double) -> Double {
            let frame = (0..<2048).map { Float(amplitude*sin(2*Double.pi*hz*Double($0)/rate)) }
            return FeedbackGuard.tone(frame,rate:rate)
        }
        var guardrail = FeedbackGuard()
        let whistle = frequency(2460,0.2)
        XCTAssertEqual(whistle,2460,accuracy:2)
        XCTAssertFalse(guardrail.triggered(whistle))
        XCTAssertTrue(guardrail.triggered(whistle))
        XCTAssertFalse(guardrail.triggered(frequency(220,0.4)))
        XCTAssertFalse(guardrail.triggered(frequency(1700,0.01)))
        XCTAssertFalse(guardrail.triggered(frequency(1000,0.2)))
        XCTAssertFalse(guardrail.triggered(frequency(1500,0.2)))
        XCTAssertFalse(guardrail.triggered(frequency(2000,0.2)))
        XCTAssertFalse(guardrail.triggered(0))
    }

    @MainActor func testMonitorMixControls() {
        let session = KaraokeSession()
        XCTAssertFalse(session.mic.monitoring)
        session.musicVolume = 0.6
        session.mic.voiceVolume = 0.7
        session.mic.reverb = 0.4
        session.mic.setMonitoring(true)
        XCTAssertFalse(session.mic.monitoring)
        XCTAssertEqual(session.audio.volume,0.6,accuracy:0.01)
        session.musicVolume = 0
        XCTAssertEqual(session.audio.volume,0)
        XCTAssertEqual(session.mic.voiceVolume,0.7)
        session.mic.stop()
        XCTAssertFalse(session.mic.running)
        XCTAssertFalse(session.mic.monitoring)
    }

    // Feed the production monitor graph directly. Manual rendering never opens a microphone.
    func testMonitorRender() throws {
        func render(_ volume:Float,_ reverb:Float,_ speaker:Bool = true,
                    channels:AVAudioChannelCount = 1, amplitude:Float = 0.04) throws -> (peak:Float,tail:Float) {
            let engine = AVAudioEngine()
            let source = AVAudioPlayerNode()
            engine.attach(source)
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:48000,channels:channels))
            let output = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:48000,channels:2))
            try engine.enableManualRenderingMode(.offline,format:output,maximumFrameCount:256)
            let path = try VocalMonitor(engine:engine,source:source,format:format)
            path.set(level:volume,reverb:reverb,speaker:speaker,echoCancelled:true)
            let pulse = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:4800))
            pulse.frameLength = 4800
            let data = try XCTUnwrap(pulse.floatChannelData)
            for i in 0..<4800 {
                data[0][i] = amplitude * Float(sin(2 * Double.pi * 440 * Double(i)/48000))
                if channels == 2 { data[1][i] = 0 }
            }
            source.scheduleBuffer(pulse)
            engine.prepare()
            try engine.start()
            source.play()
            defer { source.stop(); engine.stop() }
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:output,frameCapacity:256))
            var peak:Float = 0, tail:Float = 0
            for block in 0..<90 {
                let status = try engine.renderOffline(256,to:buffer)
                guard status == .success else { XCTFail("Offline rendering failed"); break }
                let samples = try XCTUnwrap(buffer.floatChannelData)
                for i in 0..<Int(buffer.frameLength) {
                    let value = abs(samples[0][i])
                    XCTAssertTrue(value.isFinite)
                    peak = max(peak,value)
                    if block > 38 { tail = max(tail,value) }
                }
            }
            return (peak,tail)
        }
        let muted = try render(0,0)
        let low = try render(0.25,0)
        let dry = try render(0.8,0)
        let wet = try render(0.8,1)
        let stereo = try render(0.5,0,false,channels:2)
        let loud = try render(1,0,amplitude:0.95)
        print("Monitor peaks",muted,low,dry,wet,stereo,loud)
        XCTAssertEqual(muted.peak,0,accuracy:0.0001)
        XCTAssertGreaterThan(low.peak,0.001)
        XCTAssertGreaterThan(dry.peak,low.peak*1.5)
        XCTAssertGreaterThan(wet.tail,dry.tail+0.00001)
        XCTAssertGreaterThan(stereo.peak,0.001)
        XCTAssertLessThan(loud.peak,0.55)
    }

    func testKaraokePitch() {
        for rate in [44100.0,48000.0] {
            for hz in [110.0,220.0,440.0,660.0] {
                let samples = (0..<2048).map { Float(0.3*sin(2*Double.pi*hz*Double($0)/rate)) }
                let input = VocalReading.measure(samples,rate:rate)
                XCTAssertEqual(input.frequency,hz,accuracy:hz*0.03)
                XCTAssertGreaterThan(input.level,0.2)
                if hz == 440 { XCTAssertEqual(input.note,"A4") }
            }
        }
        let silence = VocalReading.measure(Array(repeating:0,count:2048),rate:48000)
        XCTAssertEqual(silence.frequency,0)
        XCTAssertEqual(silence.level,0)
    }

    func testKaraokeScoring() {
        let voices = [VocalReading(frequency:220),VocalReading(frequency:330)]
        var shared = SingingScore(), split = SingingScore()
        for bin in 0..<18 {
            let part:Singer = bin < 6 ? .a : bin < 12 ? .b : .both
            for _ in 0..<2 {
                shared.record(bin:bin,target:440,voices:voices,part:part,split:false)
                split.record(bin:bin,target:440,voices:voices,part:part,split:true)
            }
        }
        XCTAssertEqual(shared.samples,[18,0])
        XCTAssertNil(shared.percent(1))
        XCTAssertEqual(shared.summary(split:false),"100%")
        XCTAssertEqual(split.samples,[12,12])
        XCTAssertEqual(split.percent(0),100)
        XCTAssertEqual(split.percent(1),0)
        split.record(bin:20,target:0,voices:voices,part:.both,split:true)
        XCTAssertEqual(split.samples,[12,12])
    }

    func testKaraokeAvailability() {
        typealias Status = KaraokeFiles.Availability
        XCTAssertEqual(Status(nil),.missing)
        XCTAssertEqual(Status(.init(line:[])),.missing)
        XCTAssertEqual(Status(.init(line:[.init(value:"   ",start:0)])),.missing)
        XCTAssertEqual(Status(.init(line:[.init(value:"[Instrumental]",start:0)])),.missing)
        XCTAssertEqual(Status(.init(line:[.init(value:"Example")])),.plain)
        XCTAssertEqual(Status(.init(line:[.init(value:"Example",start:0)])),.timed)
    }

    func testKaraokeLyrics() throws {
        let payload = #"""
        {"structuredLyrics":[{"line":[{"value":"plain text"}]},{
          "agents":[{"id":"one","role":"main"},{"id":"two","role":"main"}],
          "line":[{"value":"hé 🌙","start":100},{"value":"next","start":900}],
          "cueLine":[{"index":0,"agentId":"two","value":"hé 🌙","start":100,"cue":[
            {"start":100,"end":300,"byteStart":0,"byteEnd":2},
            {"start":300,"end":700,"byteStart":4,"byteEnd":7},
            {"start":700,"end":800,"byteStart":5,"byteEnd":8}]}]}]}
        """#
        let list = try JSONDecoder().decode(Reply.LyricsList.self,from:Data(payload.utf8))
        let lines = SingingLine.lines(try XCTUnwrap(list.singingVersion))
        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(first.part,.b)
        XCTAssertNil(SingingLine.current(lines,at:99))
        XCTAssertEqual(SingingLine.current(lines,at:900),1)
        XCTAssertEqual(first.text[try XCTUnwrap(first.highlight(at:100))],"hé")
        XCTAssertEqual(first.text[try XCTUnwrap(first.highlight(at:300))],"🌙")
        XCTAssertNil(first.highlight(at:710))
        XCTAssertNil(first.highlight(at:810))
        let demo = SingingLine.lines(KaraokeFiles.demo)
        XCTAssertEqual(demo.prefix(3).map(\.part),[.a,.b,.a])
    }

    @MainActor func testKaraokeLoop() {
        let session = KaraokeSession()
        session.duration = 24
        session.seconds = 5
        session.markLoop()
        session.seconds = 5.2
        session.markLoop()
        XCTAssertNil(session.loopEnd)
        session.seconds = 10
        session.markLoop()
        XCTAssertEqual(session.loopEnd,10)
        XCTAssertEqual(session.seconds,5)
        session.markLoop()
        XCTAssertNil(session.loopStart)
        session.close()
    }

    @MainActor func testKaraokeAsksBeforeProcessing() async throws {
        let server = try Server("https://karaoke.invalid","prompt","fixture")
        let defaults = Options.store
        let offline = defaults.object(forKey:"localPlayback")
        let ai = defaults.object(forKey:"karaokeAI")
        defaults.set(true,forKey:"localPlayback")
        defaults.removeObject(forKey:"karaokeAI")
        defer {
            defaults.set(offline,forKey:"localPlayback")
            defaults.set(ai,forKey:"karaokeAI")
        }
        let player = Player()
        let session = KaraokeSession()
        let demo = DemoLibrary.tracks[0]
        let source = DemoLibrary.audio(demo.id)
        var song = Record(id:UUID().uuidString,title:"Test source",duration:demo.duration)
        song.suffix = source.pathExtension
        let file = Media.shared.file(server,song,false)
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:source,to:file)
        defer { session.close(); try? FileManager.default.removeItem(at:file) }
        session.select(song,on:server,player:player)
        for _ in 0..<80 where session.preparation != .ask && session.loading {
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertEqual(session.preparation,.ask)
        XCTAssertNil(session.audio.currentItem)
        XCTAssertNil(KaraokeAI.cached(song,server:server))
        session.answerRemoval(false)
        for _ in 0..<50 where session.loading { try await Task.sleep(for:.milliseconds(100)) }
        XCTAssertNotNil(session.audio.currentItem)
        XCTAssertFalse(session.hasStems)
        XCTAssertNil(KaraokeAI.cached(song,server:server))
        session.queue = [song]
        session.next(player)
        for _ in 0..<80 where session.preparation != .ask && session.loading {
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertEqual(session.preparation,.ask)
        session.close()
        session.answerRemoval(true)
        XCTAssertNil(session.preparation)
        XCTAssertNil(session.audio.currentItem)
        defaults.set(false,forKey:"karaokeAI")
        session.select(song,on:server,player:player)
        for _ in 0..<50 where session.loading { try await Task.sleep(for:.milliseconds(100)) }
        XCTAssertNil(session.preparation)
        XCTAssertNotNil(session.audio.currentItem)
        XCTAssertFalse(session.hasStems)
        XCTAssertNil(KaraokeAI.cached(song,server:server))
    }

    func testWordAlignment() throws {
        let lyric=Reply.Lyrics(line:[.init(value:"Red light blue night again",start:91000)])
        let alphabet=Array("-|ETAONIHSRDLUMWCFGYPBVK'XJQZ")
        var frames=[Float]()
        for letter in "RED|LIGHT|BLUE|NIGHT|AGAIN" {
            for symbol in ["-" as Character,letter,"-"] {
                var block = [Float](repeating:-16,count:29)
                block[try XCTUnwrap(alphabet.firstIndex(of:symbol))]=0
                frames+=block
            }
        }
        let result=try KaraokeAlignment.align(lyric,frames)
        XCTAssertTrue(result.reliable)
        XCTAssertEqual(result.words,5)
        let line=try XCTUnwrap(SingingLine.lines(result.lyrics).first)
        XCTAssertEqual(line.start,20)
        XCTAssertEqual(line.cues[1].byteStart,4)
        XCTAssertEqual(line.cues[1].byteEnd,8)
        XCTAssertEqual(line.cues[1].start,260)
        let empty=try KaraokeAlignment.align(lyric,[Float](repeating:-15,count:frames.count))
        XCTAssertFalse(empty.reliable)
    }

    @MainActor func testGeneratedWordSync() async throws {
        let fm=FileManager.default
        let server=try Server("https://timing.invalid",UUID().uuidString,"fixture")
        let folder=URL.documentsDirectory.appendingPathComponent(UUID().uuidString)
        let track=Record(id:UUID().uuidString,title:"Fixture",album:"Demo",duration:30)
        let url=KaraokeFiles.lyricURL(track,server)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let original=Reply.Lyrics(line:[.init(value:"Demo text",start:12000)])
        try JSONEncoder().encode(original).write(to:url)
        let root=KaraokeFolder.correctionRoot(server)
        let store=KaraokeFolder.shared
        defer {
            KaraokeFolder.set(nil,for:server)
            for path in [root,folder,url.deletingLastPathComponent()] {try? fm.removeItem(at:path)}
        }
        var config=try await store.connect(folder,server:server)
        KaraokeFolder.storeAdjustment(1000,track,server)
        let result=try await store.accept(KaraokeFiles.demo,song:track,server:server)
        XCTAssertEqual(KaraokeFolder.adjustment(track,server),0)
        KaraokeFolder.storeAdjustment(100,track,server)
        XCTAssertEqual(KaraokeFolder.adjustment(track,server),100)
        XCTAssertEqual(result,.local)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:folder.path).isEmpty)
        config.lyrics=true
        config.audio=false
        KaraokeFolder.set(config,for:server)
        try await store.sync(server)
        let dir=folder.appendingPathComponent(KaraokeFolder.albumName(track,server)).appendingPathComponent(KaraokeFolder.itemName(track))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:dir.path),["Lyrics.json"])
        try fm.removeItem(at:root)
        try JSONEncoder().encode(original).write(to:url)
        let imported=await store.opened(track,server:server)
        XCTAssertEqual(imported?.cueLine?.first?.start,3000)
        XCTAssertEqual(try JSONDecoder().decode(Reply.Lyrics.self,from:Data(contentsOf:url)).line?.first?.start,12000)
        var changed=KaraokeFiles.demo
        changed.cueLine?[0].start=3200
        let saved=try await store.accept(changed,song:track,server:server)
        XCTAssertEqual(saved,.synced)
        try fm.removeItem(at:root)
        _=await store.opened(track,server:server)
        KaraokeFolder.set(nil,for:server)
        let local=await store.opened(track,server:server)
        XCTAssertEqual(local?.cueLine?.first?.start,3200)
    }

    func testKaraokeModelCatalog() throws {
        let catalog = try XCTUnwrap(KaraokeModelCatalog.bundled)
        XCTAssertEqual(catalog.schema,1)
        for asset in KaraokeModelAsset.allCases {
            let item = try XCTUnwrap(catalog.models[asset.id])
            XCTAssertEqual(asset.github(item.version).host,"github.com")
            XCTAssertTrue(asset.github(item.version).path.hasPrefix("/gruenwelt/open-pod/releases/download/"))
            XCTAssertFalse(item.compatible(with:item))
            func changed(_ parts:[KaraokeModelCatalog.Part]) -> KaraokeModelCatalog.Release {
                .init(version:item.version+1,size:item.size,sha256:item.sha256,upstream:item.upstream,files:parts)
            }
            XCTAssertTrue(changed(item.files).compatible(with:item))
            XCTAssertFalse(changed([]).compatible(with:item))
            var parts=item.files
            let first=try XCTUnwrap(parts.first)
            parts[0] = .init(path:"../bad",size:first.size,offset:first.offset,sha256:first.sha256)
            XCTAssertFalse(changed(parts).compatible(with:item))
            parts[0] = .init(path:first.path,size:Int.max,offset:first.offset,sha256:first.sha256)
            XCTAssertFalse(changed(parts).compatible(with:item))
            let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {try? FileManager.default.removeItem(at:temp)}
            try Data("bad".utf8).write(to:temp)
            XCTAssertThrowsError(try item.unpack(temp,to:temp.deletingLastPathComponent()))
            XCTAssertThrowsError(try KaraokeModelCatalog.Release.verify(temp,size:3,hash:item.sha256))
        }
    }

    func testKaraokeRequiredModels() {
        let song = Record(id:UUID().uuidString)
        // The discovery badge can lag a Files sync or an eviction in either direction.
        for badge in [true,false] {
            let mic = KaraokeAction(song:song,timing:false,ready:badge,timed:false)
            XCTAssertEqual(mic.requiredModels(hasPair:false),[.vocals])
            XCTAssertEqual(mic.requiredModels(hasPair:true),[])
            for timed in [true,false] {
                let clock = KaraokeAction(song:song,timing:true,ready:badge,timed:timed)
                XCTAssertEqual(clock.requiredModels(hasPair:true),[.timing])
                XCTAssertEqual(clock.requiredModels(hasPair:false),[.vocals,.timing])
            }
        }
        XCTAssertNotEqual(KaraokeModelAsset.vocals.root,KaraokeModelAsset.timing.root)
    }

    func testPartialAlignment() throws {
        // Optional private recording fixture. Reuse 29-label Core ML probabilities.
        let dir=URL.documentsDirectory.appendingPathComponent("PartialFixture")
        try XCTSkipUnless(FileManager.default.fileExists(atPath:dir.path),"Optional partial-match recording")
        let data=try Data(contentsOf:dir.appendingPathComponent("reference.json"))
        let source=try JSONDecoder().decode(Reply.Lyrics.self,from:data)
        let raw=try Data(contentsOf:dir.appendingPathComponent("scores"))
        let scores=raw.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        let full=try KaraokeAlignment.align(source,scores)
        XCTAssertFalse(full.reliable)
        let result=try KaraokeAlignment.preview(source,scores)
        let original=SingingLine.lines(source)
        let review=SingingLine.lines(result.lyrics)
        XCTAssertEqual(result.lyrics.offset,source.offset)
        XCTAssertEqual(original.count,review.count)
        XCTAssertFalse(result.changedLines.isEmpty)
        XCTAssertLessThan(result.changedLines.count,original.count)
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys]
        for (i,pair) in zip(original,review).enumerated() {
            let (before,after)=pair
            XCTAssertEqual(before.id,after.id)
            XCTAssertEqual(before.part,after.part)
            XCTAssertTrue(before.text==after.text)
            if result.changedLines.contains(i) {
                XCTAssertTrue(full.strongLines.contains(i))
                XCTAssertEqual(before.cues.count,after.cues.count)
                for (a,b) in zip(before.cues,after.cues) {
                    XCTAssertEqual(a.byteStart,b.byteStart)
                    XCTAssertEqual(a.byteEnd,b.byteEnd)
                    XCTAssertLessThanOrEqual(abs(try XCTUnwrap(a.start) - XCTUnwrap(b.start)),500)
                    XCTAssertGreaterThan(try XCTUnwrap(b.end),try XCTUnwrap(b.start))
                }
            } else {
                XCTAssertEqual(before.start,after.start)
                XCTAssertEqual(before.end,after.end)
                XCTAssertEqual(try encoder.encode(before.cues),try encoder.encode(after.cues))
            }
        }
        let plain=Reply.Lyrics(line:original.map{.init(value:$0.text)})
        XCTAssertThrowsError(try KaraokeAlignment.preview(plain,scores))
        let silent=[Float](repeating:-15,count:scores.count)
        XCTAssertThrowsError(try KaraokeAlignment.preview(source,silent))
    }

    func testLocalTimingModel() async throws {
        guard #available(iOS 18,*) else {throw XCTSkip("Requires iOS 18")}
        let dir=URL.documentsDirectory.appendingPathComponent("AlignmentFixture")
        try XCTSkipUnless(FileManager.default.fileExists(atPath:dir.path),"Optional local audio fixture")
        let reference=try JSONDecoder().decode(Reply.Lyrics.self,from:Data(contentsOf:dir.appendingPathComponent("reference.json")))
        let lines=SingingLine.lines(reference)
        let plain=Reply.Lyrics(line:lines.map { .init(value:$0.text) })
        try KaraokeTiming.validate(plain)
        let result=try await KaraokeTiming.run(plain,voice:dir.appendingPathComponent("voice.m4a"),model:dir.appendingPathComponent("Wav2Vec2CTC.mlmodelc")) {_ in}
        var errors=[Double]()
        for (generated,ref) in zip(SingingLine.lines(result.lyrics),lines) {
            for cue in generated.cues {
                if let original=ref.cues.first(where:{$0.byteStart==cue.byteStart})?.start, let start=cue.start {errors.append(abs(original-start))}
            }
        }
        XCTAssertGreaterThan(errors.count,100)
        XCTAssertLessThan(errors.sorted()[errors.count/2],200)
        print("Aligned",errors.count,"words, median difference",errors.sorted()[errors.count/2],"ms")
    }


    @MainActor func testKaraokeFolderSync() async throws {
        let fm = FileManager.default
        let server = try Server("https://karaoke.invalid",UUID().uuidString,"fixture")
        let other = try Server(server.address,UUID().uuidString,"fixture")
        let service = KaraokeFolder.shared
        let folder = URL.documentsDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let track = Record(id:UUID().uuidString,title:"A / test",artist:"../artist",album:"../Album : Name",duration:2,albumId:"first",size:123)
        let stage = KaraokeAI.root(server).appendingPathComponent(".partial")
        let info = KaraokeFiles.Pack(id:KaraokeAI.key(track),duration:2,pitch:Array(repeating:0,count:20),sourceBytes:123)
        try fm.createDirectory(at:stage,withIntermediateDirectories:true)
        let lyric = KaraokeFiles.lyricURL(track,server)
        defer {
            KaraokeFolder.set(nil,for:server)
            KaraokeFolder.set(nil,for:other)
            try? fm.removeItem(at:folder)
            try? fm.removeItem(at:lyric.deletingLastPathComponent())
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:44100,channels:2))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:88200))
        silence.frameLength=88200
        for c in 0...1 { silence.floatChannelData![c].update(repeating:0,count:88200) }
        for stem in ["music","voice"] {
            let file = try AVAudioFile(forWriting:stage.appendingPathComponent(stem+".m4a"),settings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:44100,AVNumberOfChannelsKey:2,AVEncoderBitRateKey:192000])
            try file.write(from:silence)
        }
        let (_,local) = try KaraokeAI.install(track,server:server,pack:info,stems:stage)
        try JSONEncoder().encode(KaraokeFiles.demo).write(to:lyric)
        KaraokeFolder.storeAdjustment(300,track,server)
        let album = KaraokeFolder.albumName(track,server)
        XCTAssertFalse(album.contains("/"))
        XCTAssertFalse(album.contains(":"))
        XCTAssertTrue(album.contains("Album"))
        let root = folder.appendingPathComponent(album)
        let second = Record(id:"second",title:track.title,artist:"Guest",album:track.album,albumId:track.albumId)
        XCTAssertEqual(album,KaraokeFolder.albumName(second,server))
        XCTAssertNotEqual(KaraokeFolder.itemName(track),KaraokeFolder.itemName(second))
        var different = second
        different.albumId = "second"
        XCTAssertNotEqual(album,KaraokeFolder.albumName(different,server))
        different.album = nil
        XCTAssertTrue(KaraokeFolder.albumName(different,server).hasPrefix("Unknown Album"))
        XCTAssertFalse(KaraokeFolder.itemName(track).contains("/"))
        let dir = root.appendingPathComponent(KaraokeFolder.itemName(track))
        await service.saveAudio(track,server:server)
        XCTAssertFalse(fm.fileExists(atPath:root.path))
        var config = try await service.connect(folder,server:server)
        XCTAssertTrue(config.audio && !config.lyrics && !config.timing)
        try await service.sync(server)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:folder.path),[album])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:root.path),[KaraokeFolder.itemName(track)])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:dir.path),["Audio"])
        let visible = await service.available([track],server:server)
        XCTAssertTrue(visible.contains(track.id))
        _ = try await service.connect(folder,server:other)
        let invisible = await service.available([track],server:other)
        XCTAssertTrue(invisible.isEmpty)
        config.audio=false
        config.timing=true
        KaraokeFolder.set(config,for:server)
        try await service.sync(server)
        XCTAssertTrue(fm.fileExists(atPath:dir.appendingPathComponent("Timing.json").path))
        XCTAssertFalse(fm.fileExists(atPath:dir.appendingPathComponent("Lyrics.json").path))
        let disabled = await service.restore(track,server:server)
        XCTAssertNil(disabled)
        config.lyrics=true
        config.audio=true
        KaraokeFolder.set(config,for:server)
        try await service.sync(server)
        try fm.removeItem(at:local)
        try fm.removeItem(at:lyric)
        let restored = await service.restore(track,server:server)
        if let (_,cache) = restored {
            let (item,_) = try await KaraokeFiles.composition(cache)
            let tracks = try await item.asset.loadTracks(withMediaType:.audio)
            XCTAssertEqual(tracks.count,2)
        }
        XCTAssertEqual(restored?.0.id,info.id)
        let statuses = await service.lyricStatuses([track],server:server)
        XCTAssertEqual(statuses[track.id],.words)
        let words = await service.opened(track,server:server)
        XCTAssertEqual(KaraokeFiles.Availability(words),.words)
        XCTAssertEqual(KaraokeFolder.adjustment(track,server),300)
        let moved = folder.appendingPathComponent("temporarily-missing")
        try fm.moveItem(at:root,to:moved)
        let absent = await service.restore(track,server:server)
        XCTAssertNil(absent)
        XCTAssertNotNil(KaraokeAI.cached(track,server:server))
        try fm.moveItem(at:moved,to:root)
        try fm.removeItem(at:local)
        try fm.removeItem(at:dir.appendingPathComponent("Audio/Vocals.m4a"))
        let invalid = await service.restore(track,server:server)
        XCTAssertNil(invalid)
        XCTAssertNil(KaraokeAI.cached(track,server:server))
        KaraokeFolder.set(nil,for:server)
        XCTAssertTrue(fm.fileExists(atPath:dir.appendingPathComponent("Lyrics.json").path))
    }

    @MainActor func testKaraokeDeviceSeparation() async throws {
        let inputs = URL.documentsDirectory.appendingPathComponent("MDXFixture")
        let fm = FileManager.default
        try XCTSkipUnless(fm.fileExists(atPath:inputs.path) && fm.fileExists(atPath:KaraokeModel.package.path),
                          "Supply the offline model and the private test excerpts")
        let server = try Server("https://karaoke.invalid","local-ml","fixture")
        let other = try Server("https://karaoke.invalid","another-user","fixture")
        let offline = Options.store.object(forKey:"localPlayback")
        let ai = Options.store.object(forKey:"karaokeAI")
        Options.store.set(true,forKey:"localPlayback")
        Options.store.set(true,forKey:"karaokeAI")
        defer {
            Options.store.set(offline,forKey:"localPlayback")
            Options.store.set(ai,forKey:"karaokeAI")
        }
        let player = Player()
        for name in ["01.flac","03.mp3","10.flac"] {
            var song = Record(id:UUID().uuidString,title:"Fixture",duration:18)
            song.suffix = (name as NSString).pathExtension
            let src = inputs.appendingPathComponent(name)
            song.size = Int64(try XCTUnwrap(src.resourceValues(forKeys:[.fileSizeKey]).fileSize))
            let file = Media.shared.file(server,song,false)
            try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.copyItem(at:src,to:file)
            defer { try? fm.removeItem(at:file) }
            XCTAssertNil(KaraokeAI.cached(song,server:server))
            let preparation = KaraokeSession()
            preparation.select(song,on:server,player:player)
            for _ in 0..<50 where preparation.preparation != .ask { try await Task.sleep(for:.milliseconds(100)) }
            XCTAssertEqual(preparation.preparation,.ask)
            XCTAssertNil(KaraokeAI.cached(song,server:server))
            preparation.answerRemoval(true)
            for _ in 0..<1200 where preparation.loading { try await Task.sleep(for:.milliseconds(100)) }
            XCTAssertTrue(preparation.hasStems)
            preparation.close()
            let (pack,dir) = try XCTUnwrap(KaraokeAI.cached(song,server:server))
            defer { try? fm.removeItem(at:dir) }
            XCTAssertTrue(pack.matches(song))
            XCTAssertEqual(pack.duration,18,accuracy:0.5)
            XCTAssertTrue(pack.pitch.contains { $0 > 0 })
            XCTAssertNil(KaraokeAI.cached(song,server:other))
            var changed = song
            changed.size = 10
            XCTAssertNil(KaraokeAI.cached(changed,server:server))
            let records = await KaraokeAI.records(server)
            XCTAssertTrue(records.contains(where:{$0.id == song.id}))
            try fm.removeItem(at:file)
            let cached = try await KaraokeAI.prepare(song,server:server) { _ in XCTFail("Cache miss") }
            XCTAssertEqual(cached.0.id,pack.id)
            let session = KaraokeSession()
            defer { session.close() }
            session.select(song,on:server,player:player)
            for _ in 0..<80 {
                try await Task.sleep(for:.milliseconds(100))
                session.tick()
                if session.seconds > 0.1 { break }
            }
            XCTAssertTrue(session.hasStems)
            XCTAssertGreaterThan(session.seconds,0.1)
            XCTAssertEqual(session.originalVolume,0)
            session.originalVolume = 0.73
            let channel = try XCTUnwrap(session.audio.currentItem?.audioMix?.inputParameters.first { $0.audioTapProcessor == nil })
            var volume:Float = 0
            XCTAssertTrue(channel.getVolumeRamp(for:.zero,startVolume:&volume,endVolume:nil,timeRange:nil))
            XCTAssertEqual(volume,0.73,accuracy:0.01)
            session.close()
            try fm.removeItem(at:dir.appendingPathComponent("voice.m4a"))
            XCTAssertNil(KaraokeAI.cached(song,server:server))
        }
    }

    @MainActor func testVirtualServer() async throws {
        let demo = Server.demo
        let songs = try await demo.allSongs()
        XCTAssertEqual(songs.count,3)
        for song in songs {
            let url = Media.shared.stream(demo,song)
            XCTAssertTrue(url.isFileURL)
            let playable = try await AVURLAsset(url:url).load(.isPlayable)
            XCTAssertTrue(playable)
        }
        let stations = try await demo.radioStations()
        let station = try XCTUnwrap(stations.first)
        XCTAssertEqual(URL(string:station.streamUrl)?.scheme,"openpod-demo")
        XCTAssertNotNil(ArtworkLoader.shared.cached(station.record,on:demo))
        XCTAssertEqual(demo.url("ping").scheme,"about")
        let search = try await demo.get("search3",["query":"Glass"])
        XCTAssertEqual(search.searchResult3?.song?.map(\.label),["Sea Glass"])
    }
    func testLayoutMigration() {
        let defaults = UserDefaults.standard
        let key = "contemporaryLibrary"
        let old = defaults.object(forKey:key)
        defer { defaults.set(old,forKey:key) }
        defaults.removeObject(forKey:key)
        XCTAssertEqual(LibraryLayout.initial,.contemporary)
        defaults.set(true,forKey:key)
        XCTAssertEqual(LibraryLayout.initial,.reimagined)
        defaults.set(false,forKey:key)
        XCTAssertEqual(LibraryLayout.initial,.classic)
    }
    func testInsideNavigation() {
        XCTAssertEqual(InsideTab.visible(source:"Navidrome",showingHome:true),.home)
        XCTAssertEqual(InsideTab.visible(source:"Radio",showingHome:false),.radio)
        for key in ["Navidrome","Favorites","Recently Played","Recently Added","Most Played","Downloads","Queue","list:1"] {
            XCTAssertEqual(InsideTab.visible(source:key,showingHome:false),.library,key)
        }
    }
    func testDiscoveryRows() {
        let songs = (0..<652).map { Record(id:String($0),artist:"Artist "+String($0%12),album:"Album",albumId:String($0/10)) }
        let seed = UUID()
        let rows = LibraryLayout.discovery(songs,seed:seed)
        XCTAssertEqual(rows.artists.count,12)
        XCTAssertEqual(Set(rows.albums.compactMap(\.albumId)).count,24)
        XCTAssertEqual(rows.albums.map(\.id),LibraryLayout.discovery(songs,seed:seed).albums.map(\.id))
        XCTAssertNotEqual(rows.albums.map(\.id),LibraryLayout.discovery(songs,seed:UUID()).albums.map(\.id))
        XCTAssertTrue(LibraryLayout.discovery([],seed:seed).artists.isEmpty)
    }
    func testRecentTracksKeepSongsFromSameAlbum() {
        let songs = (1...26).map { day in
            Record(id:String(day),album:"Album",created:String(format:"2026-01-%02dT12:00:00Z",day))
        }
        let history = ["1","2","99"].map { Record(id:$0,played:"2026-02-01T10:00:00Z") }
        let rows = LibraryLayout.recentTracks(songs,history:history)
        XCTAssertEqual(Set(rows.played.map(\.id)),["1","2"])
        XCTAssertEqual(rows.added.map(\.id), (3...26).reversed().map(String.init))
    }
    func testShortcutLookup() throws {
        let stations = ["Barba Radio", "Barba Radio Deutschpop"]
        XCTAssertEqual(try ShortcutLookup.match(stations,"barba radio") { $0 }, stations[0])
        XCTAssertEqual(try ShortcutLookup.match(stations,"Deutschpop") { $0 }, stations[1])
        XCTAssertThrowsError(try ShortcutLookup.match(stations,"Barba") { $0 })
        XCTAssertThrowsError(try ShortcutLookup.match(stations,"missing") { $0 })
        XCTAssertEqual(try ShortcutLookup.match(["Golden Hour"],"golden hour") { $0 }, "Golden Hour")
    }
    func testStationCapture() throws {
        let sample = StationSample()
        let url = try XCTUnwrap(URL(string:"https://example.invalid/radio"))
        let first = sample.begin(url)
        let second = sample.begin(url)
        defer { sample.end(second) }
        sample.append(Data([0]),first)
        XCTAssertTrue(sample.snapshot(second).isEmpty)
        let tour = try XCTUnwrap(Bundle.main.url(forResource:"Tour",withExtension:"bundle"))
        let audio = try Data(contentsOf:tour.appendingPathComponent("demo-1.mp3"))
        sample.append(Data(audio.dropFirst(1739).prefix(250000)),second)
        let decoded = try XCTUnwrap(PodDecodeRadio(sample.snapshot(second)))
        XCTAssertGreaterThanOrEqual(decoded.frameLength,96000)
        sample.end(second)
        XCTAssertNil(sample.token(for:url))
        XCTAssertTrue(sample.snapshot(second).isEmpty)
    }

    @MainActor func testDeliveryAndBackup() async throws {
        let s = try Server("https://fixture.invalid",UUID().uuidString,"fixture"), m = Media.shared, p = Options.store
        let tracks = try await Server.demo.allSongs()
        let song = try XCTUnwrap(tracks.first { !m.saved(s,$0) && !FileManager.default.fileExists(atPath:m.file(s,$0,true).path) })
        let keys = ["cacheAudio","waitForCache","localPlayback"]
        let previous = keys.map { p.object(forKey:$0) }
        let temp = m.file(s,song,true)
        defer {
            for (key,value) in zip(keys,previous) { p.set(value,forKey:key) }
            try? m.remove(s,song)
            try? FileManager.default.removeItem(at:temp)
            try? FileManager.default.removeItem(at:temp.deletingPathExtension().appendingPathExtension("json"))
        }
        for key in keys { p.set(false,forKey:key) }
        XCTAssertEqual(m.stream(s,song).scheme,"https")
        p.set(true,forKey:"cacheAudio")
        p.set(true,forKey:"waitForCache")
        try FileManager.default.createDirectory(at:temp.deletingLastPathComponent(),withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:DemoLibrary.audio(song.id),to:temp)
        let item = try await m.playbackItem(s,song)
        XCTAssertEqual((item.asset as? AVURLAsset)?.url,temp)
        let playable = try await item.asset.load(.isPlayable)
        XCTAssertTrue(playable)
        p.set(false,forKey:"waitForCache")
        XCTAssertEqual(m.stream(s,song),temp)
        p.set(false,forKey:"cacheAudio")
        XCTAssertFalse(m.stream(s,song).isFileURL)
        try m.keep(s,song)
        defer { try? m.unkeep(s,song) }
        XCTAssertEqual(m.stream(s,song),m.kept(s,song))
        XCTAssertTrue(m.keptSongs(s).contains { $0.id == song.id })
        XCTAssertFalse(m.saved(s,song))
        try m.unkeep(s,song)
        let original = m.file(s,song,false)
        try FileManager.default.copyItem(at:temp,to:original)
        try JSONEncoder().encode(song).write(to:original.deletingPathExtension().appendingPathExtension("json"))
        XCTAssertEqual(m.stream(s,song),original)
        XCTAssertTrue(try Data(contentsOf:original) == Data(contentsOf:temp))
        let doc = try PersonalDocument(server:s,player:Player.shared)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with:doc.data) as? [String:Any])
        let files = try XCTUnwrap(json["downloads"] as? [[String:Any]])
        XCTAssertTrue(files.contains { $0["file"] as? String == original.lastPathComponent })
        XCTAssertFalse(String(decoding:doc.data,as:UTF8.self).contains(Server.demoAddress))
    }
}

final class CloudChecks:XCTestCase {
    @MainActor func testSend() async throws {try await transfer("send")}
    @MainActor func testReceive() async throws {try await transfer("receive")}
    @MainActor private func transfer(_ role:String) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["POD_CLOUD_TEST"] == role)
        let server = try Server("https://example.invalid","sync-check-11c","unused")
        let radio = RadioFavorites.shared
        let cloud = NSUbiquitousKeyValueStore.default
        radio.use(server)
        radio.setSync(true)
        defer { radio.setSync(false);radio.use(nil) }
        guard radio.syncing else { XCTFail(radio.warning);return }
        if role == "send" {
            if !radio.ids.contains("qa11") { radio.toggle("qa11") }
            radio.save(RadioSong(title:"QA11",artist:"Demo",station:"QA11"))
            cloud.synchronize()
            try await Task.sleep(for:.seconds(12))
        } else {
            for _ in 0..<45 {
                if radio.ids.contains("qa11") && radio.songs.contains(where:{$0.title == "QA11"}) {
                    radio.setSync(false)
                    cloud.removeObject(forKey:"radio.v1."+server.scope)
                    cloud.synchronize()
                    return
                }
                try await Task.sleep(for:.seconds(2))
            }
            XCTFail("No cross-device arrival within 90 seconds")
        }
    }
}

extension StorageChecks {
    func testSongColumns() {
        for names in [["Song","Artist"],["Song","Time","Artist","Album"],["Song","Time","Artist","Album","Genre"]] {
            for width:CGFloat in [180,360,760] {
                let model=SongColumns(names:names,width:width)
                let sizes=model.widths(Data())
                for i in 0..<(names.count-1) {
                    for delta:CGFloat in [-900,15,900] {
                        let moved=model.moved(sizes,at:i,by:delta)
                        XCTAssertEqual(moved.reduce(0,+),width,accuracy:0.001)
                        let restored=model.widths(model.encode(moved))
                        for j in names.indices {
                            XCTAssertGreaterThanOrEqual(moved[j]+0.001,model.minimum[j])
                            XCTAssertEqual(restored[j],moved[j],accuracy:0.001)
                        }
                    }
                }
            }
        }
    }
}

extension StorageChecks {
    func testRadioGrouping() {
        let stations = ["DE_One","US_Two","Three"].map { Reply.Radio(id:$0,name:$0,streamUrl:"") }
        let folders = RadioFolder.folders(stations)
        XCTAssertTrue(folders.contains(.country("DE")))
        XCTAssertTrue(folders.contains(.country("US")))
        XCTAssertEqual(RadioFolder.root.stations(in:stations,favorites:[]).map(\.id),["Three"])
        XCTAssertEqual(RadioFolder.folders(stations,recent:["Three"],showAll:true),[.recent,.favorites])
        XCTAssertEqual(RadioFolder.root.stations(in:stations,favorites:[],showAll:true).map(\.id),stations.map(\.id))
        XCTAssertEqual(RadioFolder.favorites.stations(in:stations,favorites:["DE_One"],showAll:true).map(\.id),["DE_One"])
    }
}

extension StorageChecks {
    func testRadioDirectory() throws {
        let request=BrowserStation.request(name:"a & b",country:"DE",tag:"pop",offset:0)
        let url=try XCTUnwrap(request.url)
        XCTAssertEqual(url.host,"all.api.radio-browser.info")
        XCTAssertNil(request.value(forHTTPHeaderField:"Authorization"))
        let fields=try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems)
        XCTAssertEqual(fields.first { $0.name=="name" }?.value,"a & b")
        XCTAssertEqual(fields.first { $0.name=="countrycode" }?.value,"DE")
        let data=Data(#"{"stationuuid":"123","name":"Example","url":"https://example.org/live","url_resolved":"https://example.org/2","countrycode":"DE","homepage":"https://example.org"}"#.utf8)
        let item=try JSONDecoder().decode(BrowserStation.self,from:data)
        XCTAssertEqual(item.draft?.name,"DE_Example")
        XCTAssertTrue(item.exists(in:["https://example.org/2"]))
        XCTAssertFalse(item.exists(in:[]))
        XCTAssertNil(BrowserStation.web("file:///example"))
        XCTAssertNil(BrowserStation.web("https://user:pass@example.org"))
    }
}

extension StorageChecks {
    @MainActor func testStationPreview() async throws {
        let player=Player.shared
        let queue=player.queue.map(\.id)
        let track=player.track?.id
        let revision=player.historyRevision
        let preview=StationPreview()
        defer { preview.stop() }
        let url=DemoLibrary.audio(DemoLibrary.tracks[0].id)
        preview.play(id:"first",urls:[url],player:player)
        for _ in 0..<40 where preview.buffering { try await Task.sleep(for:.milliseconds(100)) }
        XCTAssertEqual(preview.current,"first")
        XCTAssertFalse(preview.buffering)
        XCTAssertNil(preview.error)
        preview.play(id:"second",urls:[url],player:player)
        XCTAssertEqual(preview.current,"second")
        preview.stop()
        XCTAssertNil(preview.current)
        XCTAssertFalse(preview.buffering)
        XCTAssertEqual(player.queue.map(\.id),queue)
        XCTAssertEqual(player.track?.id,track)
        XCTAssertEqual(player.historyRevision,revision)
    }
}

extension StorageChecks {
    func testDirectoryFilters() throws {
        var filters=StationFilters()
        filters.countryName="Germany"; filters.region="Bavaria"; filters.language="german"
        filters.exactCountry=true; filters.exactName=true; filters.exactRegion=true
        filters.exactLanguage=true; filters.exactTag=true
        filters.tags="pop, jazz, "; filters.codec="AAC+"; filters.minimum="96"; filters.maximum="320"
        filters.https="true"; filters.extended="false"; filters.geo="true"
        filters.latitude="48,1";filters.longitude="11.5";filters.distance="12.5"
        filters.order="clicktrend";filters.reverse=false;filters.hideBroken=false
        XCTAssertNil(filters.validation)
        let request=BrowserStation.request(name:"Demo",country:"US",tag:"music",offset:40,filters:filters)
        let url=try XCTUnwrap(request.url)
        XCTAssertTrue(url.absoluteString.contains("AAC%2B"))
        let pairs=try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems)
        let values=Dictionary(uniqueKeysWithValues:pairs.map { ($0.name,$0.value ?? "") })
        XCTAssertNil(values["countrycode"])
        for key in ["nameExact","countryExact","languageExact","tagExact","stateExact","has_geo_info","is_https"] { XCTAssertEqual(values[key],"true") }
        XCTAssertEqual(values["tagList"],"pop,jazz")
        XCTAssertEqual(values["geo_distance"],"12500.0")
        XCTAssertEqual(values["order"],"clicktrend")
        XCTAssertEqual(values["offset"],"40")
        XCTAssertEqual(values["hidebroken"],"false")
        filters.latitude="91"; XCTAssertNotNil(filters.validation)
        filters.latitude="50";filters.maximum="64";XCTAssertNotNil(filters.validation)
        filters=StationFilters()
        XCTAssertNil(filters.parameters["geo_lat"])
        XCTAssertNil(filters.parameters["is_https"])
    }
}

extension StorageChecks {
    func testRecentSelectionIsBoundedAndDeterministic() {
        let inputs = (1...30).map { day in
            Record(id:String(day),created:String(format:"2026-03-%02dT12:00:00Z",day))
        }
        let newest = Server.recentlyAdded(inputs + [inputs[29],Record(id:"undated")])
        XCTAssertEqual(newest.map(\.id),(7...30).reversed().map(String.init))
        let sameDate = inputs.map { Record(id:$0.id,created:inputs[0].created) }
        XCTAssertEqual(Server.recentlyAdded(sameDate).map(\.id),Server.recentlyAdded(sameDate.reversed()).map(\.id))
        XCTAssertTrue(Server.recentlyAdded([Record(id:"no date")]).isEmpty)
    }

    func testWheelStationOrderMatchesFolder() {
        let stations = ["DE_One","DE_Two","FR_Three"].map { Reply.Radio(id:$0,name:$0,streamUrl:"") }
        let country = Page.radio(stations,folder:.country("DE"))
        XCTAssertEqual(country.playableStations.map(\.id),["DE_One","DE_Two"])
        XCTAssertEqual(country.stations.count,3)
        let favorites = Page.radio(stations,folder:.favorites,favorites:["DE_One","FR_Three"])
        XCTAssertEqual(favorites.playableStations.map(\.id),favorites.rows.map(\.id))
        let recent = Page.radio(stations,folder:.recent,recent:["FR_Three","DE_Two"])
        XCTAssertEqual(recent.playableStations.map(\.id),["FR_Three","DE_Two"])
        XCTAssertTrue(Page.radio(stations,folder:.favorites).playableStations.isEmpty)
    }

    func testWheelEditionsAndRepeatCycle() {
        let a = Record(id:"a",title:"Duet",artist:"Band",album:"Studio")
        let b = Record(id:"b",title:"Duet",artist:"Band",album:"Live")
        let c = Record(id:"c",title:"Duet",artist:"Band",album:"Live")
        let unique = Record(id:"d",title:"Solo",artist:"Singer")
        let page = Page(title:"Songs",rows:[a,b,c,unique],action:"songs")
        XCTAssertEqual(Set([a,b,c].compactMap { page.subtitle($0) }).count,3)
        XCTAssertTrue(page.subtitle(a)?.contains("Studio") == true)
        XCTAssertEqual(page.subtitle(unique),"Singer")
        XCTAssertEqual(Player.RepeatMode.off.next,.queue)
        XCTAssertEqual(Player.RepeatMode.queue.next,.song)
        XCTAssertEqual(Player.RepeatMode.song.next,.off)
    }
}

extension StorageChecks {
    func testOnDemandLyricModels() async throws {
        let session = KaraokeTranscriber()
        let song = Record(id:UUID().uuidString)
        let draft = KaraokeAction(song:song,timing:false,ready:false,timed:false,draft:true)
        XCTAssertEqual(draft.requiredModels(hasPair:false),[.vocals,.turbo])
        XCTAssertEqual(draft.requiredModels(hasPair:true),[.turbo])
        let clock = KaraokeAction(song:song,timing:true,ready:true,timed:true)
        XCTAssertEqual(clock.requiredModels(hasPair:true,qwen:true),[.qwen])
        XCTAssertEqual(clock.requiredModels(hasPair:false,qwen:true,anchors:false),[.vocals,.turbo,.qwen])
        let loaded = await session.loaded
        XCTAssertFalse(loaded)
        let rows = try KaraokeDraft.lines([(0,1100,"First line"),(980,3800,"two two two two two two two"),(6000,7000,"extra")],duration:3000)
        XCTAssertEqual(rows.count,2)
        XCTAssertEqual(KaraokeDraft.repeats(rows),[rows[1].id])
        let saved = try KaraokeDraft.lyrics(rows)
        XCTAssertEqual(saved.line?.first?.end,980)
        XCTAssertEqual(saved.line?.last?.end,3000)
        XCTAssertThrowsError(try KaraokeDraft.lines([(0,100,"[Music]")],duration:100))
        XCTAssertThrowsError(try KaraokeDraft.lyrics([]))
    }
    func testQwenTextRanges() throws {
        guard #available(iOS 18,*) else {throw XCTSkip()}
        let s = "Привет, schön! 中文 l’été"
        let words = QwenTiming.split(s)
        XCTAssertEqual(words.map(\.text),["Привет","schön","中","文","l'été"])
        for word in words {
            let slice = Array(s.utf8)[word.first...word.last]
            XCTAssertEqual(String(decoding:slice,as:UTF8.self).replacingOccurrences(of:"’",with:"'"),word.text)
        }
        let plain = Reply.Lyrics(line:[.init(value:"Blue garden"), .init(value:"Green fields")])
        XCTAssertFalse(QwenTiming.hasAnchors(plain))
        let rows = try KaraokeDraft.lines([(200,1100,"Blue garden"),(2000,3100,"Green fields")],duration:4000)
        XCTAssertEqual(try QwenTiming.anchors(SingingLine.lines(plain),rows),[200,2000])
        XCTAssertThrowsError(try QwenTiming.anchors(SingingLine.lines(plain),[]))
    }
}
extension StorageChecks {
    func testReadinessAndReview() throws {
        let song=Record(id:UUID().uuidString,title:"test")
        let plain=Reply.Lyrics(line:[.init(value:"One",start:100),.init(value:"Two",start:600)],offset:100)
        let complete=Reply.Lyrics(cueLine:[.init(index:0,value:"One",start:90,cue:[.init(start:90,end:280,byteStart:0,byteEnd:2)]),.init(index:1,value:"Two",start:500,cue:[.init(start:500,end:700,byteStart:0,byteEnd:2)])],line:[.init(value:"One",start:90),.init(value:"Two",start:500)])
        XCTAssertEqual(KaraokeFiles.Availability(complete),.words)
        let test=try KaraokeRevision.restrict(.init(lyrics:complete,changedLines:[]),to:[0],original:plain)
        XCTAssertEqual(test.changedLines,[0])
        XCTAssertEqual(test.lyrics.cueLine?.first?.start,190)
        XCTAssertEqual(test.lyrics.line?.last?.start,600)
        XCTAssertEqual(KaraokeFiles.Availability(test.lyrics),.timed)
        for status in [KaraokeFiles.Availability.missing,.plain,.timed,.words] {
            for audio in [true,false] {
                let step=KaraokePlan.Step(song:song,status:status,audio:audio)
                XCTAssertEqual(step.ready,status == .words && audio)
                XCTAssertEqual(step.action.draft,status == .missing)
                XCTAssertEqual(step.action.timing,status == .timed || status == .plain)
            }
        }
        let lines=SingingLine.lines(complete)
        let edited=try KaraokeRevision.edited(complete,lines:lines,texts:["One","Three"],times:[90,800],duration:2)
        XCTAssertEqual(edited.cueLine?.first?.cue?.count,1)
        XCTAssertEqual(edited.cueLine?.last?.cue?.count,0)
        XCTAssertEqual(SingingLine.lines(edited).last?.text,"Three")
        XCTAssertThrowsError(try KaraokeRevision.edited(complete,lines:lines,texts:["One","Two"],times:[600,400],duration:2))
    }
    func testScoreHistory() throws {
        var score=SingingScore()
        let song=Record(id:UUID().uuidString)
        let good=VocalReading(level:0.6,frequency:440)
        let miss=VocalReading(level:0.1,frequency:0)
        for i in 0..<10 {score.record(bin:i,target:440,voices:[good,i==4 ? miss:good],part:.both,split:true)}
        let run=KaraokeRun(song:song,score:score,split:true)
        XCTAssertEqual(run.streak,[10,5])
        XCTAssertEqual(run.pitch,[100,90])
        XCTAssertEqual(run.overall,95)
        var library=KaraokeCollection()
        library.queue=[song.id]
        library.favorites.insert(song.id)
        library.record(run)
        let copy=try JSONDecoder().decode(KaraokeCollection.self,from:JSONEncoder().encode(library))
        XCTAssertEqual(copy.queue,[song.id])
        XCTAssertEqual(copy.best[KaraokeCollection.key(run)],95)
        XCTAssertTrue(copy.favorites.contains(song.id))
        XCTAssertEqual(copy.runs.count,1)
    }
    func testModelSafety() throws {
        XCTAssertFalse(KaraokeDraft.mustCool(.nominal))
        XCTAssertFalse(KaraokeDraft.mustCool(.fair))
        XCTAssertTrue(KaraokeDraft.mustCool(.serious))
        XCTAssertTrue(KaraokeDraft.mustCool(.critical))
        XCTAssertFalse(KaraokeModelAsset.fits(1_000_000_000,available:1_000_000_000))
        XCTAssertTrue(KaraokeModelAsset.fits(1_000_000_000,available:3_000_000_000))
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:file)}
        try Data([0,1,2]).write(to:file)
        XCTAssertThrowsError(try KaraokeModelCatalog.Release.verify(file,size:3,hash:String(repeating:"0",count:64)))
        for asset in KaraokeModelAsset.allCases {
            let model=try XCTUnwrap(asset.current)
            XCTAssertTrue(asset.github(model.version).absoluteString.hasPrefix("https://github.com/gruenwelt/open-pod/releases/download/"))
        }
    }
}
