import SwiftUI
import AVFoundation

private struct ListeningProfile:Codable {
    var customName:String?
    let date:Date
    let theme:String
    let values:[String:Int]
    let switches:[String:Bool]

    init() {
        date = Date()
        theme = Options.store.string(forKey:"appearance") ?? "System"
        let defaults = ["playerFinish":0,"wheelTint":0,"lcd":0,"wheel":26,"strength":100,"lyricsSize":22]
        values = Dictionary(uniqueKeysWithValues:defaults.map { ($0.key,Options.number($0.key,$0.value)) })
        switches = ["hapticsEnabled":Options.store.object(forKey:"hapticsEnabled") as? Bool ?? true,
                    "normalize":Options.enabled("normalize"),"continuous":Options.enabled("continuous"),"gapless":Options.enabled("gapless")]
    }

    @MainActor func apply(_ player:Player) {
        let limits = ["playerFinish":0...42,"wheelTint":0...12,"lcd":0...2,"wheel":16...38,"strength":0...100,"lyricsSize":16...40]
        for (key,value) in values where limits[key]?.contains(value) == true {
            Options.store.set(value,forKey:key)
        }
        for key in ["hapticsEnabled","normalize","continuous","gapless"] {
            if let value = switches[key] { Options.store.set(value,forKey:key) }
        }
        if let appearance = PodTheme(rawValue:theme) {
            Options.store.set(appearance.rawValue,forKey:"appearance")
        }
        player.adjustGain()
        player.prepareNext()
        if Options.enabled("continuous") { player.extendQueue() }
        else if player.station == nil { player.stopStation() }
    }
}

struct ListeningProfiles:View {
    @ObservedObject var player:Player
    @AppStorage("cloudProfiles") private var cloud = false
    @State private var profiles = [Int:ListeningProfile]()
    @State private var selected:Int?
    @State private var undo:ListeningProfile?
    @State private var message = ""
    @State private var adding = false
    @State private var draft = ""
    private var slots:[Int] { Array(names.indices) + profiles.keys.filter { $0 >= names.count }.sorted() }
    private func title(_ i:Int) -> String { names.indices.contains(i) ? names[i] : profiles[i]?.customName ?? "Profile" }
    private let names = ["Everyday","Car","Headphones","Evening"]
    private let icons = ["sun.max","car","headphones","moon.stars"]
    private let store = NSUbiquitousKeyValueStore.default
    private func key(_ i:Int) -> String { "profile.v1.\(i)" }
    private func refresh() {
        profiles = [:]
        for i in 0..<64 {
            if let data = cloud ? store.data(forKey:key(i)) : Options.store.data(forKey:key(i)),
               let item = try? JSONDecoder().decode(ListeningProfile.self,from:data) { profiles[i] = item }
        }
    }
    private func save(_ i:Int, name:String? = nil) {
        if cloud && FileManager.default.ubiquityIdentityToken == nil { message = "Sign in to iCloud first."; return }
        var item = ListeningProfile()
        item.customName = name ?? profiles[i]?.customName
        guard let data = try? JSONEncoder().encode(item) else { return }
        if cloud { store.set(data,forKey:key(i)) } else { Options.store.set(data,forKey:key(i)) }
        refresh()
    }
    var body:some View {
        List {
            Section {
                Toggle("Use iCloud profiles",isOn:$cloud)
            } footer: {
                Text("Local and iCloud profiles are separate. When enabled, profiles you save sync across your devices. Server logins, music, queues and history stay out of profiles.")
            }
            Section {
                ForEach(slots,id:\.self) { i in
                    HStack(spacing:12) {
                        Image(systemName:icons.indices.contains(i) ? icons[i] : "slider.horizontal.3").frame(width:40,height:40).foregroundStyle(.white).background(.indigo,in:RoundedRectangle(cornerRadius:12))
                        VStack(alignment:.leading) {
                            Text(title(i)).font(.headline)
                            if let profile = profiles[i] {
                                Text(profile.date.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)
                            } else { Text("Empty").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if let profile = profiles[i] {
                            Button("Apply") { undo = ListeningProfile(); profile.apply(player) }.buttonStyle(.bordered)
                            Menu {
                                Button("Replace with current settings") { selected = i }
                                Button("Delete profile",role:.destructive) {
                                    if cloud { store.removeObject(forKey:key(i)) } else { Options.store.removeObject(forKey:key(i)) }
                                    refresh()
                                }
                            } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44) }.accessibilityLabel("Manage \(title(i))")
                        } else {
                            Button("Save") { save(i) }.buttonStyle(.bordered).accessibilityLabel("Save \(title(i))")
                        }
                    }
                }
                if slots.count < 64 {
                    Button { draft = ""; adding = true } label: { Label("Add profile",systemImage:"plus.circle") }
                        .alert("Save current settings",isPresented:$adding) {
                            TextField("Profile name",text:$draft)
                            Button("Cancel",role:.cancel) {}
                            Button("Save") {
                                let name = draft.trimmingCharacters(in:.whitespacesAndNewlines)
                                if let i = (names.count..<64).first(where:{ profiles[$0] == nil }) { save(i,name:name) }
                            }.disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        }
                }
                if let undo {
                    Button("Undo last apply") { undo.apply(player); self.undo = nil }
                }
            } header: { Text(cloud ? "iCloud" : "On this iPhone") } footer: {
                Text("Save your current skin, appearance, LCD, wheel, haptics, lyrics size, normalization, continuous playback and gapless setting. Apply a profile to switch them together.")
            }
        }.navigationTitle("Listening profiles").keepNavigationBarVisible()
            .onAppear { if cloud { store.synchronize() }; refresh() }
            .onChange(of:cloud) { _,enabled in
                if enabled { store.synchronize() }
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for:NSUbiquitousKeyValueStore.didChangeExternallyNotification)) { event in
                guard cloud else { return }
                if event.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int == NSUbiquitousKeyValueStoreQuotaViolationChange { message = "iCloud storage limit reached." }
                refresh()
            }
            .confirmationDialog("Replace saved profile?",isPresented:Binding(get:{selected != nil},set:{if !$0 {selected = nil}}),presenting:selected) { i in
                Button("Replace",role:.destructive) { save(i) }
            }
            .alert("Profiles",isPresented:Binding(get:{!message.isEmpty},set:{if !$0 {message = ""}})) { Button("OK") {} } message:{Text(message)}
    }
}

