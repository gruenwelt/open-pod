import AppIntents
import Foundation

enum PodAction:String,AppEnum {
    case toggle, next, previous, shuffle, favorites, downloads, resume, radio, music, recent, lastStation
    static let typeDisplayRepresentation:TypeDisplayRepresentation = "Playback action"
    static let caseDisplayRepresentations:[Self:DisplayRepresentation] = [
        .music:"Play music",.recent:"Recently added",.lastStation:"Last radio station",.toggle:"Play or pause",.next:"Next song",.previous:"Previous song",
        .radio:"Play radio",.resume:"Resume playback",.shuffle:"Shuffle library",.favorites:"Play favorites",.downloads:"Play downloads"
    ]
}

struct PodControl:AudioPlaybackIntent {
    static var title:LocalizedStringResource = "Control playback"
    @Parameter(title:"Action") var action:PodAction
    init() {}
    init(_ value:PodAction) { action = value }

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET
        try await Player.shared.runAction(action)
        #endif
        return .result()
    }
}

#if !WIDGET
import Intents

enum LibraryKind:String,AppEnum {
    case artist, album, playlist
    static let typeDisplayRepresentation:TypeDisplayRepresentation = "Library item"
    static let caseDisplayRepresentations:[Self:DisplayRepresentation] = [.artist:"Artist",.album:"Album",.playlist:"Playlist"]
}

struct PlayCollection:AudioPlaybackIntent {
    static var title:LocalizedStringResource = "Play library collection"
    @Parameter(title:"Type") var kind:LibraryKind
    @Parameter(title:"Name") var name:String
    @MainActor func perform() async throws -> some IntentResult {
        try await Player.shared.collection(kind,name)
        return .result()
    }
}

extension Player {
    @MainActor func collection(_ kind:LibraryKind,_ name:String,artist:String? = nil) async throws {
        guard let source = librarySource ?? Vault.read() else { throw PlaybackProblem.unavailable }
        guard !Options.enabled("localPlayback") else { throw PlaybackProblem.offline }
        let token = generation
        let term = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { throw PlaybackProblem.empty }
        let rows:[Record]
        if kind == .playlist {
            let lists = try await source.get("getPlaylists").playlists?.playlist ?? []
            let list = try ShortcutLookup.match(lists,term) { $0.label }
            rows = try await source.get("getPlaylist",["id":list.id]).playlist?.entry ?? []
        } else {
            let found = try await source.get("search3",["query":term,"artistCount":"100","albumCount":"100","songCount":"0"]).searchResult3
            var items = (kind == .artist ? found?.artist : found?.album) ?? []
            if kind == .album,let artist,!artist.isEmpty { items = items.filter { $0.artist?.localizedCaseInsensitiveContains(artist) == true } }
            let match = try ShortcutLookup.match(items,term) { $0.label }
            rows = try await Media.shared.songs(source,for:kind == .artist ? .artist(id:match.id,name:match.label) : .album(id:match.id,name:match.label))
        }
        try Task.checkCancellation()
        guard token == generation,Vault.read()?.scope == source.scope,!Options.enabled("localPlayback") else { throw CancellationError() }
        guard !rows.isEmpty else { throw PlaybackProblem.empty }
        start(rows,0,source)
        if Options.enabled("siriPause") && playing { toggle() }
    }
}

private func collectionKind(_ type:INMediaItemType?) -> LibraryKind? {
    switch type {
    case .artist: return .artist
    case .album: return .album
    case .playlist: return .playlist
    default: return nil
    }
}


