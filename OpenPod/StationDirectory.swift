import Foundation

struct StationName: Equatable {
    let code: String?
    let title: String
    let tags: [String]
    static let regions = Set(Locale.Region.isoRegions.map(\.identifier))
    init(_ raw: String) {
        var label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(label.prefix(2)).uppercased()
        let suffix = String(label.dropFirst(3)).trimmingCharacters(in:.whitespaces)
        if label.dropFirst(2).first == "_", !suffix.isEmpty, Self.regions.contains(prefix) {
            code = prefix
            label = suffix
        } else { code = nil }
        var values = [String]()
        while label.last == "]", let start = label.lastIndex(of:"["), start != label.startIndex {
            let group = label[start...].dropFirst().dropLast().split(whereSeparator:{ ",;|".contains($0) })
                .map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
            values = group + values
            label = String(label[..<start]).trimmingCharacters(in:.whitespaces)
        }
        title = label
        var seen = Set<String>()
        tags = values.filter { seen.insert($0.lowercased()).inserted }
    }
    static func country(_ code:String) -> String {
        Locale.current.localizedString(forRegionCode:code) ?? code
    }
}
extension Reply.Radio {
    var info: StationName { StationName(name) }
    var displayName: String { info.title }
    var tagLine: String { info.tags.map { NSLocalizedString($0,comment:"Radio genre") }.joined(separator:" · ") }
    static func countries(_ stations:[Self]) -> [String] {
        Set(stations.compactMap { $0.info.code }).sorted {
            StationName.country($0).localizedStandardCompare(StationName.country($1)) == .orderedAscending
        }
    }
}

enum RadioFolder: Equatable, Identifiable {
    case root, recent, favorites, country(String)

    var id: String {
        switch self {
        case .recent: return "radio:recent"
        case .root: return "radio:"
        case .favorites: return "radio:favorites"
        case .country(let code): return "country:" + code
        }
    }

    var title: String {
        switch self {
        case .recent: return NSLocalizedString("Last played",comment:"Radio history")
        case .root: return NSLocalizedString("Radio", comment:"")
        case .favorites: return NSLocalizedString("Favorites", comment:"Radio favorites")
        case .country(let code): return StationName.country(code)
        }
    }

    static func history(_ scope:String) -> [String] {
        let prefs = UserDefaults.standard
        if let ids = prefs.stringArray(forKey:"recentRadio."+scope) { return ids }
        return prefs.string(forKey:"lastRadio."+scope).map { [$0] } ?? []
    }
    static func folders(_ stations:[Reply.Radio],recent:[String] = [],showAll:Bool = false) -> [Self] {
        let show = stations.contains { recent.contains($0.id) }
        return (show ? [Self.recent, .favorites] : [.favorites]) + (showAll ? [] : Reply.Radio.countries(stations).map(Self.country))
    }

    func stations(in all:[Reply.Radio], favorites:Set<String>,recent:[String] = [],showAll:Bool = false) -> [Reply.Radio] {
        switch self {
        case .recent: return recent.compactMap { id in all.first { $0.id == id } }
        case .root: return showAll ? all : all.filter { $0.info.code == nil }
        case .favorites: return all.filter { favorites.contains($0.id) }
        case .country(let code): return all.filter { $0.info.code == code }
        }
    }
}
