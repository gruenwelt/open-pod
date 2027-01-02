import AVFoundation
import CryptoKit

enum KaraokeFiles {
    struct Pack: Codable {
        let id:String
        let duration:Double
        let pitch:[Double]
        let sourceBytes:Int64

        func matches(_ song:Record) -> Bool {
            valid && abs((song.duration ?? duration)-duration) <= 2 &&
                (song.size == nil || song.size == sourceBytes)
        }

        var valid:Bool {
            KaraokeFiles.validID(id)
                && duration.isFinite && duration > 0 && duration < 86400
                && abs(Double(pitch.count) - duration*10) < 3
        }
    }

    private static func validID(_ id:String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func digest(_ text:String) -> String {
        SHA256.hash(data:Data(text.precomposedStringWithCanonicalMapping.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    @MainActor static func composition(_ directory:URL) async throws -> (AVPlayerItem,AVCompositionTrack) {
        let mix = AVMutableComposition()
        var lead: AVCompositionTrack?
        for suffix in ["music","voice"] {
            let asset = AVURLAsset(url:directory.appendingPathComponent(suffix+".m4a"))
            guard let source = try await asset.loadTracks(withMediaType:.audio).first,
                  let track = mix.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)
            else { throw ConnectionIssue("Invalid audio") }
            let time = try await asset.load(.duration)
            guard time.isNumeric, time.seconds > 0 else { throw ConnectionIssue("Invalid audio") }
            try track.insertTimeRange(CMTimeRange(start:.zero,duration:time),of:source,at:.zero)
            lead = track
        }
        guard let lead else { throw ConnectionIssue("Invalid audio") }
        return (AVPlayerItem(asset:mix),lead)
    }

    static func lyrics(_ song:Record, server:Server) async -> Reply.Lyrics? {
        if server.isDemo { return demo }
        let file = lyricURL(song,server)
        if !Options.enabled("localPlayback") {
            do { return try await onlineLyrics(song,server:server) }
            catch { if Task.isCancelled { return nil } }
        }
        guard let data = try? Data(contentsOf:file) else { return nil }
        return try? JSONDecoder().decode(Reply.Lyrics.self,from:data)
    }

    // Original practice prompts over the bundled instrumentals.
    static var demo:Reply.Lyrics {
        let prompts = ["Here comes the light", "Over the rooftops", "Take a breath and sing", "Let the echoes rise",
                       "One voice, then another", "Meet me in the morning", "Under the open sky"]
        var lyrics = Reply.Lyrics(cueLine:[], line:[])
        for (i,prompt) in prompts.enumerated() {
            let t = Double(i)*3000+3000
            let words = prompt.split(separator:" ")
            let step = 2750 / Double(words.count)
            var cursor = 0
            var cues = [Reply.Cue]()
            for (j,word) in words.enumerated() {
                let start = t + Double(j)*step
                cues.append(Reply.Cue(start:start,end:start+step,byteStart:cursor,byteEnd:cursor+word.utf8.count-1))
                cursor += word.utf8.count+1
            }
            lyrics.line?.append(.init(value:prompt,start:t,end:t+2750))
            lyrics.cueLine?.append(.init(index:i,value:prompt,start:t,end:t+2750,cue:cues))
        }
        return lyrics
    }
}

extension KaraokeFiles {
    enum Availability: String, Codable {
        case missing, plain, timed, words
        var timedLyrics:Bool { self == .timed || self == .words }

        init(_ lyrics: Reply.Lyrics?) {
            guard let lyrics else { self = .missing; return }
            let lines = SingingLine.lines(lyrics)
            guard !lines.isEmpty, !(lines.count == 1 && ["instrumental","[instrumental]","(instrumental)"]
                .contains(lines[0].text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()))
            else { self = .missing; return }
            if lines.allSatisfy({ line in
                line.start != nil && line.cues.contains { cue in
                    guard let time = cue.start, time.isFinite else {return false}
                    return line.highlight(at:time) != nil
                }
            }) { self = .words }
            else { self = lines.contains { $0.start != nil } ? .timed : .plain }
        }
    }

    static func lyricURL(_ song:Record,_ server:Server) -> URL {
        URL.cachesDirectory.appendingPathComponent("Karaoke/"+server.scope+"/"+digest(song.id)+".json")
    }

    static func cachedStatuses(_ songs:[Record], server:Server, offline:Bool) async -> [String:Availability] {
        var result = [String:Availability]()
        for song in songs {
            if Task.isCancelled { break }
            if server.isDemo { result[song.id] = Availability(demo); continue }
            let url = lyricURL(song,server)
            guard let stamp = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                  let data = try? Data(contentsOf:url) else { continue }
            if data.isEmpty {
                if !offline && stamp.timeIntervalSinceNow > -3600 { result[song.id] = .missing }
            } else if offline || stamp.timeIntervalSinceNow > -86400,
                      let lyrics = try? JSONDecoder().decode(Reply.Lyrics.self,from:data) {
                result[song.id] = Availability(lyrics)
            }
        }
        return result
    }

    // Only confirmed empty responses can overwrite a cache hit. A network error is retryable.
    static func onlineLyrics(_ song:Record, server:Server) async throws -> Reply.Lyrics? {
        if server.isDemo { return demo }
        let url = lyricURL(song,server)
        let reply:Reply
        do {
            reply = try await server.get("getLyricsBySongId",["id":song.id,"enhanced":"true"])
        } catch {
            try Task.checkCancellation()
            return try await standardLyrics(song,server:server)
        }
        guard let lyrics = reply.lyricsList?.singingVersion else {
            return try await standardLyrics(song,server:server)
        }
        try Task.checkCancellation()
        saveLyrics(lyrics,at:url)
        return lyrics
    }

    private static func standardLyrics(_ song:Record,server:Server) async throws -> Reply.Lyrics? {
        try Task.checkCancellation()
        let reply = try await server.get("getLyricsBySongId",["id":song.id])
        try Task.checkCancellation()
        let lyrics = reply.lyricsList?.singingVersion
        saveLyrics(lyrics,at:lyricURL(song,server))
        return lyrics
    }

    private static func saveLyrics(_ lyrics:Reply.Lyrics?,at url:URL) {
        do {
            let data = try lyrics.map { try JSONEncoder().encode($0) } ?? Data()
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:url,options:.atomic)
        } catch { /* Playback is independent of available cache space. */ }
    }
}
