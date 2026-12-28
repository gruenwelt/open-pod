import Foundation
import CryptoKit

struct Gain: Codable { var trackGain, trackPeak: Double? }
struct Record: Codable, Identifiable {
    let id: String
    var name: String?
    var title: String?
    var artist: String?
    var album, genre: String?
    var coverArt: String?
    var duration: Double?
    var played, created: String?
    var starred: String?
    var resultType: String?
    var albumId: String?
    var artistId, suffix: String?
    var bitRate: Int?
    var userRating: Int?
    var replayGain: Gain?
    var explicitStatus:String?
    var label: String { title ?? name ?? "Untitled" }
}
struct ResumePoint:Codable { let song:Record; let seconds:Double }
struct Reply: Decodable {
    struct List: Decodable { var id, name: String?; var artist: [Record]?; var album: [Record]?; var song: [Record]?; var playlist: [Record]?; var entry: [Record]? }
    struct Artists: Decodable { var index: [List]? }
    struct Genres: Decodable {
        struct Genre: Decodable { let value: String }
        var genre: [Genre]?
    }
    struct Folder: Decodable, Identifiable {
        let id: String
        let name: String
        enum CodingKeys:String,CodingKey { case id,name }
        init(from decoder:Decoder) throws {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            if let text = try? c.decode(String.self,forKey:.id) { id = text }
            else { id = String(try c.decode(Int.self,forKey:.id)) }
            name = try c.decode(String.self,forKey:.name)
        }
    }
    struct Folders: Decodable { var musicFolder:[Folder]? }
    struct Queue: Decodable { var entry:[Record]?; var current:String?; var position:Double? }
    struct Bookmark: Decodable { let entry:Record; let position:Double }
    struct Marks: Decodable { var bookmark:[Bookmark]? }
    struct Radio: Decodable, Identifiable { let id,name,streamUrl:String }
    struct Stations: Decodable { var internetRadioStation:[Radio]? }
    struct Bio: Decodable { var biography,largeImageUrl:String?; var similarArtist:[Record]? }
    struct Line: Decodable { let value:String; var start:Double? }
    struct Lyrics: Decodable {
        var line:[Line]?
        var offset:Double?
        static func active(_ lines:[Line],seconds:Double,offset:Double) -> Int? {
            lines.lastIndex { ($0.start ?? .infinity) <= seconds * 1000 + offset }
        }
    }
    struct LyricsList: Decodable { var structuredLyrics:[Lyrics]? }
    struct Episode:Decodable,Identifiable { let id:String; var streamId,title:String?; var duration:Double? }
    struct Channel:Decodable,Identifiable { let id:String; var title:String?; var episode:[Episode]? }
    struct Channels:Decodable { var channel:[Channel]? }
    struct Share:Decodable,Identifiable {
        let id,url:String
        var description:String?
        var link:URL? {
            guard let u = URL(string:url),["https","http"].contains(u.scheme),u.user == nil,u.password == nil else { return nil }
            return u
        }
    }
    struct Shares:Decodable { var share:[Share]? }
    var shares:Shares?
    var podcasts:Channels?
    var musicFolders:Folders?
    var playQueue:Queue?
    var bookmarks:Marks?
    var internetRadioStations:Stations?
    var artistInfo2:Bio?
    var similarSongs2:List?
    var lyricsList:LyricsList?
    var version,serverVersion:String?
    var artists: Artists?
    var genres: Genres?
    // Album metadata contains an artist string; only its songs are needed here.
    struct AlbumDetail: Decodable { var song: [Record]? }
    var album: AlbumDetail?
    var artist: List?
    var artistRows: [Record] { artists?.index?.flatMap { $0.artist ?? [] } ?? [] }
    var genreRows: [Record] { genres?.genre?.map { Record(id:$0.value,name:$0.value) } ?? [] }
    var searchRows: [Record] {
        var rows = [Record]()
        for (kind,items) in [("Artist",searchResult3?.artist),("Album",searchResult3?.album),("Song",searchResult3?.song)] {
            for var item in items ?? [] {
                item.resultType = kind
                rows.append(item)
            }
        }
        return rows
    }
    struct Failure: Decodable { let message: String }
    let status: String
    var error: Failure?
    var albumList2, searchResult3, starred2, playlists, playlist, randomSongs: List?
}
struct ConnectionIssue: LocalizedError {
    let errorDescription: String?
    init(_ message:String) { errorDescription = NSLocalizedString(message,comment:"") }
}
struct Server: Codable {
    let address, user, password: String

