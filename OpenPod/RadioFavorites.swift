import Foundation
import Combine

@MainActor final class RadioFavorites: ObservableObject {
    static let shared = RadioFavorites()
    @Published private(set) var ids = Set<String>()
    @Published private(set) var songs = [RadioSong]()
    @Published private(set) var syncing = false
    @Published private(set) var warning = ""
    private var scope = ""
    private var key:String { "radio.v1." + scope }
    private var state = RadioCollection()
    private let cloud = NSUbiquitousKeyValueStore.default
    private let local = UserDefaults.standard
    private var observer:AnyCancellable?
    private var identity:AnyCancellable?

    private init() {
        observer = NotificationCenter.default.publisher(for:NSUbiquitousKeyValueStore.didChangeExternallyNotification)
            .receive(on:DispatchQueue.main).sink { [weak self] event in
                guard let self, self.syncing else { return }
                switch event.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int {
                case NSUbiquitousKeyValueStoreQuotaViolationChange: self.warning = "iCloud is full. Changes are saved on this phone."
                case NSUbiquitousKeyValueStoreAccountChange: self.setSync(false)
                default: self.persist()
                }
            }
        identity = NotificationCenter.default.publisher(for:.NSUbiquityIdentityDidChange)
            .receive(on:DispatchQueue.main).sink { [weak self] _ in self?.setSync(false) }
    }
    func use(_ server: Server?) {
        let next = server?.scope ?? ""
        guard next != scope else { return }
        scope = next
        warning = ""
        state = RadioCollection()
        syncing = false
        guard !scope.isEmpty else { ids = []; songs = []; return }
        if let data = local.data(forKey:key), let existing = try? JSONDecoder().decode(RadioCollection.self,from:data) {
            state = existing
        } else {
            for id in local.stringArray(forKey:"radioFavorites."+scope) ?? [] {
                state.favorites[id] = .init(date:.distantPast,value:true)
            }
        }
        setSync(server?.isDemo == false && local.bool(forKey:key+".enabled"))
    }
    func setSync(_ enabled:Bool) {
        guard !scope.isEmpty else { return }
        warning = ""
        syncing = enabled && FileManager.default.ubiquityIdentityToken != nil
        if enabled && !syncing { warning = "Sign in to iCloud and enable iCloud Drive first." }
        local.set(syncing,forKey:key+".enabled")
        if syncing { cloud.synchronize() }
        persist()
    }
    private func persist() {
        guard !scope.isEmpty else { return }
        let remote = syncing ? cloud.data(forKey:key).flatMap { try? JSONDecoder().decode(RadioCollection.self,from:$0) } : nil
        if let remote { state.merge(remote) }
        if ids != state.ids { ids = state.ids }
        let saved = state.saved
        if saved != songs { songs = saved }
        guard let data = try? JSONEncoder().encode(state) else { return }
        local.set(data,forKey:key)
        if syncing && remote != state && (!state.favorites.isEmpty || !state.songs.isEmpty) {
            guard data.count < 950000 else { warning = "Radio collection exceeds iCloud storage. Changes are local."; return }
            cloud.set(data,forKey:key)
        }
    }
    func save(_ song:RadioSong) {
        guard !scope.isEmpty else { return }
        state.songs[song.id.uuidString] = .init(value:song)
        persist()
    }
    func remove(_ song:RadioSong) {
        state.songs[song.id.uuidString] = .init(value:nil)
        persist()
    }
    func isFavorite(_ id: String) -> Bool { ids.contains(id) }
    func toggle(_ id: String) {
        guard !scope.isEmpty else { return }
        state.favorites[id] = .init(value:!ids.contains(id))
        persist()
    }
    func sorted(_ stations: [Reply.Radio]) -> [Reply.Radio] {
        stations.sorted {
            let lhs = ids.contains($0.id), rhs = ids.contains($1.id)
            if lhs != rhs { return lhs }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
