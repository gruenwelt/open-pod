import Foundation
import AVFoundation
import Network
import CryptoKit
import Combine

enum Options {
    static let store = UserDefaults.standard
    static func number(_ key:String,_ fallback:Int) -> Int { store.object(forKey:key) == nil ? fallback : store.integer(forKey:key) }
    static func enabled(_ key:String) -> Bool { store.bool(forKey:key) }
    static var strength:Double { store.object(forKey:"hapticsEnabled") as? Bool == false ? 0 : Double(number("strength",100))/100 }
}

enum CollectionScope: Identifiable {
    case song(Record)
    case album(id:String,name:String)
    case artist(id:String,name:String)

    var id: String {
        switch self {
        case .song(let track): return "song:" + track.id
        case .album(let id,_): return "album:" + id
        case .artist(let id,_): return "artist:" + id
        }
    }
    var message: String {
        "Download all songs to this phone, or add them to a playlist."
    }
    var actionName: String {
        switch self {
        case .song: return "Download original"
        case .album: return "Download album locally"
        case .artist: return "Download artist locally"
        }
    }
    var name: String {
        switch self {
        case .song(let track): return track.label
        case .album(_,let name), .artist(_,let name): return name
        }
    }
    var dialogTitle: String {
        switch self {
        case .song(let track): return track.label
        case .album(_,let name): return "Album “\(name)”"
        case .artist(_,let name): return "Artist “\(name)”"
        }
    }
    var playlistActionName: String {
        switch self {
        case .song: return "Add to playlist"
        case .album: return "Add album to playlist"
        case .artist: return "Add artist to playlist"
        }
    }
}

