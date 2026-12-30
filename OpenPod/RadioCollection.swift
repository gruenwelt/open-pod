import Foundation

struct RadioSong: Codable, Identifiable, Equatable {
    var id = UUID()
    var title:String
    var artist:String
    var station:String
    var date = Date()
    var artwork:URL?
    var apple:URL?
    var shazam = false

    static func broadcast(_ line:String?, station:String) -> Self? {
        guard let raw = line?.trimmingCharacters(in:.whitespacesAndNewlines),
              !raw.isEmpty, raw.caseInsensitiveCompare(station) != .orderedSame,
              !["unknown","unknown artist - unknown title","live radio"].contains(raw.lowercased()) else { return nil }
        for separator in [" - "," – "," — "] {
            if let range = raw.range(of:separator) {
                let artist = raw[..<range.lowerBound].trimmingCharacters(in:.whitespaces)
                let title = raw[range.upperBound...].trimmingCharacters(in:.whitespaces)
                if !title.isEmpty && !artist.isEmpty { return Self(title:title,artist:artist,station:station) }
            }
        }
        return Self(title:raw,artist:"",station:station)
    }
    var caption:String { artist.isEmpty ? title : artist + " – " + title }
}

// Per-entry timestamps preserve independent edits and propagate removals.
struct RadioCollection: Codable, Equatable {
    struct Change<Value:Codable & Equatable>:Codable,Equatable {
        var date = Date()
        var value:Value?
    }
    var favorites = [String:Change<Bool>]()
    var songs = [String:Change<RadioSong>]()
    mutating func merge(_ other:Self) {
        favorites.merge(other.favorites) { $0.date >= $1.date ? $0 : $1 }
        songs.merge(other.songs) { $0.date >= $1.date ? $0 : $1 }
    }
    var ids:Set<String> { Set(favorites.compactMap { $0.value.value == true ? $0.key : nil }) }
    var saved:[RadioSong] { songs.values.compactMap(\.value).sorted { $0.date > $1.date } }
}
