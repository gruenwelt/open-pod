import Foundation

// Run against the public read-only library. No personal login is required.
@main struct DemoChecks {
    static func main() async throws {
        let demo = Server.demo
        let separate = Server.demo
        let songs = try await demo.allSongs()
        guard let song = songs.first, songs.count == 3 else { fatalError("Missing samples") }
        let stations = try await demo.radioStations()
        precondition(stations.map(\.displayName) == ["Open Pod Radio"])
        let match = try await demo.get("search3",["query":song.label])
        precondition(match.searchResult3?.song?.count == 1)
        _ = try await demo.get("star", ["id":song.id])
        _ = try await demo.get("setRating", ["id":song.id,"rating":"4"])
        let liked = try await demo.get("getStarred2")
        precondition(liked.starred2?.song?.first?.userRating == 4)
        let created = try await demo.get("createPlaylist", ["name":"Local test","songId":song.id])
        let id = created.playlist!.id!
        try await demo.post("updatePlaylist",["playlistId":id],"songIdToAdd",[songs[1].id])
        let playlist = try await demo.get("getPlaylist",["id":id])
        precondition(playlist.playlist?.entry?.count == 2)
        let otherLists = try await separate.get("getPlaylists")
        let otherFavorites = try await separate.get("getStarred2")
        precondition(otherLists.playlists?.playlist?.isEmpty == true)
        precondition(otherFavorites.starred2?.song?.isEmpty == true)
        print("Demo catalog, radio, search and session isolation passed.")
    }
}
