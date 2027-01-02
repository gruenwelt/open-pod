import AVFoundation
import CoreML
import CryptoKit

enum KaraokePreparation: Equatable {
    case ask, model, source, rendering(Double)
}

enum KaraokeModel {
    static var package:URL { KaraokeModelAsset.vocals.root }
    static func compiled() async throws -> URL {
        let root = try await KaraokeModelAsset.vocals.local()
        let fm = FileManager.default
        let cache = URL.cachesDirectory.appendingPathComponent(root.deletingPathExtension().lastPathComponent + ".mlmodelc")
        if fm.fileExists(atPath:cache.appendingPathComponent("coremldata.bin").path) { return cache }
        let result = try await MLModel.compileModel(at:root)
        defer { try? fm.removeItem(at:result) }
        try Task.checkCancellation()
        if fm.fileExists(atPath:cache.path) { try fm.removeItem(at:cache) }
        try fm.moveItem(at:result,to:cache)
        return cache
    }
}

enum KaraokeAI {
    static var asksBeforePreparing:Bool { Options.store.object(forKey:"karaokeAI") as? Bool ?? true }
    private struct Entry:Codable {
        let record:Record
        let pack:KaraokeFiles.Pack
        let musicBytes,voiceBytes:Int
    }
    static func root(_ server:Server) -> URL {
        URL.cachesDirectory.appendingPathComponent("Karaoke/"+server.scope+"/MDX-v1")
    }
    static func key(_ song:Record) -> String {
        let parts = [song.id,song.path ?? "",String(song.size ?? -1),String(Int((song.duration ?? 0).rounded())),song.created ?? ""]
        return SHA256.hash(data:Data(parts.joined(separator:"\n").utf8)).map{ String(format:"%02x",$0) }.joined()
    }
    private static func bytes(_ dir:URL,_ stem:String) -> Int {
        let url = dir.appendingPathComponent(stem+".m4a")
        return (try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
    }
    private static func entry(_ dir:URL) -> Entry? {
        guard let data = try? Data(contentsOf:dir.appendingPathComponent("entry.json")),
              let info = try? JSONDecoder().decode(Entry.self,from:data),
              info.pack.id == dir.lastPathComponent, key(info.record) == info.pack.id,
              info.pack.matches(info.record), info.musicBytes > 0, info.voiceBytes > 0,
              info.musicBytes == bytes(dir,"music"), info.voiceBytes == bytes(dir,"voice") else { return nil }
        return info
    }
    static func cached(_ song:Record,server:Server) -> (KaraokeFiles.Pack,URL)? {
        let dir = root(server).appendingPathComponent(key(song))
        guard let value = entry(dir), value.pack.matches(song) else { return nil }
        return (value.pack,dir)
    }
    static func records(_ server:Server) async -> [Record] {
        let folders = (try? FileManager.default.contentsOfDirectory(at:root(server),includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
        return folders.compactMap { entry($0)?.record }
    }

    @MainActor private static func source(_ song:Record,_ server:Server,work:URL,offline:Bool) async throws -> URL {
        let media = Media.shared
        if media.saved(server,song) { return media.file(server,song,false) }
        if media.isKept(server,song) { return media.kept(server,song) }
        let cached = media.file(server,song,true)
        if FileManager.default.fileExists(atPath:cached.path) { return cached }
        guard !offline, !server.isDemo else { throw ConnectionIssue("Offline mode is on.") }
        try await Routes.shared.resolve(server)
        try Task.checkCancellation()
        var request = URLRequest(url:server.url("stream",["id":song.id,"format":"raw"]))
        request.allowsCellularAccess = Options.number("wifiOnly",1) == 0
        let (temp,response) = try await server.sessionForRequests.download(for:request)
        defer { try? FileManager.default.removeItem(at:temp) }
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let type = response.mimeType, type.hasPrefix("audio/") || type == "application/octet-stream" else {
            throw URLError(.badServerResponse)
        }
        let url = work.appendingPathComponent("input").appendingPathExtension(media.file(server,song,false).pathExtension)
        try FileManager.default.moveItem(at:temp,to:url)
        return url
    }

    static func prepare(_ song:Record,server:Server,progress:@escaping @Sendable (KaraokePreparation)->Void) async throws -> (KaraokeFiles.Pack,URL) {
        try Task.checkCancellation()
        if let hit = cached(song,server:server) { return hit }
        guard (song.duration ?? 0) <= 600 else { throw ConnectionIssue("Invalid audio") }
        let fm = FileManager.default
        try KaraokeDraft.check()
        let folder = root(server)
        let available = try? URL.cachesDirectory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        guard KaraokeModelAsset.fits(Int(max(song.size ?? 0,64_000_000)),available:available) else {throw CocoaError(.fileWriteOutOfSpace)}
        let id = key(song)
        let work = folder.appendingPathComponent("."+UUID().uuidString)
        let stems = work.appendingPathComponent("stems")
        try fm.createDirectory(at:stems,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:work) }
        let offline = Options.enabled("localPlayback")
        progress(.model)
        let model = try await KaraokeModel.compiled()
        try Task.checkCancellation()
        progress(.source)
        let input = try await source(song,server,work:work,offline:offline)
        progress(.rendering(0))
        let (duration,pitch) = try await KaraokeSeparation.shared.render(model:model,from:input,into:stems,expected:song.duration) {
            progress(.rendering($0))
        }
        try Task.checkCancellation()
        let pack = KaraokeFiles.Pack(id:id,duration:duration,pitch:pitch,sourceBytes:song.size ?? 0)
        return try install(song,server:server,pack:pack,stems:stems)
    }

    static func install(_ song:Record,server:Server,pack:KaraokeFiles.Pack,stems:URL) throws -> (KaraokeFiles.Pack,URL) {
        let fm = FileManager.default
        guard pack.id == key(song) else {throw ConnectionIssue("Invalid karaoke pack")}
        let target = root(server).appendingPathComponent(pack.id)
        let info = Entry(record:song,pack:pack,musicBytes:bytes(stems,"music"),voiceBytes:bytes(stems,"voice"))
        guard info.musicBytes>0, info.voiceBytes>0, pack.matches(song) else {throw ConnectionIssue("Invalid audio")}
        try JSONEncoder().encode(info).write(to:stems.appendingPathComponent("entry.json"),options:.atomic)
        try Task.checkCancellation()
        if fm.fileExists(atPath:target.path) { try fm.removeItem(at:target) }
        try fm.moveItem(at:stems,to:target)
        return (pack,target)
    }
}
