import Foundation

// Run against the public read-only library. No personal login is required.
@main struct DemoChecks {
    static func main() async throws {
        let payload = #"""
        {"subsonic-response":{"status":"ok","openSubsonicExtensions":[{"name":"indexBasedQueue","versions":[1]}],
        "internetRadioStations":{"internetRadioStation":[{"id":"1","name":"Radio","streamUrl":"https://example.org","coverArt":"radio/art+1"},{"id":"2","name":"News","streamUrl":"https://example.org"}]},
        "playlists":{"playlist":[{"id":"p","readonly":true}]},
        "playQueueByIndex":{"entry":[{"id":"a"},{"id":"b"},{"id":"a"}],"currentIndex":2,"position":8400},
        "playQueue":{"entry":[{"id":"a"},{"id":"b"}],"current":"b"},
        "sonicMatch":[{"entry":{"id":"a","year":2024,"genre":"Jazz","userRating":4,"replayGain":{"albumGain":-3},"contributors":[{"role":"composer","artist":{"name":"Lee"}}]}}]}}
        """#
        let fixture = try Server.decode(Data(payload.utf8),200)
        precondition(fixture.openSubsonicExtensions?.first?.name == "indexBasedQueue")
        precondition(fixture.playQueueByIndex?.selected == 2 && fixture.playQueue?.selected == 1)
        precondition(fixture.playlists?.playlist?.first?.readonly == true)
        let radios = fixture.internetRadioStations!.internetRadioStation!
        precondition(radios[0].record.coverArt == "radio/art+1" && radios[1].record.coverArt == nil)
        let recent = ["2","deleted","1"]
        precondition(RadioFolder.folders(radios,recent:recent).first == .recent)
        precondition(RadioFolder.folders(radios,recent:["deleted"]).first == .favorites)
        precondition(RadioFolder.recent.stations(in:radios,favorites:["1"],recent:recent).map(\.id) == ["2","1"])
        let hit = fixture.sonicMatch!.first!.entry
        precondition(hit.replayGain?.albumGain == -3)
        var rules = MixRules(genre:"Jazz",composer:"Lee",year:"2024",rating:4)
        precondition(rules.matches(hit))
        rules.favorites = true
        precondition(!rules.matches(hit))
        let keyed = try Server("https://example.org","user","key+value",apiKey:true)
        let components = URLComponents(url:keyed.url("ping"),resolvingAgainstBaseURL:false)!
        precondition(components.queryItems!.contains(URLQueryItem(name:"apiKey",value:"key+value")))
        precondition(!components.queryItems!.contains { ["u","s","t","p"].contains($0.name) })
        precondition((try? Server("http://127.0.0.1","user","key",apiKey:true)) == nil)
        precondition((try? Server("http://192.168.1.2:4533","user","test")) != nil)
        precondition((try? Server("http://music.example.org","user","test")) == nil)
        precondition((try? Server("http://192.168.1.2:4533","user","test",apiKey:true)) == nil)
        let legacy = try JSONDecoder().decode(Server.self,from:Data(#"{"address":"https://example.org","user":"user","password":"old"}"#.utf8))
        precondition(legacy.usesAPIKey == nil && legacy.url("ping").query!.contains("t="))
        print("Artwork, playlists, queues, mix rules, gain and authentication checks passed.")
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
