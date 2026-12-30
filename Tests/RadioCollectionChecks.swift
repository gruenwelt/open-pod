import Foundation
@main struct RadioCollectionChecks {
    static func main() throws {
        precondition(RadioSong.broadcast(" Station ",station:"Station") == nil)
        precondition(RadioSong.broadcast(nil,station:"Station") == nil)
        let song = RadioSong.broadcast(" Artist - Song - Remix ",station:"Radio")!
        precondition(song.title == "Song - Remix" && song.artist == "Artist")
        precondition(RadioSong.broadcast("Solo",station:"Radio")?.artist == "")
        var a = RadioCollection(), b = RadioCollection()
        a.favorites["1"] = .init(date:.distantPast,value:true)
        b.favorites["2"] = .init(value:true)
        b.songs[song.id.uuidString] = .init(date:.distantPast,value:song)
        a.merge(b)
        precondition(a.ids == ["1","2"] && a.saved == [song])
        a.favorites["1"] = .init(value:false)
        a.songs[song.id.uuidString] = .init(value:nil)
        let decoded = try JSONDecoder().decode(RadioCollection.self,from:JSONEncoder().encode(a))
        b.merge(decoded)
        a.merge(b)
        precondition(a == b && b.saved.isEmpty && b.ids == ["2"])
        print("Radio metadata, merge, deletion and persistence checks passed")
    }
}