private enum SiriNames {
    @MainActor static func lookup(_ name:String) async throws -> INMediaItem? {
        guard let source = Vault.read(),!Options.enabled("localPlayback") else { return nil }
        let priority = Options.store.string(forKey:"siriPriority") ?? "Automatic"
        let found = try await source.get("search3",["query":name,"artistCount":"40","albumCount":"40","songCount":"40"]).searchResult3
        var options:[(String,INMediaItemType,[Record])] = [
            ("Song",.song,found?.song ?? []), ("Artist",.artist,found?.artist ?? []), ("Album",.album,found?.album ?? [])
        ]
        if priority == "Playlist" || !options.contains(where:{ $0.2.contains { $0.label.localizedCaseInsensitiveCompare(name) == .orderedSame } }) {
            let lists = try? await source.get("getPlaylists").playlists?.playlist
            options.append(("Playlist",.playlist,lists ?? []))
        }
        if priority == "Station" || !options.contains(where:{ $0.2.contains { $0.label.localizedCaseInsensitiveCompare(name) == .orderedSame } }) {
            let stations = try? await source.radioStations()
            options.append(("Station",.radioStation,stations?.map(\.record) ?? []))
        }
        if let index = options.firstIndex(where:{ $0.0 == priority }) { let preferred = options.remove(at:index); options.insert(preferred,at:0) }
        guard Vault.read()?.scope == source.scope else { throw CancellationError() }
        for (_,type,rows) in options {
            let matches = rows.filter { $0.label.localizedCaseInsensitiveCompare(name) == .orderedSame }
            if matches.count > 1 { return nil }
            if let row = matches.first {
                return INMediaItem(identifier:source.scope+"|"+row.id,title:row.label,type:type,artwork:nil,artist:row.artist)
            }
        }
        return nil
    }
}

final class PodMediaHandler:NSObject,INPlayMediaIntentHandling {
    func resolveMediaItems(for intent:INPlayMediaIntent,with completion:@escaping ([INPlayMediaMediaItemResolutionResult])->Void) {
        Task { @MainActor in
            let search = intent.mediaSearch
            let name = search?.mediaName ?? intent.mediaItems?.first?.title ?? ""
            if let search,let kind = collectionKind(search.mediaType) {
                let title = kind == .artist ? search.artistName ?? name : kind == .album ? search.albumName ?? name : name
                guard !title.isEmpty else { completion([.needsValue()]); return }
                completion([.success(with:INMediaItem(identifier:nil,title:title,type:search.mediaType,artwork:nil,artist:search.artistName))])
                return
            }
            if search?.mediaType == .radioStation || intent.mediaItems?.first?.type == .radioStation {
                completion([.success(with:INMediaItem(identifier:nil,title:name,type:.radioStation,artwork:nil))])
                return
            }
            guard !name.isEmpty else { completion([.needsValue()]); return }
            do {
                if search?.mediaType != .song, search?.artistName == nil,let match = try await SiriNames.lookup(name) {
                    completion([.success(with:match)])
                    return
                }
                let songs = try await SongQuery().entities(matching:name)
                let matches = songs.filter { song in
                    guard let artist = search?.artistName,!artist.isEmpty else { return true }
                    return song.artist.localizedCaseInsensitiveContains(artist)
                }.map { INMediaItem(identifier:$0.id,title:$0.title,type:.song,artwork:nil,artist:$0.artist) }
                if matches.count > 1 { completion([.disambiguation(with:Array(matches.prefix(10)))]) }
                else if let match = matches.first { completion([.success(with:match)]) }
                else { completion([.unsupported()]) }
            } catch { completion([.unsupported()]) }
        }
    }

    func handle(intent:INPlayMediaIntent,completion:@escaping (INPlayMediaIntentResponse)->Void) {
        Task { @MainActor in
            var item = intent.mediaItems?.first
            let name = item?.title ?? intent.mediaSearch?.mediaName ?? ""
            do {
                if item == nil,intent.mediaSearch?.mediaType == .unknown,!name.isEmpty {
                    item = try await SiriNames.lookup(name)
                }
                if let id = item?.identifier,id.contains("|"),let source = Vault.read(),!id.hasPrefix(source.scope+"|") { throw CancellationError() }
                if let kind = collectionKind(item?.type) ?? collectionKind(intent.mediaSearch?.mediaType) {
                    try await Player.shared.collection(kind,name,artist:intent.mediaSearch?.artistName)
                } else if item?.type == .radioStation || intent.mediaSearch?.mediaType == .radioStation {
                    try await Player.shared.runAction(.radio,name:name.isEmpty || name.lowercased() == "radio" ? nil : name)
                } else if name.isEmpty {
                    try await Player.shared.runAction(.music)
                } else {
                    let identifier:String
                    if let id = item?.identifier, id.contains("|") { identifier = id }
                    else {
                        let songs = try await SongQuery().entities(matching:name)
                        identifier = try ShortcutLookup.match(songs,name) { $0.title }.id
                    }
                    try await Player.shared.runAction(.resume,name:name,songID:identifier)
                }
                completion(INPlayMediaIntentResponse(code:.success,userActivity:nil))
            } catch { completion(INPlayMediaIntentResponse(code:.failure,userActivity:nil)) }
        }
    }
}

