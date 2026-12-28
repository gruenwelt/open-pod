import Foundation

/// Pure data and ordering helpers shared by the CarPlay browser. Kept free of
/// UIKit/CarPlay imports so `Tests/CarChecks.swift` can exercise them directly.

struct CarCounts: Codable {
    var playlists: Int?
    var albums: Int?
    var artists: Int?
    var songs: Int?
    var recentlyAdded: Int?
    var recentlyPlayed: Int?
    var favorites: Int?
    var downloads: Int?
    var radio: Int?
}

struct CarSnapshot: Codable {
    var recentSongs = [Record]()
    var recentAlbums = [Record]()
    var newestAlbums = [Record]()
    var stations = [Reply.Radio]()
    var recentStationIDs = [String]()
    var counts = CarCounts()
    var updated: Date?

    static let maxRecentSongs = 50
    static let maxRecentAlbums = 12
    static let maxRecentStations = 12
    static let maxNewestAlbums = 12

    mutating func notePlayed(_ song: Record, at date: Date = Date()) {
        var played = song
        played.played = CarDate.string(date)
        played.resultType = nil
        recentSongs.removeAll { $0.id == played.id }
        recentSongs.insert(played, at: 0)
        if recentSongs.count > Self.maxRecentSongs { recentSongs.removeLast(recentSongs.count - Self.maxRecentSongs) }
        rebuildRecentAlbums()
    }

    mutating func rebuildRecentAlbums() {
        recentAlbums = Self.recentAlbums(from: recentSongs, limit: Self.maxRecentAlbums)
    }

    mutating func noteStation(_ id: String) {
        guard !id.isEmpty else { return }
        recentStationIDs.removeAll { $0 == id }
        recentStationIDs.insert(id, at: 0)
        if recentStationIDs.count > Self.maxRecentStations {
            recentStationIDs.removeLast(recentStationIDs.count - Self.maxRecentStations)
        }
    }

    static func recentAlbums(from songs: [Record], limit: Int) -> [Record] {
        var seen = Set<String>()
        var result = [Record]()
        for song in songs {
            guard let id = song.albumId, !id.isEmpty, seen.insert(id).inserted else { continue }
            result.append(Record(id: id, name: song.album, artist: song.artist, coverArt: song.coverArt))
            if result.count >= limit { break }
        }
        return result
    }

    static func mergeRecentSongs(server: [Record], session: [Record], limit: Int = maxRecentSongs) -> [Record] {
        let ordered = Server.orderedSongs(server + session, played: true)
        return Array(ordered.prefix(limit))
    }

    /// Favorites first, then recently played stations, then the rest of the
    /// alphabetically sorted station list. The resulting order is also the
    /// order Next/Previous use while listening.
    func radioShelf(favorites: Set<String>, limit: Int = 8) -> [Reply.Radio] {
        guard limit > 0, !stations.isEmpty else { return [] }
        var seen = Set<String>()
        var result = [Reply.Radio]()
        func add(_ station: Reply.Radio) {
            guard result.count < limit, seen.insert(station.id).inserted else { return }
            result.append(station)
        }
        for station in stations where favorites.contains(station.id) { add(station) }
        let byID = Dictionary(stations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in recentStationIDs {
            if let station = byID[id] { add(station) }
        }
        for station in stations { add(station) }
        return result
    }

    func recentStations(limit: Int = 8) -> [Reply.Radio] {
        let byID = Dictionary(stations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = [Reply.Radio]()
        for id in recentStationIDs {
            if let station = byID[id] { result.append(station) }
            if result.count >= limit { break }
        }
        return result
    }
}

enum CarDate {
    static func string(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

enum CarSnapshotFiles {
    private static func directory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "OpenPodCar", directoryHint: .isDirectory)
    }
    private static func file(_ scope: String) -> URL? {
        guard !scope.isEmpty else { return nil }
        return directory()?.appending(path: scope + ".json")
    }
    static func load(scope: String) -> CarSnapshot? {
        guard let url = file(scope), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CarSnapshot.self, from: data)
    }
    static func save(_ snapshot: CarSnapshot, scope: String) {
        guard let url = file(scope) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {}
    }
}

enum CarFormat {
    static func duration(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remaining = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, remaining) }
        return String(format: "%d:%02d", minutes, remaining)
    }

    static func totalDuration(_ songs: [Record]) -> String? {
        let values = songs.compactMap(\.duration)
        guard !values.isEmpty else { return nil }
        return duration(values.reduce(0, +))
    }

    static func joined(_ parts: [String?], separator: String = " · ") -> String? {
        let values = parts.compactMap { value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        return values.isEmpty ? nil : values.joined(separator: separator)
    }
}

