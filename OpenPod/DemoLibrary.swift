import Foundation

/// Session-only state backed by the same local recordings as the tour.
actor DemoLibrary {
    nonisolated let session = URLSession(configuration: .ephemeral)
    static let tracks = ["Golden Hour","Sea Glass","City Lights"].enumerated().map { index,title in
        Record(id:String(index+1),title:title,artist:"Open Pod Studio",album:"Open Pod Sessions",
               genre:["Electronic","Acoustic","Jazz"][index],duration:24,albumId:"sessions",
               artistId:"studio",suffix:"mp3",track:index+1)
    }
    static func audio(_ id:String) -> URL {
        let number = tracks.first(where: { $0.id == id })?.id ?? "1"
        return Bundle.main.bundleURL.appendingPathComponent("Tour.bundle/demo-"+number+".mp3")
    }
    static var art:URL { Bundle.main.bundleURL.appendingPathComponent("Tour.bundle/Radio.png") }
    private var songs = Dictionary(uniqueKeysWithValues:tracks.map { ($0.id,$0) })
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
        case "getLyricsBySongId":
            #if DEBUG
            if id == "1", let data = ProcessInfo.processInfo.environment["POD_TEST_LYRICS"]?.data(using:.utf8) {
                result.lyricsList = try JSONDecoder().decode(Reply.LyricsList.self,from:data)
            }
            #endif
            break
        case "ping","getMusicFolders","getArtistInfo2": break
        case "getInternetRadioStations":
            result.internetRadioStations = .init(internetRadioStation:[
                .init(id:"sample",name:"Open Pod Radio [Demo]",streamUrl:"openpod-demo://radio",coverArt:"demo-radio")
            ])
        case "getGenres":
            result.genres = .init(genre:Self.tracks.compactMap { $0.genre.map { Reply.Genres.Genre(value:$0) } })
        case "getAlbum": result.album = .init(song:Self.tracks)
        case "getRandomSongs": result.randomSongs = .init(song:Self.tracks.shuffled())
        case "getSimilarSongs2": result.similarSongs2 = .init(song:Self.tracks.filter { $0.id != id })
        case "search3","getArtists","getArtist","getAlbumList2":
            let artist = Record(id:"studio",name:"Open Pod Studio")
            let album = Record(id:"sessions",name:"Open Pod Sessions",artist:artist.label,artistId:artist.id)
            let term = args["query"] ?? ""
            func matches(_ item:Record) -> Bool {
                term.isEmpty || [item.label,item.artist ?? "",item.album ?? "",item.genre ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(term) }
            }
            result.artists = .init(index:[.init(name:"O",artist:[artist])])
            result.artist = .init(album:[album])
            result.albumList2 = .init(album:(Int(args["offset"] ?? "") ?? 0) == 0 ? [album] : [])
            result.searchResult3 = .init(artist:args["artistCount"] == "0" ? [] : [artist].filter(matches),
                album:args["albumCount"] == "0" ? [] : [album].filter(matches),
                song:args["songCount"] == "0" ? [] : Array(Self.tracks.filter(matches).dropFirst(max(0,Int(args["songOffset"] ?? "") ?? 0))))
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
