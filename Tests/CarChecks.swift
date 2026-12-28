import Foundation

// Pure checks for the CarPlay data helpers. No network, UIKit or CarPlay required.
@main struct CarChecks {
    static func song(_ id: String, _ title: String, artist: String? = "Artist",
                     album: String? = "Album", albumId: String? = nil,
                     played: String? = nil, duration: Double? = nil,
                     starred: String? = nil) -> Record {
        var record = Record(id: id, name: title)
        record.artist = artist
        record.album = album
        record.albumId = albumId
        record.played = played
        record.duration = duration
        record.starred = starred
        return record
    }

    static func main() {
        // Formatting
        precondition(CarFormat.duration(nil) == nil)
        precondition(CarFormat.duration(0) == nil)
        precondition(CarFormat.duration(-3) == nil)
        precondition(CarFormat.duration(65) == "1:05")
        precondition(CarFormat.duration(3725) == "1:02:05")
        precondition(CarFormat.totalDuration([song("a", "A", duration: 60), song("b", "B", duration: 65)]) == "2:05")
        precondition(CarFormat.totalDuration([song("a", "A")]) == nil)
        precondition(CarFormat.joined(["a", nil, "", "b"]) == "a · b")
        precondition(CarFormat.joined([nil, ""]) == nil)

        // Snapshot: recently played songs and derived albums
        var snapshot = CarSnapshot()
        snapshot.notePlayed(song("s1", "One", album: "First", albumId: "a1"))
        snapshot.notePlayed(song("s2", "Two", album: "Second", albumId: "a2"))
        snapshot.notePlayed(song("s1", "One", album: "First", albumId: "a1"))
        precondition(snapshot.recentSongs.map(\.id) == ["s1", "s2"])
        precondition(snapshot.recentSongs[0].played != nil)
        precondition(snapshot.recentAlbums.map(\.id) == ["a1", "a2"])

        // Merge with server history: newest first, deduplicated, session play wins
        let serverSongs = [
            song("s1", "One", albumId: "a1", played: "2026-12-20T10:00:00Z"),
            song("s3", "Three", albumId: "a3", played: "2026-12-22T10:00:00Z")
        ]
        let sessionSongs = [
            song("s4", "Four", albumId: "a4", played: "2026-12-25T10:00:00Z"),
            song("s2", "Two", albumId: "a2", played: "2026-12-21T10:00:00Z")
        ]
        let merged = CarSnapshot.mergeRecentSongs(server: serverSongs, session: sessionSongs)
        precondition(merged.map(\.id) == ["s4", "s3", "s2", "s1"])

        // Stations: favorites first, then recent plays, then the rest
        let stations = (1...5).map { Reply.Radio(id: "r\($0)", name: "Station \($0)", streamUrl: "https://example.com/\($0)") }
        var radioSnapshot = CarSnapshot()
        radioSnapshot.stations = stations
        radioSnapshot.noteStation("r3")
        radioSnapshot.noteStation("r2")
        precondition(radioSnapshot.recentStationIDs == ["r2", "r3"])
        let shelf = radioSnapshot.radioShelf(favorites: ["r4"], limit: 5)
        precondition(shelf.map(\.id) == ["r4", "r2", "r3", "r1", "r5"])
        // Shelf always includes favorites and recent stations under a small limit.
        precondition(radioSnapshot.radioShelf(favorites: ["r4"], limit: 2).map(\.id) == ["r4", "r2"])
        precondition(radioSnapshot.recentStations(limit: 1).map(\.id) == ["r2"])
        // Unknown station IDs in history are ignored.
        radioSnapshot.noteStation("missing")
        precondition(radioSnapshot.recentStations(limit: 5).map(\.id) == ["missing", "r2", "r3"].filter { $0 != "missing" })

        // Station history is capped to its maximum.
        for index in 0..<30 { radioSnapshot.noteStation("x\(index)") }
        precondition(radioSnapshot.recentStationIDs.count == CarSnapshot.maxRecentStations)

        // Queue helpers
        let queue = ["a", "b", "c"].map { song($0, $0.uppercased()) }
        precondition(CarQueue.upcoming(queue: queue, index: 0).map(\.id) == ["b", "c"])
        precondition(CarQueue.upcoming(queue: queue, index: 2).isEmpty)
        precondition(CarQueue.upcoming(queue: queue, index: 9).isEmpty)
        precondition(CarQueue.radioFollowing(stations: stations, current: "r2").map(\.id) == ["r3", "r4", "r5", "r1"])
        precondition(CarQueue.radioFollowing(stations: stations, current: "r5").map(\.id) == ["r1", "r2", "r3", "r4"])
        precondition(CarQueue.radioFollowing(stations: stations, current: "unknown").map(\.id) == stations.map(\.id))
        precondition(CarQueue.radioFollowing(stations: Array(stations.prefix(1)), current: "r1").isEmpty)

        // Search normalization, scoring and local filtering
        precondition(CarSearch.normalize("  Beyoncé ") == "beyonce")
        precondition(CarSearch.score(query: "one", title: "One") == 100)
        precondition(CarSearch.score(query: "on", title: "One") == 85)
        precondition(CarSearch.score(query: "n", title: "One") == 70)
        precondition(CarSearch.score(query: "artist", title: "One", extra: "Artist") == 50)
        precondition(CarSearch.score(query: "artist one", title: "One", extra: "Artist") == 30)
        precondition(CarSearch.score(query: "zzz", title: "One") == 0)
        precondition(CarSearch.score(query: "", title: "One") == 0)

        let searchSongs = [
            song("s1", "Alpha", artist: "The Beta Band", album: "First Album"),
            song("s2", "Gamma", artist: "Alpha Artist", album: "Second Album")
        ]
        let searchAlbums = [song("a1", "Alpha", artist: "Album Artist", albumId: nil)]
        let searchArtists = [song("ar1", "Alpha", artist: nil)]
        let searchStations = [
            Reply.Radio(id: "st1", name: "DE_Radio Paradise [Rock; Indie]", streamUrl: "https://example.com/p"),
            Reply.Radio(id: "st2", name: "Jazz24", streamUrl: "https://example.com/j")
        ]
        let local = CarSearch.local(query: "alpha", songs: searchSongs, albums: searchAlbums,
                                    artists: searchArtists, stations: searchStations)
        precondition(local.songs.map(\.id) == ["s1", "s2"])
        precondition(local.albums.map(\.id) == ["a1"])
        precondition(local.artists.map(\.id) == ["ar1"])
        precondition(local.stations.isEmpty)
        let stationHits = CarSearch.local(query: "rock", songs: [], albums: [], artists: [], stations: searchStations)
        precondition(stationHits.stations.map(\.id) == ["st1"])
        let titleHits = CarSearch.local(query: "jazz", songs: [], albums: [], artists: [], stations: searchStations)
        precondition(titleHits.stations.map(\.id) == ["st2"])
        let empty = CarSearch.local(query: "   ", songs: searchSongs, albums: searchAlbums,
                                    artists: searchArtists, stations: searchStations)
        precondition(empty.isEmpty)

        // Top result: exact album beats exact song, song beats station, station beats artist
        let topAlbum = CarSearch.top(query: "alpha", songs: searchSongs, albums: searchAlbums,
                                     artists: searchArtists, stations: searchStations)
        guard case .album(let topAlbumRecord)? = topAlbum, topAlbumRecord.id == "a1" else {
            fatalError("Expected album top result")
        }
        let topSong = CarSearch.top(query: "gamma", songs: searchSongs, albums: searchAlbums,
                                    artists: searchArtists, stations: searchStations)
        guard case .song(let topSongRecord)? = topSong, topSongRecord.id == "s2" else {
            fatalError("Expected song top result")
        }
        let topStation = CarSearch.top(query: "jazz24", songs: [], albums: [], artists: searchArtists,
                                       stations: searchStations)
        guard case .station(let topStationRecord)? = topStation, topStationRecord.id == "st2" else {
            fatalError("Expected station top result")
        }
        let topArtist = CarSearch.top(query: "alpha", songs: [], albums: [], artists: searchArtists, stations: [])
        guard case .artist(let topArtistRecord)? = topArtist, topArtistRecord.id == "ar1" else {
            fatalError("Expected artist top result")
        }
        precondition(CarSearch.top(query: "zzz", songs: searchSongs, albums: searchAlbums,
                                   artists: searchArtists, stations: searchStations) == nil)

        // Station monogram initials ignore region prefixes and tags
        precondition(StationInitials.make("DE_Radio Paradise [Rock]") == "RP")
        precondition(StationInitials.make("Jazz24") == "JA")
        precondition(StationInitials.make("___") == "R")

        print("CarPlay helper checks passed.")
    }
}
