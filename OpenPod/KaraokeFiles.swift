import AVFoundation
import CryptoKit

enum KaraokeFiles {
    struct Pack: Codable {
        let id:String
        let duration:Double
        let pitch:[Double]
        let sourceBytes:Int64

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
            guard pack.valid, abs((song.duration ?? pack.duration)-pack.duration) <= 2,
                  song.size == nil || song.size == pack.sourceBytes else { throw ConnectionIssue("Karaoke version mismatch") }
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
        let file = URL.cachesDirectory.appendingPathComponent("Karaoke/"+server.scope+"/"+digest(song.id)+".json")
        if !Options.enabled("localPlayback") {
            for args in [["id":song.id,"enhanced":"true"],["id":song.id]] {
                guard !Task.isCancelled else { return nil }
                if let reply = try? await server.get("getLyricsBySongId",args) {
                    if let lyrics = reply.lyricsList?.singingVersion {
                        try? FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                        try? JSONEncoder().encode(lyrics).write(to:file,options:.atomic)
                        return lyrics
                    }
                    if args.count == 1 { return nil }
                }
            }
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