struct PlayStationByName:AudioPlaybackIntent {
    static var title:LocalizedStringResource = "Play radio station"
    @Parameter(title:"Station",requestValueDialog:"Which radio station?") var name:String
    static var parameterSummary: some ParameterSummary { Summary("Play station \(\.$name)") }
    @MainActor func perform() async throws -> some IntentResult {
        try await Player.shared.runAction(.radio, name:name)
        return .result()
    }
}
struct ShortcutSong:AppEntity {
    static let typeDisplayRepresentation:TypeDisplayRepresentation = "Song"
    static let defaultQuery = SongQuery()
    let id:String
    let title:String
    let artist:String
    init(_ song:Record,_ server:Server) {
        id = server.scope+"|"+song.id
        title = song.label
        artist = song.artist ?? ""
    }
    var displayRepresentation:DisplayRepresentation {
        DisplayRepresentation(title:"\(title)",subtitle:"\(artist)")
    }
}

struct SongQuery:EntityStringQuery {
    @MainActor private func find(_ term:String,ids:Set<String>? = nil) async throws -> [ShortcutSong] {
        guard let source = Vault.read() else { throw PlaybackProblem.unavailable }
        let offline = Options.enabled("localPlayback")
        let rows:[Record]
        if offline { rows = Media.shared.offlineSongs(source) }
        else if ids != nil { rows = try await source.allSongs() }
        else { rows = try await source.get("search3",["query":term,"songCount":"100","artistCount":"0","albumCount":"0"]).searchResult3?.song ?? [] }
        guard Vault.read()?.scope == source.scope,offline == Options.enabled("localPlayback") else { throw CancellationError() }
        let entries = rows.map { ShortcutSong($0,source) }
        if let ids { return entries.filter { ids.contains($0.id) } }
        if term.isEmpty { return Array(entries.prefix(20)) }
        let exact = entries.filter { $0.title.localizedCaseInsensitiveCompare(term) == .orderedSame }
        return exact.isEmpty ? entries.filter { $0.title.localizedCaseInsensitiveContains(term) } : exact
    }
    func entities(for identifiers:[String]) async throws -> [ShortcutSong] {
        guard !identifiers.isEmpty else { return [] }
        return try await find("",ids:Set(identifiers))
    }
    func entities(matching string:String) async throws -> [ShortcutSong] {
        try await find(string.trimmingCharacters(in:.whitespacesAndNewlines))
    }
    func suggestedEntities() async throws -> [ShortcutSong] { try await find("") }
}

struct PlaySongByName:AudioPlaybackIntent {
    static var title:LocalizedStringResource = "Play a song"
    @Parameter(title:"Song",requestValueDialog:"Which song?") var song:ShortcutSong
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$song)") }
    @MainActor func perform() async throws -> some IntentResult {
        try await Player.shared.runAction(.resume,name:song.title,songID:song.id)
        return .result()
    }
}

