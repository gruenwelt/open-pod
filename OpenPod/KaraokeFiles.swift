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
    static func lookup(_ song:Record) -> String? {
        guard let size = song.size, size > 0 else { return nil }
        return digest(String(size)+"/"+song.label.trimmingCharacters(in:.whitespacesAndNewlines).lowercased())
    }
    private static func digest(_ text:String) -> String {
        SHA256.hash(data:Data(text.precomposedStringWithCanonicalMapping.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    static func folderKey(_ s:Server) -> String { "karaoke.folder."+s.scope }
    static func link(_ url:URL,server:Server) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
        UserDefaults.standard.set(bookmark,forKey:folderKey(server))
    }
    static func prepared(_ song:Record, server:Server) async throws -> (Pack,URL)? {
        let locator = server.isDemo ? "demo-\(song.id).mp3" : song.path
        guard locator?.isEmpty == false || lookup(song) != nil,
              let data = UserDefaults.standard.data(forKey:folderKey(server)) else { return nil }
        let scope = server.scope
        return try await Task.detached(priority:.userInitiated) {
            var stale = false
            let folder = try URL(resolvingBookmarkData:data,options:[],relativeTo:nil,bookmarkDataIsStale:&stale)
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            let relative = (locator ?? "").trimmingCharacters(in:CharacterSet(charactersIn:"/"))
            var file = folder.appendingPathComponent(digest(relative)+".json")
            if !FileManager.default.fileExists(atPath:file.path), let key = lookup(song), song.duration != nil {
                let catalog = folder.appendingPathComponent("catalog.json")
                guard FileManager.default.fileExists(atPath:catalog.path),
                      (try catalog.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) <= 32_000_000,
                      let name = try JSONDecoder().decode([String:String].self,from:Data(contentsOf:catalog))[key],
                      validID(name) else { return nil }
                file = folder.appendingPathComponent(name+".json")
            }
            guard FileManager.default.fileExists(atPath:file.path) else { return nil }
            let attributes = try file.resourceValues(forKeys:[.fileSizeKey])
            guard (attributes.fileSize ?? 0) <= 8_000_000 else { throw ConnectionIssue("Invalid karaoke pack") }
            let pack = try JSONDecoder().decode(Pack.self,from:Data(contentsOf:file))
            guard pack.matches(song) else { throw ConnectionIssue("Karaoke version mismatch") }
            let directory = URL.cachesDirectory.appendingPathComponent("Karaoke/"+scope+"/"+pack.id)
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            for suffix in ["music","voice"] {
                let name = pack.id+"-"+suffix+".m4a"
                let target = directory.appendingPathComponent(suffix+".m4a")
                if !FileManager.default.fileExists(atPath:target.path) {
                    let source = folder.appendingPathComponent(name)
                    guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true,
                          try source.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true
                    else { throw ConnectionIssue("Invalid karaoke pack") }
                    let temp = directory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at:temp) }
                    try FileManager.default.copyItem(at:source,to:temp)
                    try FileManager.default.moveItem(at:temp,to:target)
                }
            }
            return (pack,directory)
        }.value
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
        case missing, plain, timed

        init(_ lyrics: Reply.Lyrics?) {
            guard let lyrics else { self = .missing; return }
            let lines = SingingLine.lines(lyrics)
            guard !lines.isEmpty, !(lines.count == 1 && ["instrumental","[instrumental]","(instrumental)"]
                .contains(lines[0].text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()))
            else { self = .missing; return }
            self = lines.contains { $0.start != nil } ? .timed : .plain
        }
    }

    private static func lyricURL(_ song:Record,_ server:Server) -> URL {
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

    // Read the folder listing and metadata once. Browsing never copies either audio track.
    static func preparedIDs(_ songs:[Record],server:Server) async throws -> Set<String> {
        guard let bookmark = UserDefaults.standard.data(forKey:folderKey(server)) else { return [] }
        var stale = false
        let folder = try URL(resolvingBookmarkData:bookmark,options:[],relativeTo:nil,bookmarkDataIsStale:&stale)
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath:folder.path))
        let index = folder.appendingPathComponent("catalog.json")
        var catalog:[String:String] = [:]
        if names.contains("catalog.json"), safeFile(index,maximum:32_000_000),
           let data = try? Data(contentsOf:index), let decoded = try? JSONDecoder().decode([String:String].self,from:data) {
            catalog = decoded
        }
        var results = Set<String>()
        for song in songs {
            try Task.checkCancellation()
            let path = server.isDemo ? "demo-\(song.id).mp3" : song.path ?? ""
            let direct = digest(path.trimmingCharacters(in:CharacterSet(charactersIn:"/")))
            let match = names.contains(direct+".json") && !path.isEmpty ? direct :
                (song.duration != nil ? lookup(song).flatMap { catalog[$0] } : nil)
            guard let match, validID(match), names.contains(match+".json") else { continue }
            let url = folder.appendingPathComponent(match+".json")
            guard safeFile(url,maximum:8_000_000), let data = try? Data(contentsOf:url),
                  let pack = try? JSONDecoder().decode(Pack.self,from:data), pack.matches(song) else { continue }
            if ["music","voice"].allSatisfy({ part in
                let name = pack.id+"-"+part+".m4a"
                return names.contains(name) && safeFile(folder.appendingPathComponent(name))
            }) { results.insert(song.id) }
        }
        return results
    }

    private static func safeFile(_ url:URL, maximum:Int = .max) -> Bool {
        guard let values = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { return false }
        return size > 0 && size <= maximum
    }
}