@MainActor final class Media: ObservableObject {
    static let shared = Media()
    private let network = NWPathMonitor()
    @Published var working = Set<String>()
    @Published var revision = 0
    @Published var downloadsRevision = 0
    @Published var batchName: String?
    @Published var batchDone = 0
    @Published var batchTotal = 0
    init() { network.pathUpdateHandler = { path in
            Routes.shared.invalidate()
            if path.status == .satisfied {
                Task { @MainActor in
                    if let server = Vault.read() { await PlayHistory.flush(server) }
                }
            }
        }; network.start(queue:DispatchQueue(label:"OpenPod.network")) }
    enum Connection { case wifi, cellular, offline, unknown }
    /// Cellular and personal hotspots report an expensive path. VPNs such as
    /// Tailscale can hide the underlying Wi-Fi interface, so use the cost flag
    /// rather than the interface type.
    var connection:Connection {
        let path = network.currentPath
        guard path.status == .satisfied else { return path.status == .unsatisfied ? .offline : .unknown }
        return !path.isExpensive && !path.usesInterfaceType(.cellular) ? .wifi : .cellular
    }
    var wifi:Bool { connection == .wifi }
    nonisolated func directory(_ s:Server,_ cache:Bool) -> URL {
        (cache ? URL.cachesDirectory : URL.applicationSupportDirectory).appending(path:"OpenPod/"+s.scope)
    }
    nonisolated func base(_ s:Server,_ id:String,_ cache:Bool) -> URL {
        let name = SHA256.hash(data:Data(id.utf8)).map{ String(format:"%02x",$0) }.joined()
        return directory(s,cache).appendingPathComponent(name)
    }
    nonisolated func file(_ s:Server,_ song:Record,_ cache:Bool) -> URL {
        let suffix = (song.suffix ?? "").lowercased()
        let ext = ["mp3","mp4","m4a","flac","wav","aac","aiff","alac","ogg","opus"].contains(suffix) ? suffix : "audio"
        return base(s,song.id,cache).appendingPathExtension(cache ? "mp3":ext)
    }
    nonisolated func saved(_ s:Server,_ song:Record) -> Bool { FileManager.default.fileExists(atPath:file(s,song,false).path) }
    nonisolated func downloads(_ s:Server) -> [Record] {
        let urls = (try? FileManager.default.contentsOfDirectory(at:directory(s,false),includingPropertiesForKeys:nil)) ?? []
        return urls.filter{$0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".kept.json")}.compactMap { url -> Record? in
            guard let data = try? Data(contentsOf:url), let song = try? JSONDecoder().decode(Record.self,from:data), saved(s,song) else { return nil }
            return song
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
    func remove(_ s:Server,_ song:Record) throws {
        try FileManager.default.removeItem(at:file(s,song,false))
        try? FileManager.default.removeItem(at:base(s,song.id,false).appendingPathExtension("json"))
        revision += 1
        downloadsRevision += 1
    }
    nonisolated func kept(_ s:Server,_ song:Record) -> URL {
        base(s,song.id,false).appendingPathExtension("kept.mp3")
    }
    nonisolated func isKept(_ s:Server,_ song:Record) -> Bool {
        FileManager.default.fileExists(atPath:kept(s,song).path)
    }
    func keep(_ s:Server,_ song:Record) throws {
        let target = kept(s,song)
        var folder = directory(s,false)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        try FileManager.default.copyItem(at:file(s,song,true),to:target)
        do { try JSONEncoder().encode(song).write(to:target.deletingPathExtension().appendingPathExtension("json"),options:.atomic) }
        catch { try? FileManager.default.removeItem(at:target); throw error }
        revision += 1; downloadsRevision += 1
    }
    func unkeep(_ s:Server,_ song:Record) throws {
        let target = kept(s,song)
        try FileManager.default.removeItem(at:target)
        try? FileManager.default.removeItem(at:target.deletingPathExtension().appendingPathExtension("json"))
        revision += 1; downloadsRevision += 1
    }
    nonisolated func keptSongs(_ s:Server) -> [Record] {
        let files = (try? FileManager.default.contentsOfDirectory(at:directory(s,false),includingPropertiesForKeys:nil)) ?? []
        return files.filter { $0.lastPathComponent.hasSuffix(".kept.json") }.compactMap { url in
            guard let data = try? Data(contentsOf:url), let track = try? JSONDecoder().decode(Record.self,from:data), isKept(s,track) else { return nil }
            return track
        }
    }
    nonisolated func permanentSongs(_ s:Server) -> [Record] {
        let originals = downloads(s)
        let ids = Set(originals.map(\.id))
        return (originals + keptSongs(s).filter { !ids.contains($0.id) }).sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
    nonisolated func offlineSongs(_ s:Server) -> [Record] {
        var songs = permanentSongs(s)
        var seen = Set(songs.map(\.id))
        let files = (try? FileManager.default.contentsOfDirectory(at:directory(s,true),includingPropertiesForKeys:nil)) ?? []
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf:url), let track = try? JSONDecoder().decode(Record.self,from:data),
               FileManager.default.fileExists(atPath:file(s,track,true).path), seen.insert(track.id).inserted { songs.append(track) }
        }
        return songs.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
    func stream(_ s:Server,_ song:Record) -> URL {
        if saved(s,song) { return file(s,song,false) }
        if isKept(s,song) { return kept(s,song) }
        let local = file(s,song,true)
        let rate = wifi ? Options.number("wifiRate",320) : Options.number("mobileRate",160)
        if Options.enabled("localPlayback") || (Options.enabled("cacheAudio") && (s.isDemo || rate > 0 || Options.enabled("waitForCache")) && FileManager.default.fileExists(atPath:local.path)) {
            try? FileManager.default.setAttributes([.modificationDate:Date()],ofItemAtPath:local.path)
            return local
        }
        if s.isDemo { return s.url("stream",["id":song.id,"format":"raw"]) }
        if rate == -1 { return s.url("stream",["id":song.id]) }
        if rate == -2 { return s.url("stream",["id":song.id,"format":"flac"]) }
        // Keep native timing and byte-range seeking when no conversion is needed.
        let native = ["aiff","aif","mp3","m4a","aac","alac","flac","wav"].contains(song.suffix?.lowercased() ?? "")
        if rate == 0 || (native && (song.bitRate ?? 0) > 0 && (song.bitRate ?? 0) <= rate) { return s.url("stream",["id":song.id,"format":"raw"]) }
        return s.url("stream",["id":song.id,"format":Options.enabled("preferAAC") ? "aac":"mp3","maxBitRate":String(rate),"estimateContentLength":"true"])
    }
    /// Transcodes ask the server for a Content-Length and byte ranges
    /// (`estimateContentLength`), so AVPlayer can start playing while the song
    /// is still downloading and still seek inside it.
    func playbackItem(_ server:Server,_ song:Record) async throws -> AVPlayerItem {
        var url = stream(server,song)
        if !url.isFileURL {
            try await Routes.shared.resolve(server)
            if wifi && Options.enabled("cacheAudio") && Options.enabled("waitForCache") {
                let target = file(server,song,true).path
                while working.contains(target) { try await Task.sleep(for:.milliseconds(100)) }
                do { try await save(server,song,cache:true) }
                catch { try Task.checkCancellation() }
                try Task.checkCancellation()
            }
            url = stream(server,song)
        }
        return AVPlayerItem(url:url)
    }

    func save(_ s:Server,_ song:Record,cache:Bool = false) async throws {
        guard !Options.enabled("localPlayback") else { throw ConnectionIssue("Offline mode is on.") }
        let target = file(s,song,cache)
        guard !FileManager.default.fileExists(atPath:target.path),working.insert(target.path).inserted else { return }
        defer { working.remove(target.path) }
        if Options.number("wifiOnly",1) == 1 && connection == .cellular { throw ConnectionIssue("Connect to Wi-Fi or change Downloads settings.") }
        let cacheRate = Options.number("cacheRate",320)
        var request = URLRequest(url:cache ? s.url("stream",["id":song.id,"format":"mp3","maxBitRate":String(cacheRate),"estimateContentLength":"true"]) : s.url("download",["id":song.id]))
        request.allowsCellularAccess = Options.number("wifiOnly",1) == 0
        if s.isDemo { request.url = s.url("stream",["id":song.id,"format":"raw"]) }
        if cache { request.allowsCellularAccess = false; request.allowsExpensiveNetworkAccess = false }
        let (temp,response) = try await s.sessionForRequests.download(for:request)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let type = response.mimeType, type.hasPrefix("audio/") || type == "application/octet-stream" || type == "application/ogg" else { throw ConnectionIssue("Server did not return an audio file.") }
        var dir = directory(s,cache)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        try FileManager.default.moveItem(at:temp,to:target)
        do { try JSONEncoder().encode(song).write(to:base(s,song.id,cache).appendingPathExtension("json"),options:.atomic) }
        catch { try? FileManager.default.removeItem(at:target); throw error }
        if cache { trim(s) }
        revision += 1
        if !cache { downloadsRevision += 1 }
    }
    func songs(_ s:Server, for scope:CollectionScope) async throws -> [Record] {
        switch scope {
        case .song(let track): return [track]
        case .album(let id,_):
            return try await s.get("getAlbum",["id":id]).album?.song ?? []
        case .artist(let id,_):
            let albums = try await s.get("getArtist",["id":id]).artist?.album ?? []
            var songs = [Record]()
            for album in albums {
                try Task.checkCancellation()
                songs += try await s.get("getAlbum",["id":album.id]).album?.song ?? []
            }
            return songs
        }
    }
    /// Downloads every song in an album or by an artist, skipping files already saved.
    @discardableResult
    func download(_ s:Server, _ scope:CollectionScope) async throws -> Int {
        let name: String
        switch scope {
        case .song(let track): name = track.label
        case .album(_,let value), .artist(_,let value): name = value
        }
        batchName = name; batchDone = 0; batchTotal = 0
        defer { batchName = nil; batchDone = 0; batchTotal = 0 }
        let songs = try await songs(s, for:scope)
        guard !songs.isEmpty else { throw ConnectionIssue("No songs found to download.") }
        batchTotal = songs.count
        var count = 0
        for song in songs {
            try Task.checkCancellation()
            try Transfers.shared.enqueue(s,song)
            count += 1
            batchDone = count
        }
        return count
    }
    /// Creates a playlist with the first song, then appends any remaining songs in chunks.
    @discardableResult
    func createPlaylist(_ s:Server, name:String, songs:[Record]) async throws -> Record {
        guard let first = songs.first else { throw ConnectionIssue("No songs found.") }
        let reply = try await s.get("createPlaylist",["name":name,"songId":first.id])
        var list = reply.playlist?.id.flatMap { id in
            id.isEmpty ? nil : Record(id:id,name:reply.playlist?.name ?? name)
        }
        if list == nil {
            let updated = try await s.get("getPlaylists")
            list = (updated.playlists?.playlist ?? []).first { $0.label == name }
        }
        guard let list else { throw ConnectionIssue("Server did not return the new playlist.") }
        if songs.count > 1 { _ = try await add(s, songs:Array(songs.dropFirst()), toPlaylist:list.id) }
        return list
    }
    /// Adds songs to an existing Navidrome playlist in chunks.
    @discardableResult
    func add(_ s:Server, songs:[Record], toPlaylist listId:String) async throws -> Int {
        let ids = songs.map(\.id)
        guard !ids.isEmpty else { throw ConnectionIssue("No songs found.") }
        var added = 0
        var start = 0
        while start < ids.count {
            let chunk = Array(ids[start..<min(start+200,ids.count)])
            try await s.post("updatePlaylist",["playlistId":listId],"songIdToAdd",chunk)
            added += chunk.count
            start += 200
        }
        return added
    }
    func trim(_ s:Server,clear:Bool = false) {
        let urls = (try? FileManager.default.contentsOfDirectory(at:directory(s,true),includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey])) ?? []
        let entries = urls.filter { clear || $0.pathExtension != "json" }.compactMap { u -> (URL,Date,Int)? in
            guard let v = try? u.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]) else { return nil }
            return (u,v.contentModificationDate ?? .distantPast,v.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var total = 0
        for e in entries {
            total += e.2
            if clear || total > Options.number("cacheMB",512)*1048576 {
                try? FileManager.default.removeItem(at:e.0)
                try? FileManager.default.removeItem(at:e.0.deletingPathExtension().appendingPathExtension("json"))
            }
        }
        revision += 1
    }
}