enum SiriTransport:String,AppEnum {
    case next, previous, toggle, downloads
    static let typeDisplayRepresentation:TypeDisplayRepresentation = "Playback command"
    static let caseDisplayRepresentations:[Self:DisplayRepresentation] = [.next:"Next song",.previous:"Previous song",.toggle:"Toggle playback",.downloads:"Play downloads"]
}
struct SiriTransportIntent:AudioPlaybackIntent {
    static var title:LocalizedStringResource = "Playback controls"
    @Parameter(title:"Command") var command:SiriTransport
    @MainActor func perform() async throws -> some IntentResult {
        try await Player.shared.runAction(PodAction(rawValue:command.rawValue) ?? .toggle)
        return .result()
    }
}
struct PodShortcuts:AppShortcutsProvider {
    static var appShortcuts:[AppShortcut] {
        AppShortcut(intent:PodControl(.radio),phrases:["Play radio in \(.applicationName)"],shortTitle:"Play radio",systemImageName:"radio")
        AppShortcut(intent:PodControl(.resume),phrases:["Resume playback in \(.applicationName)","Pick up where I left off in \(.applicationName)"],shortTitle:"Resume playback",systemImageName:"play.fill")
        AppShortcut(intent:PlayStationByName(),phrases:["Play a station in \(.applicationName)"],shortTitle:"Play a station",systemImageName:"antenna.radiowaves.left.and.right")
        AppShortcut(intent:PlaySongByName(),phrases:["Play song \(\.$song) in \(.applicationName)","Play \(\.$song) in \(.applicationName)","Play a song in \(.applicationName)"],shortTitle:"Play a song",systemImageName:"music.note")
        AppShortcut(intent:PodControl(.shuffle), phrases:["Shuffle music in \(.applicationName)","Shuffle my library in \(.applicationName)"],shortTitle:"Shuffle library",systemImageName:"shuffle")
        AppShortcut(intent:PodControl(.favorites), phrases:["Play favorites in \(.applicationName)"],shortTitle:"Play favorites",systemImageName:"heart.fill")
        AppShortcut(intent:PodControl(.music),phrases:["Play music in \(.applicationName)"],shortTitle:"Play music",systemImageName:"music.note.list")
        AppShortcut(intent:PodControl(.lastStation),phrases:["Play my last radio station in \(.applicationName)","Play last played radio station in \(.applicationName)"],shortTitle:"Last radio station",systemImageName:"clock")
        AppShortcut(intent:SiriTransportIntent(),phrases:["\(\.$command) in \(.applicationName)"],shortTitle:"Playback controls",systemImageName:"playpause")
        AppShortcut(intent:PodControl(.recent),phrases:["Play something new in \(.applicationName)","Play recently added in \(.applicationName)"],shortTitle:"Recently added",systemImageName:"sparkles")
    }
}

enum PlaybackProblem:LocalizedError {
    case unavailable,empty,offline
    var errorDescription:String? {
        switch self {
        case .unavailable: return "Open the app and connect to a server first."
        case .empty: return "No playable songs found."
        case .offline: return "Exit offline mode to use this shortcut."
        }
    }
}

enum ShortcutLookup {
    static func match<T>(_ items:[T],_ term:String,label:(T)->String) throws -> T {
        let exact = items.filter { label($0).localizedCaseInsensitiveCompare(term) == .orderedSame }
        let matches = exact.isEmpty ? items.filter { label($0).localizedCaseInsensitiveContains(term) } : exact
        guard let first = matches.first else { throw ConnectionIssue("No match in this library.") }
        guard matches.count == 1 else { throw ConnectionIssue("Several matches. Use the full name or add the artist in Shortcuts.") }
        return first
    }
}