    // Public, non-admin account restricted to the Open Pod sample library.
    // The website, App Review and personal accounts have separate logins.
    static let demoAddress = "https://open-pod.de/demo-music"
    static var demo: Server { try! Server(demoAddress,"demo","OpenPod-Demo-2026") }
    private enum CodingKeys:String,CodingKey { case address,user,password }
    private let local = DemoLibrary()
    var sessionForRequests: URLSession { isDemo ? local.session : Self.session }
    func endDemo() {
        guard isDemo else { return }
        local.session.invalidateAndCancel()
        for prefix in ["resume.","radioFavorites.","folder."] {
            UserDefaults.standard.removeObject(forKey:prefix+scope)
        }
    }
    var isDemo: Bool { address.lowercased() == Self.demoAddress }

    init(_ address: String, _ user: String, _ password: String) throws {
        let raw = address.trimmingCharacters(in:.whitespacesAndNewlines)
        let user = user.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else { throw ConnectionIssue("Enter your Navidrome username and password.") }
        guard var c = URLComponents(string:raw.contains("://") ? raw : "https://" + raw),
              let host = c.host?.lowercased(), !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, (1...65535).contains(c.port ?? 443) else {
            throw ConnectionIssue("Enter your server address including its port and base path, without credentials or query parameters.")
        }
        let ip = host.split(separator:".").compactMap { UInt8($0) }
        let local = host == "localhost" || host.hasSuffix(".local") ||
            (ip.count == 4 && host == ip.map(String.init).joined(separator:".") &&
             (ip[0] == 10 || ip[0] == 127 || (ip[0] == 192 && ip[1] == 168) || (ip[0] == 172 && (16...31).contains(ip[1]))))
        guard c.scheme?.lowercased() == "https" || (c.scheme?.lowercased() == "http" && local) else {
            throw ConnectionIssue("Use HTTPS, or HTTP with a private LAN IP or .local hostname on a trusted network.")
        }
        c.fragment = nil
        while c.path.hasSuffix("/") { c.path.removeLast() }
        for suffix in ["/rest/ping.view","/rest/ping","/rest","/app"] where c.path.hasSuffix(suffix) {
            c.path.removeLast(suffix.count)
            break
        }
        guard let base = c.url else { throw ConnectionIssue("Invalid server URL.") }
        self.address = base.absoluteString
        self.user = user
        self.password = password
    }
    var scope:String { SHA256.hash(data:Data((address+"\n"+user).utf8)).map { String(format:"%02x",$0) }.joined() }
    var library:String { UserDefaults.standard.string(forKey:"folder."+scope) ?? "" }
    func url(_ method: String, _ args: [String:String] = [:], at endpoint:String? = nil) -> URL {
        var args = args
        if ["search3","getArtists","getAlbumList2","getRandomSongs","getStarred2"].contains(method), !library.isEmpty {
            args["musicFolderId"] = library
        }
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let token = Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format:"%02x",$0) }.joined()
        var c = URLComponents(string: endpoint ?? Routes.shared.current(self))!
        c.path = c.path + (c.path.hasSuffix("/") ? "" : "/") + "rest/" + method + ".view"
        c.queryItems = (args.merging(["u":user,"s":salt,"t":token,"v":"1.16.1","c":"Open Pod","f":"json"]) { _,new in new }).map { URLQueryItem(name:$0.key,value:$0.value) }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return c.url!
    }
    static let session = URLSession(configuration: .ephemeral)
    func radioStations() async throws -> [Reply.Radio] {
        let reply = try await get("getInternetRadioStations")
        return (reply.internetRadioStations?.internetRadioStation ?? []).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func get(_ method: String, _ args: [String:String] = [:]) async throws -> Reply {
        if isDemo { return try await local.request(self,method,args) }
        let routes = Routes.shared
        guard routes.list(self).count > 1 else { return try await read(method,args) }
        let chosen = try await routes.resolve(self)
        do { return try await read(method,args) }
        catch {
            guard method.hasPrefix("get") || ["ping","search3"].contains(method), !Task.isCancelled else { throw error }
            try await routes.resolve(self,force:true,excluding:chosen)
            return try await read(method,args)
        }
    }
    func read(_ method:String,_ args:[String:String]) async throws -> Reply {
        var request = URLRequest(url:url(method,args))
        request.timeoutInterval = 20
        let (data,response) = try await sessionForRequests.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard isDemo else { return try Self.decode(data,code) }
        // The original sample recordings still use the joined spelling in their tags.
        let catalog = String(decoding:data,as:UTF8.self)
            .replacingOccurrences(of:"\"openPod Studio\"",with:"\"Open Pod Studio\"")
            .replacingOccurrences(of:"\"openPod Sessions\"",with:"\"Open Pod Sessions\"")
        return try Self.decode(Data(catalog.utf8),code)
    }
    func post(_ method:String,_ args:[String:String],_ key:String,_ ids:[String]) async throws {
        if isDemo {
            _ = try await local.request(self,method,args,key:key,values:ids)
            return
        }
        var request = URLRequest(url:url(method,args))
        try await Routes.shared.resolve(self)
        request.url = url(method,args)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        var form = URLComponents()
        form.queryItems = ids.map { URLQueryItem(name:key,value:$0) }
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of:"+",with:"%2B").utf8)
        let (data,response) = try await sessionForRequests.data(for:request)
        _ = try Self.decode(data,(response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    static func decode(_ data:Data,_ code:Int) throws -> Reply {
        guard code == 200 else {
            let hint = code == 404 ? "Check the Navidrome base path." : [401,403].contains(code) ? "Check your login and reverse proxy permissions." : "Check server and proxy availability."
            throw ConnectionIssue("HTTP \(code). " + hint)
        }
        guard let reply = try? JSONDecoder().decode([String:Reply].self,from:data)["subsonic-response"] else {
            throw ConnectionIssue("Received HTTP 200 without a valid Subsonic response. Check the server path and proxy sign-in page.")
        }
        guard reply.status == "ok" else { throw NSError(domain:"Navidrome",code:1,userInfo:[NSLocalizedDescriptionKey:reply.error?.message ?? "Server rejected request"]) }
        return reply
    }
}
import Security
enum Vault {
    static let key: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"OpenPod.server",kSecAttrAccount as String:"active"]
    static func read() -> Server? {
        var item: CFTypeRef?
        var query = key
        query[kSecReturnData as String] = true
        let status = SecItemCopyMatching(query as CFDictionary,&item)
        // A locked Keychain is not a new install. Respect an explicit Disconnect.
        if status == errSecItemNotFound && !UserDefaults.standard.bool(forKey:"serverDisconnected") {
            return .demo
        }
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Server.self,from:data)
    }
    static func clear() throws {
        let status = SecItemDelete(key as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw NSError(domain:NSOSStatusErrorDomain,code:Int(status))
        }
        UserDefaults.standard.set(true,forKey:"serverDisconnected")
    }
    static func save(_ server: Server) throws {
        let changes: [String:Any] = [
            kSecValueData as String: try JSONEncoder().encode(server),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let item = key.merging(changes) { _, value in value }
        var status = SecItemAdd(item as CFDictionary,nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(key as CFDictionary,changes as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw NSError(domain:NSOSStatusErrorDomain,code:Int(status))
        }
        UserDefaults.standard.removeObject(forKey:"serverDisconnected")
    }
}

extension Server {
    static func playDate(_ stamp:String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return fractional.date(from:stamp) ?? ISO8601DateFormatter().date(from:stamp)
    }

    static func orderedSongs(_ songs: [Record], played: Bool) -> [Record] {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let normal = ISO8601DateFormatter()
        var seen = Set<String>()
        return songs.compactMap { song -> (Record, Date)? in
            guard let stamp = played ? song.played : song.created,
                  let date = fractional.date(from:stamp) ?? normal.date(from:stamp) else { return nil }
            return (song,date)
        }.sorted { $0.1 > $1.1 }.filter { seen.insert($0.0.id).inserted }.map { $0.0 }
    }

    func allSongs() async throws -> [Record] {
        var items = [Record]()
        var starts = Set<String>()
        while true {
            try Task.checkCancellation()
            let result = try await get("search3",["query":"","songCount":"500","songOffset":String(items.count),"artistCount":"0","albumCount":"0"])
            let batch = result.searchResult3?.song ?? []
            guard let first = batch.first, starts.insert(first.id).inserted else { break }
            items += batch
            if batch.count < 500 { break }
        }
        return items
    }

    func recentSongs(played:Bool) async throws -> [Record] {
        if played { return Self.orderedSongs(try await allSongs(),played:true) }

        let list = try await get("getAlbumList2",["type":played ? "recent" : "newest","size":"50"])
        let albums = list.albumList2?.album ?? []
        var songs = [Record]()
        for start in stride(from:0,to:albums.count,by:5) {
            try Task.checkCancellation()
            let batch = try await withThrowingTaskGroup(of:(Int,[Record]).self) { group in
                for (i,album) in albums.dropFirst(start).prefix(5).enumerated() {
                    group.addTask {
                        let response = try await self.get("getAlbum",["id":album.id])
                        return (i,response.album?.song ?? [])
                    }
                }
                var results = [(Int,[Record])]()
                for try await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
            }
            songs += batch
        }
        let sorted = Self.orderedSongs(songs,played:played)
        if !songs.isEmpty && sorted.isEmpty && played {
            throw ConnectionIssue("Navidrome returned no song play dates for these albums.")
        }
        return !played && sorted.isEmpty ? songs : sorted
    }
}

enum PlaybackTiming {
    static func duration(stream:Double?, metadata:Double?, elapsed:Double) -> Double {
        let length = [stream,metadata].compactMap { $0 }.first { $0.isFinite && $0 > 0 } ?? 0
        return max(length,elapsed)
    }
}

enum MixSeed {
    case song(Record), artist(Record), album(Record)
    var record:Record {
        switch self { case .song(let r), .artist(let r), .album(let r): return r }
    }
    var title:String {
        switch self {
        case .song(let r): return r.label + " Radio"
        case .album(let r): return (r.album ?? "Album") + " Radio"
        case .artist(let r): return (r.artist ?? "Artist") + " Radio"
        }
    }
}

extension Server {
    func mix(_ seed:MixSeed, history:[String]) async throws -> [Record] {
        let song = seed.record
        var pool = [Record]()
        if case .album = seed,let id = song.albumId {
            pool = (try? await get("getAlbum",["id":id]).album?.song) ?? []
        }
        if case .artist = seed, let id = song.artistId {
            let albums = try? await get("getArtist",["id":id]).artist?.album
            for album in (albums ?? []).shuffled().prefix(3) {
                try Task.checkCancellation()
                pool += (try? await get("getAlbum",["id":album.id]).album?.song) ?? []
            }
        }
        try Task.checkCancellation()
        if let id = song.artistId {
            pool += (try? await get("getSimilarSongs2",["id":id,"count":"30"]).similarSongs2?.song) ?? []
        }
        try Task.checkCancellation()
        if case .song = seed, let genre = song.genre, !genre.isEmpty {
            let matches = try? await get("getRandomSongs",["genre":genre,"size":"30"]).randomSongs?.song
            pool.insert(contentsOf:matches ?? [],at:0)
        }
        try Task.checkCancellation()
        let preferred = Set(pool.map(\.id))
        if preferred.subtracting(history.suffix(20)).count < 5 {
            pool += (try? await get("getRandomSongs",["size":"40"]).randomSongs?.song) ?? []
        }
        try Task.checkCancellation()
        var seen = Set(history.suffix(1))
        let unique = pool.filter { seen.insert($0.id).inserted }
        let recent = Set(history.suffix(20))
        let fresh = unique.filter { !recent.contains($0.id) }
        let candidates = fresh.isEmpty ? unique : fresh
        let ranked = candidates.shuffled().sorted { a,b in
            func score(_ r:Record) -> Int {
                guard preferred.contains(r.id) else { return -1 }
                switch seed {
                case .artist: return r.artistId != nil && r.artistId == song.artistId ? 1 : 0
                case .song,.album: return (r.genre != nil && r.genre == song.genre ? 2 : 0) + (r.albumId != nil && r.albumId == song.albumId ? 1 : 0)
                }
            }
            return score(a) > score(b)
        }
        guard !ranked.isEmpty else { throw ConnectionIssue("No more songs available for this station.") }
        return Array(ranked.prefix(12))
    }
}