struct TransferInfo: Codable {
    let scope:String
    let song:Record
    let filename:String
    var folder:URL { URL.applicationSupportDirectory.appending(path:"OpenPod/"+scope) }
    var target:URL { folder.appendingPathComponent(filename) }
}

@MainActor final class Transfers:NSObject,ObservableObject,@preconcurrency URLSessionDownloadDelegate {
    static let shared = Transfers()
    struct Job:Identifiable {
        let task:URLSessionDownloadTask
        let info:TransferInfo
        var id:Int { task.taskIdentifier }
        var fraction:Double?
        var failure:String?
    }
    @Published var jobs = [Job]()
    var completion:(()->Void)?
    lazy var session:URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier:Bundle.main.bundleIdentifier!+".downloads")
        config.httpMaximumConnectionsPerHost = 3
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return URLSession(configuration:config,delegate:self,delegateQueue:.main)
    }()
    func restore() {
        session.getAllTasks { tasks in
            Task { @MainActor in
                for case let task as URLSessionDownloadTask in tasks where task.state == .running || task.state == .suspended {
                    if Options.enabled("localPlayback") { task.cancel() } else { _ = self.locate(task) }
                }
            }
        }
    }
    func locate(_ task:URLSessionDownloadTask) -> Int? {
        if let i = jobs.firstIndex(where:{$0.id == task.taskIdentifier}) { return i }
        guard let data = task.taskDescription?.data(using:.utf8),
              let info = try? JSONDecoder().decode(TransferInfo.self,from:data) else { return nil }
        jobs.append(Job(task:task,info:info))
        return jobs.count-1
    }
    func job(for server:Server,_ song:Record) -> Job? {
        jobs.first { $0.info.scope == server.scope && $0.info.song.id == song.id }
    }
    func enqueue(_ server:Server,_ song:Record,wifiOnly:Bool = false) throws {
        guard !Options.enabled("localPlayback") else { throw ConnectionIssue("Offline mode is on. Go online to download.") }
        guard !Media.shared.saved(server,song) else { return }
        if Options.number("wifiOnly",1) == 1 && Media.shared.connection == .cellular {
            throw ConnectionIssue("Connect to Wi-Fi or change Downloads settings to download on cellular.")
        }
        if Media.shared.connection == .offline { throw ConnectionIssue("No internet connection.") }
        let info = TransferInfo(scope:server.scope,song:song,filename:Media.shared.file(server,song,false).lastPathComponent)
        if jobs.contains(where:{$0.info.target == info.target && $0.failure == nil}) { return }
        let description = String(decoding:try JSONEncoder().encode(info),as:UTF8.self)
        jobs.removeAll { $0.info.target == info.target }
        var request = URLRequest(url:server.isDemo ? server.url("stream",["id":song.id,"format":"raw"]) : server.url("download",["id":song.id]))
        request.allowsCellularAccess = !wifiOnly && Options.number("wifiOnly",1) == 0
        request.allowsExpensiveNetworkAccess = request.allowsCellularAccess
        let task = session.downloadTask(with:request)
        task.taskDescription = description
        jobs.append(Job(task:task,info:info))
        task.resume()
    }
    func discard(_ job:Job) {
        job.task.taskDescription = nil
        job.task.cancel()
        jobs.removeAll { $0.id == job.id }
    }
    func stopAll() { for job in jobs { discard(job) } }
    func urlSession(_ session:URLSession,downloadTask task:URLSessionDownloadTask,didWriteData bytesWritten:Int64,totalBytesWritten:Int64,totalBytesExpectedToWrite:Int64) {
        if let i = locate(task), totalBytesExpectedToWrite > 0 {
            jobs[i].fraction = Double(totalBytesWritten)/Double(totalBytesExpectedToWrite)
        }
    }
    func urlSession(_ session:URLSession,downloadTask task:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        guard let i = locate(task) else { return }
        let info = jobs[i].info
        do {
            guard !Options.enabled("localPlayback") else { throw ConnectionIssue("Offline mode is on. Go online to download.") }
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw ConnectionIssue(status == 401 || status == 403 ? "Sign in again to download this song." : "Server returned HTTP \(status).") }
            let type = task.response?.mimeType ?? ""
            guard type.hasPrefix("audio/") || ["application/octet-stream","binary/octet-stream","application/ogg"].contains(type) else {
                throw ConnectionIssue("Server did not return an audio file.")
            }
            guard (try location.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) > 0 else { throw ConnectionIssue("No audio received.") }
            var dir = info.folder
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
            try FileManager.default.moveItem(at:location,to:info.target)
            do { try JSONEncoder().encode(info.song).write(to:info.target.deletingPathExtension().appendingPathExtension("json"),options:.atomic) }
            catch { try? FileManager.default.removeItem(at:info.target); throw error }
            jobs.remove(at:i)
            Media.shared.revision += 1
            Media.shared.downloadsRevision += 1
        } catch { jobs[i].failure = error.localizedDescription }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard let error,let download = task as? URLSessionDownloadTask,let i = locate(download) else { return }
        jobs[i].failure = Self.message(for:error)
    }
    private static func message(for error:Error) -> String {
        guard let failure = error as? URLError else { return error.localizedDescription }
        switch failure.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            return Options.number("wifiOnly",1) == 1 && Media.shared.connection == .cellular
                ? "Connect to Wi-Fi or change Downloads settings to download on cellular."
                : "Download interrupted. Check your connection and try again."
        case .networkConnectionLost: return "Download interrupted. Tap Retry to continue."
        case .timedOut: return "The server took too long to respond. Tap Retry."
        default: return failure.localizedDescription
        }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session:URLSession) {
        completion?()
        completion = nil
    }
}

@MainActor enum PlayHistory {
    private static var sending = Set<String>()
    private static func key(_ server:Server) -> String { "pendingPlays."+server.scope }
    static func record(_ id:String,on server:Server) {
        let name = key(server)
        var entries = Options.store.array(forKey:name) as? [[String:String]] ?? []
        entries.append(["id":id,"time":String(Int64(Date().timeIntervalSince1970*1000)),"submission":"true"])
        Options.store.set(entries,forKey:name)
        Task { await flush(server) }
    }
    static func flush(_ server:Server) async {
        let name = key(server)
        guard !server.isDemo,sending.insert(name).inserted else { return }
        defer { sending.remove(name) }
        while !Task.isCancelled,Options.enabled("scrobble"),!Options.enabled("localPlayback"),
              let entry = (Options.store.array(forKey:name) as? [[String:String]])?.first {
            do { _ = try await server.get("scrobble",entry) } catch { return }
            var entries = Options.store.array(forKey:name) as? [[String:String]] ?? []
            guard entries.first == entry else { return }
            entries.removeFirst()
            Options.store.set(entries,forKey:name)
        }
    }
}