extension Player {
    @MainActor func runAction(_ action:PodAction, name:String? = nil,songID:String? = nil,fromWidget:Bool = false) async throws {
        let prefs = Options.store
        let scope = (librarySource ?? Vault.read())?.scope ?? ""
        if action == .music {
            let mode = prefs.string(forKey:"siriMusic") ?? "resume"
            if mode == "playlist" { try await collection(.playlist,prefs.string(forKey:"siriPlaylist."+scope) ?? ""); return }
            if mode == "resume",track == nil,prefs.data(forKey:"resume."+scope) == nil,!Options.enabled("radioLast."+scope) {
                try await runAction(.shuffle); return
            }
            try await runAction(mode == "shuffle" ? .shuffle : .resume); return
        }
        switch action {
        case .resume where name == nil && track != nil: if !playing { toggle() }; return
        case .toggle where track != nil: toggle(); return
        case .next,.previous:
            guard radio ? canStepStation : !queue.isEmpty else { throw PlaybackProblem.empty }
            skip(action == .next ? 1 : -1)
            return
        default: break
        }
        guard let source = librarySource ?? Vault.read() else { throw PlaybackProblem.unavailable }
        let offline = Options.enabled("localPlayback")
        let token = generation
        let songs:[Record]
        let last = Options.store.string(forKey:"lastRadio."+source.scope)
        let term = name?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        if name != nil && term.isEmpty { throw ConnectionIssue("Please provide a name.") }
        let favoriteRadio = !fromWidget && action == .favorites && prefs.bool(forKey:"siriRadioFavorites")
        if action == .radio || action == .lastStation || favoriteRadio || (action == .resume && name == nil && Options.enabled("radioLast."+source.scope)) {
            guard !offline else { throw PlaybackProblem.offline }
            let stations = try await source.radioStations()
            try Task.checkCancellation()
            guard token == generation, Vault.read()?.scope == source.scope,!Options.enabled("localPlayback") else { throw CancellationError() }
            let chosen:Reply.Radio?
            let preferred = prefs.string(forKey:"siriStation."+source.scope) ?? ""
            if name != nil {
                chosen = try ShortcutLookup.match(stations,term) { $0.displayName }
            } else if favoriteRadio {
                RadioFavorites.shared.use(source)
                let favorites = stations.filter { RadioFavorites.shared.isFavorite($0.id) }
                guard let first = favorites.first else { throw ConnectionIssue("No favorite stations.") }
                try station(first,source,list:favorites)
                return
            } else if action == .radio && !preferred.isEmpty {
                chosen = stations.first { $0.id == preferred }
            } else {
                chosen = stations.first { $0.id == last } ?? (action == .radio ? stations.first : nil)
            }
            guard let chosen else { throw ConnectionIssue("No available radio station.") }
            try station(chosen,source,list:stations)
            return
        } else if name != nil {
            let results:[Record]
            if offline { results = Media.shared.offlineSongs(source) }
            else { results = try await source.get("search3",["query":term,"songCount":"100","artistCount":"0","albumCount":"0"]).searchResult3?.song ?? [] }
            guard let selected = results.first(where:{ source.scope+"|"+$0.id == songID }) else { throw PlaybackProblem.empty }
            songs = [selected]
        } else if action == .resume {
            guard let data = Options.store.data(forKey:"resume."+source.scope),
                  let mark = try? JSONDecoder().decode(ResumePoint.self,from:data) else { throw ConnectionIssue("No previous playback to resume.") }
            if offline && !Media.shared.offlineSongs(source).contains(where:{ $0.id == mark.song.id }) { throw PlaybackProblem.offline }
            guard Vault.read()?.scope == source.scope else { throw CancellationError() }
            pendingSeek = mark.seconds
            start([mark.song],0,source)
            return
        } else if action == .recent {
            guard !offline else { throw PlaybackProblem.offline }
            songs = try await source.recentSongs(played:false)
        } else if action == .favorites {
            guard !offline else { throw PlaybackProblem.offline }
            songs = try await source.get("getStarred2").starred2?.song ?? []
        } else if action == .downloads || offline {
            songs = action == .downloads ? Media.shared.permanentSongs(source) : Media.shared.offlineSongs(source)
        } else if action == .toggle, let data = Options.store.data(forKey:"resume."+source.scope),
                  let mark = try? JSONDecoder().decode(ResumePoint.self,from:data) {
            pendingSeek = mark.seconds
            songs = [mark.song]
        } else {
            songs = try await source.get("getRandomSongs",["size":"50"]).randomSongs?.song ?? []
        }
        try Task.checkCancellation()
        guard token == generation, Vault.read()?.scope == source.scope, offline == Options.enabled("localPlayback") else { throw CancellationError() }
        guard !songs.isEmpty else { throw PlaybackProblem.empty }
        start(action == .shuffle ? songs.shuffled() : songs,0,source)
        if !fromWidget && Options.enabled("siriPause") && action != .toggle && (action != .resume || name != nil) && playing { toggle() }
    }
}
#endif
