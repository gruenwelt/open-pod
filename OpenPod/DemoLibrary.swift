import Foundation

/// One in-memory library per demo connection. Only catalog reads leave the phone.
/// The server enforces the same read-only boundary for older clients.
actor DemoLibrary {
    nonisolated let session = URLSession(configuration: .ephemeral)
    private var songs = [String:Record]()
    private var favorites = Set<String>()
    private var ratings = [String:Int]()
    private var lists = [Record]()
    private var entries = [String:[String]]()
    private var queue: Reply.Queue?
    private var marks = [Reply.Bookmark]()

    private func decorated(_ item: Record) -> Record {
        var copy = item
        copy.starred = favorites.contains(item.id) ? "local" : nil
        copy.userRating = ratings[item.id]
        return copy
    }

    private func records(_ ids: [String]) -> [Record] {
        ids.compactMap { songs[$0] }.map(decorated)
    }

    func request(_ server: Server, _ method: String, _ args: [String:String],
                 key: String = "", values: [String] = []) async throws -> Reply {
        try Task.checkCancellation()
        var result = Reply(status:"ok")
        let id = args["id"] ?? ""
        let listID = args["playlistId"] ?? id
        switch method {
        case "star": favorites.insert(id)
        case "unstar": favorites.remove(id)
        case "setRating": ratings[id] = Int(args["rating"] ?? "")
        case "getStarred2": result.starred2 = .init(song:records(favorites.sorted()))
        case "getPlaylists": result.playlists = .init(playlist:lists)
        case "getPlaylist": result.playlist = .init(id:id,entry:records(entries[id] ?? []))
        case "createPlaylist":
            let target = args["playlistId"] ?? UUID().uuidString
            let name = args["name"] ?? ""
            if args["playlistId"] == nil { lists.append(Record(id:target,name:name)) }
            entries[target] = args["songId"].map { [$0] } ?? values
            result.playlist = .init(id:target,name:name)
        case "updatePlaylist":
            if let name = args["name"], let i = lists.firstIndex(where:{ $0.id == listID }) {
                lists[i].name = name
            }
            if let song = args["songIdToAdd"] { entries[listID, default:[]].append(song) }
            if key == "songIdToAdd" { entries[listID, default:[]].append(contentsOf:values) }
            if key == "songIndexToRemove" {
                for index in values.compactMap(Int.init).sorted(by:>) {
                    if entries[listID]?.indices.contains(index) == true { entries[listID]?.remove(at:index) }
                }
            }
        case "deletePlaylist":
            lists.removeAll { $0.id == listID }
            entries[listID] = nil
        case "savePlayQueue":
            queue = .init(entry:records(values),current:args["current"],position:Double(args["position"] ?? ""))
        case "getPlayQueue": result.playQueue = queue
        case "getBookmarks": result.bookmarks = .init(bookmark:marks)
        case "createBookmark","deleteBookmark":
            marks.removeAll { $0.entry.id == id }
            if method == "createBookmark", let song = songs[id] {
                marks.append(.init(entry:song,position:Double(args["position"] ?? "") ?? 0))
            }
        case "scrobble": break
        case "search3":
            // Fetch the same three samples for every search. Keep the term local.
            result = try await server.read("search3",["query":"","songCount":"500","artistCount":"500","albumCount":"500"])
            let term = args["query"] ?? ""
            func matches(_ item: Record) -> Bool {
                term.isEmpty || [item.label,item.artist ?? "",item.album ?? "",item.genre ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(term) }
            }
            if var list = result.searchResult3 {
                list.song = list.song?.filter(matches)
                list.artist = list.artist?.filter(matches)
                list.album = list.album?.filter(matches)
                result.searchResult3 = list
            }
        case "ping","getMusicFolders","getInternetRadioStations","getLyricsBySongId",
             "getArtists","getArtist","getArtistInfo2","getAlbum","getAlbumList2",
             "getGenres","getSimilarSongs2","getRandomSongs":
            result = try await server.read(method,args)
        default: throw ConnectionIssue("Server rejected request")
        }
        func remember(_ item:Record) -> Record {
            songs[item.id] = item
            return decorated(item)
        }
        let search = result.searchResult3?.song?.map(remember)
        let album = result.album?.song?.map(remember)
        let random = result.randomSongs?.song?.map(remember)
        let similar = result.similarSongs2?.song?.map(remember)
        result.searchResult3?.song = search
        result.album?.song = album
        result.randomSongs?.song = random
        result.similarSongs2?.song = similar
        return result
    }
}