enum CarQueue {
    /// Upcoming songs strictly after the current index.
    static func upcoming(queue: [Record], index: Int) -> [Record] {
        guard queue.indices.contains(index), index + 1 < queue.count else { return [] }
        return Array(queue[(index + 1)...])
    }

    /// The other stations in remembered browse order, wrapping past the end.
    static func radioFollowing(stations: [Reply.Radio], current: String?) -> [Reply.Radio] {
        guard stations.count > 1 else { return [] }
        guard let current, let position = stations.firstIndex(where: { $0.id == current }) else {
            return stations
        }
        return (1..<stations.count).map { stations[(position + $0) % stations.count] }
    }
}

struct CarSearchLocal {
    var songs = [Record]()
    var albums = [Record]()
    var artists = [Record]()
    var stations = [Reply.Radio]()
    var isEmpty: Bool { songs.isEmpty && albums.isEmpty && artists.isEmpty && stations.isEmpty }
}

enum CarSearchTop {
    case album(Record)
    case song(Record)
    case station(Reply.Radio)
    case artist(Record)
}

enum CarSearch {
    static func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func tokens(_ query: String) -> [String] {
        normalize(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    static func score(query: String, title: String, extra: String = "") -> Int {
        let q = normalize(query)
        guard !q.isEmpty else { return 0 }
        let name = normalize(title)
        let all = normalize(title + " " + extra)
        if name == q { return 100 }
        if name.hasPrefix(q) { return 85 }
        if name.contains(q) { return 70 }
        if all.contains(q) { return 50 }
        let parts = tokens(q)
        guard !parts.isEmpty, parts.allSatisfy({ all.contains($0) }) else { return 0 }
        return 30
    }

    static func local(query: String, songs: [Record], albums: [Record], artists: [Record],
                      stations: [Reply.Radio]) -> CarSearchLocal {
        let q = normalize(query)
        guard !q.isEmpty else { return CarSearchLocal() }
        var result = CarSearchLocal()
        var songIDs = Set<String>()
        for song in songs where score(query: q, title: song.label, extra: [song.artist, song.album].compactMap { $0 }.joined(separator: " ")) > 0 {
            if songIDs.insert(song.id).inserted { result.songs.append(song) }
        }
        var albumIDs = Set<String>()
        for album in albums where score(query: q, title: album.label, extra: album.artist ?? "") > 0 {
            if albumIDs.insert(album.id).inserted { result.albums.append(album) }
        }
        var artistKeys = Set<String>()
        for artist in artists {
            let key = artist.id.isEmpty ? artist.label.lowercased() : artist.id
            guard score(query: q, title: artist.label) > 0, artistKeys.insert(key).inserted else { continue }
            result.artists.append(artist)
        }
        for station in stations {
            let info = station.info
            let extra = ([station.name] + info.tags).joined(separator: " ")
            if score(query: q, title: info.title, extra: extra) > 0 { result.stations.append(station) }
        }
        return result
    }

    /// Picks one smart top result. Ties prefer albums, then songs, stations and artists.
    static func top(query: String, songs: [Record], albums: [Record], artists: [Record],
                    stations: [Reply.Radio]) -> CarSearchTop? {
        guard !normalize(query).isEmpty else { return nil }
        var best: (score: Int, priority: Int, value: CarSearchTop)?
        func consider(_ score: Int, _ priority: Int, _ value: @autoclosure () -> CarSearchTop) {
            guard score > 0 else { return }
            if let current = best {
                if score > current.score || (score == current.score && priority < current.priority) {
                    best = (score, priority, value())
                }
            } else {
                best = (score, priority, value())
            }
        }
        for album in albums {
            consider(score(query: query, title: album.label, extra: album.artist ?? ""), 0, .album(album))
        }
        for song in songs {
            let extra = [song.artist, song.album].compactMap { $0 }.joined(separator: " ")
            consider(score(query: query, title: song.label, extra: extra), 1, .song(song))
        }
        for station in stations {
            let info = station.info
            let extra = ([station.name] + info.tags).joined(separator: " ")
            consider(score(query: query, title: info.title, extra: extra), 2, .station(station))
        }
        for artist in artists {
            consider(score(query: query, title: artist.label), 3, .artist(artist))
        }
        return best?.value
    }
}

enum StationInitials {
    static func make(_ rawName: String) -> String {
        let title = StationName(rawName).title
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.count >= 2 {
            return (String(words[0].prefix(1)) + String(words[1].prefix(1))).uppercased()
        }
        if let word = words.first {
            return String(word.prefix(2)).uppercased()
        }
        return "R"
    }
}
