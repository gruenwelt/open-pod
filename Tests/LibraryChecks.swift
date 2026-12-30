import Foundation

@main struct LibraryChecks {
    static func main() async throws {
        let address = CommandLine.arguments[1]
        let source = try Server(address,"fixture","fixture")
        let cache = source.catalogue
        let key = "folder."+source.scope
        defer {
            UserDefaults.standard.removeObject(forKey:key)
            try? FileManager.default.removeItem(at:LibraryCache.location(source))
        }
        let first = try await cache.update(source)
        precondition(first.songs.count == 649 && first.lists.count == 1)
        for _ in 0..<3 {
            for (name,count) in [("Navidrome",649),("Recently Added",649),("Recently Played",1),("Favorites",1),("Most Played",1),("list:one",1)] {
                let rows = try await cache.rows(name,server:source,plays:[])
                precondition(rows.count == count,name)
            }
            let stations = try await cache.stations(source)
            precondition(stations.count == 1)
        }
        let reopened = try Server(address,"fixture","fixture")
        let saved = await reopened.catalogue.snapshot(reopened)
        precondition(saved?.songs.count == 649)
        let other = try Server(address,"other","fixture")
        let isolated = await other.catalogue.snapshot(other)
        precondition(isolated == nil)
        UserDefaults.standard.set("second",forKey:key)
        let separate = await reopened.catalogue.snapshot(reopened)
        precondition(separate == nil)
        UserDefaults.standard.removeObject(forKey:key)
        _ = try await source.get("unstar",["id":"0"])
        let favorites = try await cache.rows("Favorites",server:source,plays:[])
        precondition(favorites.isEmpty)
        do {
            _ = try await cache.update(source)
            fatalError("Expected failed refresh")
        } catch {
            let retained = await cache.snapshot(source)
            precondition(retained?.songs.count == 649)
        }
    }
}
