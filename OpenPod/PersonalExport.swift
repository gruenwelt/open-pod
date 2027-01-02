import SwiftUI
import UniformTypeIdentifiers

struct PersonalExport: View {
    let server:Server
    let player:Player
    @State private var document:PersonalDocument?
    @State private var saving = false
    @State private var audio = false
    @State private var files = [URL]()
    @State private var note = ""
    var body:some View {
        List {
            Section("Personal data") {
                Button("Export data to Files") {
                    note = ""
                    do {
                        document = try PersonalDocument(server:server,player:player)
                        saving = true
                    } catch { note = error.localizedDescription }
                }
                Text("Includes settings, local profiles, radio favorites, saved songs, recent plays, the current music queue, pending plays and a download list for this account. The JSON file is readable and may contain private listening history. Keep it somewhere secure.")
            }
            Section("Offline music") {
                Button("Export offline audio") {
                    files = Media.shared.downloads(server).map { Media.shared.file(server,$0,false) }
                    files += Media.shared.keptSongs(server).map { Media.shared.kept(server,$0) }
                    if files.isEmpty { note = "No saved audio." } else { audio = true }
                }
                Text("Choose a folder outside Open Pod before deleting the app. Temporary audio and artwork caches, passwords, API keys and server addresses are excluded. Export is for safekeeping and does not automatically restore the app.")
            }
            if !note.isEmpty { Text(note) }
        }.navigationTitle("Export my data").keepNavigationBarVisible()
        .fileExporter(isPresented:$saving,document:document,contentType:.json,defaultFilename:"Open Pod data") { result in
            defer { document = nil }
            do { _ = try result.get(); note = "Export saved." }
            catch CocoaError.userCancelled { note = "" }
            catch { note = error.localizedDescription }
        }
        .sheet(isPresented:$audio) { OriginalPicker(urls:files) }
    }
}

private struct OriginalPicker:UIViewControllerRepresentable {
    let urls:[URL]
    func makeUIViewController(context:Context)->UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting:urls,asCopy:true)
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
}

struct PersonalDocument:FileDocument {
    static var readableContentTypes:[UTType] { [.json] }
    let data:Data
    init(configuration:ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration:WriteConfiguration)throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
    @MainActor init(server:Server,player:Player)throws {
        let prefs = UserDefaults.standard
        let names = "ahead albumGain appearance art behind cacheAudio cacheMB cacheRate continuous defaultSort equalizer fadeTime gapless hapticsEnabled hideExplicit interval keepCache lcd leftGesture lyricsOnCover lyricsSize minPlay miniSkip mobileRate normalize playerFinish preferAAC radioMeter rightGesture scrobble showAdded showInfo showPopular showRecent showStars songMeter speedPercent strength threshold waitForCache wheel wheelTint wifiOnly wifiRate bands".split(separator:" ").map(String.init)
        var output:[String:Any] = ["version":1,"preferences":Dictionary(uniqueKeysWithValues:names.compactMap { name in prefs.object(forKey:name).map { (name,$0) } })]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func json<T:Encodable>(_ item:T)throws ->Any { try JSONSerialization.jsonObject(with:encoder.encode(item)) }
        let snapshot = CarSnapshotFiles.load(scope:server.scope)
        let radio = RadioFavorites.shared
        output["savedSongs"] = try json(radio.songs)
        output["favoriteStationIDs"] = radio.ids.sorted()
        output["favoriteStationNames"] = (snapshot?.stations ?? []).filter { radio.ids.contains($0.id) }.map(\.displayName)
        output["recentStationIDs"] = RadioFolder.history(server.scope)
        output["carStationIDs"] = snapshot?.recentStationIDs ?? []
        output["recentSongs"] = try json(snapshot?.recentSongs ?? [])
        output["recentAlbums"] = try json(snapshot?.recentAlbums ?? [])
        if player.server?.scope == server.scope {
            output["sessionPlays"] = try json(Array(player.sessionPlays.values))
            if !player.radio {
                output["queue"] = try json(player.queue)
                output["index"] = player.index
                if player.seconds.isFinite { output["seconds"] = player.seconds }
            }
        }
        for key in prefs.dictionaryRepresentation().keys where key.hasPrefix("mixes."+server.scope+".") {
            if let data = prefs.data(forKey:key) { output["mixes."+String(key.dropFirst(server.scope.count+7))] = try JSONSerialization.jsonObject(with:data) }
        }
        for option in ["folder","queueSync","queueRestore","nowPlaying"] {
            output[option] = prefs.object(forKey:option+"."+server.scope)
        }
        output["stationLogos"] = prefs.dictionaryRepresentation().filter { $0.key.hasPrefix("stationLogo."+server.scope+".") }.compactMapValues { ($0 as? Data)?.base64EncodedString() }
        output["pendingPlays"] = prefs.array(forKey:"pendingPlays."+server.scope) ?? []
        if let resume = prefs.data(forKey:"resume."+server.scope) { output["resume"] = try JSONSerialization.jsonObject(with:resume) }
        for i in 0..<64 {
            let key = "profile.v1."+String(i)
            if let bytes = prefs.data(forKey:key) { output[key] = try JSONSerialization.jsonObject(with:bytes) }
        }
        output["downloads"] = try Media.shared.downloads(server).map { song -> [String:Any] in
            ["file":Media.shared.file(server,song,false).lastPathComponent,"song":try json(song)]
        }
        output["keptCopies"] = try Media.shared.keptSongs(server).map { song -> [String:Any] in
            ["file":Media.shared.kept(server,song).lastPathComponent,"song":try json(song)]
        }
        data = try JSONSerialization.data(withJSONObject:output,options:[.prettyPrinted,.sortedKeys])
    }
}