struct PodDiagnostics:View {
    let server:Server?
    @ObservedObject var player:Player
    @ObservedObject private var transfers = Transfers.shared
    @State private var audio = ""
    @State private var total:Int64 = 0
    @State private var cached:Int64 = 0
    @State private var count = 0
    @State private var carPlay = false
    @State private var wifi = false
    private func refresh() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        carPlay = outputs.contains { $0.portType == .carAudio }
        audio = outputs.map { $0.portType.rawValue }.joined(separator:", ")
        wifi = Media.shared.wifi
        guard let server else { return }
        let folders = [false,true].map { Media.shared.directory(server,$0) }
        Task {
            let measures = await Task.detached(priority:.utility) {
                var bytes:Int64 = 0
                var cacheBytes:Int64 = 0
                var songs = 0
                for dir in folders {
                    let urls = (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.fileSizeKey])) ?? []
                    for url in urls where url.pathExtension != "json" {
                        let length = Int64((try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)
                        bytes += length
                        if dir == folders.last { cacheBytes += length }
                        if dir == folders.first { songs += 1 }
                    }
                }
                return (bytes,songs,cacheBytes)
            }.value
            total = measures.0; count = measures.1; cached = measures.2
        }
    }
    var body:some View {
        List {
            Section {
                LabeledContent("Network profile",value:wifi ? "Wi-Fi" : "Other or unavailable")
                if let server {
                    ServerTests(server:server)
                }
            } footer: { Text("Diagnostics stay on this phone. Testing the connection sends an authenticated ping to your configured server.") }
            Section("Playback") {
                LabeledContent("CarPlay dashboard",value:CarScene.connected ? "Connected" : "Not connected")
                LabeledContent("Audio output",value:audio.isEmpty ? "Inactive" : audio)
                LabeledContent("Car audio route",value:carPlay ? "Active" : "Not detected")
                LabeledContent("Player",value:player.playing ? "Playing" : "Idle or paused")
                LabeledContent("Queue",value:String(player.queue.count))
            }
            Section("On this iPhone") {
                LabeledContent("Downloads",value:String(count))
                LabeledContent("Saved audio",value:ByteCountFormatter.string(fromByteCount:total-cached,countStyle:.file))
                LabeledContent("Temporary audio",value:ByteCountFormatter.string(fromByteCount:cached,countStyle:.file))
                NavigationLink("Event log") { EventHistory() }
                LabeledContent("Pending or failed",value:String(transfers.jobs.filter { $0.info.scope == server?.scope }.count))
            }
        }.navigationTitle("Diagnostics").keepNavigationBarVisible()
            .toolbar {
                ToolbarItem(placement:.primaryAction) {
                    Button { refresh() } label: { Label("Refresh", systemImage:"arrow.clockwise") }
                }
            }
            .onAppear { refresh() }
            .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { _ in refresh() }
    }
}

@MainActor final class PlaybackEvents:ObservableObject {
    static let shared = PlaybackEvents()
    struct Item:Identifiable {
        let id = UUID()
        let date = Date()
        let message:String
    }
    @Published private(set) var items:[Item] = []
    func add(_ message:String) {
        items.insert(Item(message:message),at:0)
        if items.count > 60 { items.removeLast() }
    }
    func clear() { items.removeAll() }
}
struct EventHistory:View {
    @ObservedObject var events = PlaybackEvents.shared
    var body:some View {
        List {
            Section {
                if events.items.isEmpty { Text("No events this session.") }
                ForEach(events.items) { event in
                    VStack(alignment:.leading) {
                        Text(event.message)
                        Text(event.date.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("Clear events") { events.clear() }
            } footer: { Text("The last 60 events stay in memory only. No server addresses, track titles or login details are recorded.") }
        }.navigationTitle("Event log").keepNavigationBarVisible()
    }
}
