import CarPlay
import Combine
import UIKit

/// A flat CPSearchTemplate can only show items, so the grouped result model is
/// kept separately and rendered with "Top Result · Album"-style prefixes.
struct CarSearchResults {
    var query = ""
    var songs = [Record]()
    var albums = [Record]()
    var artists = [Record]()
    var stations = [Reply.Radio]()
    var top: CarSearchTop?
    var notice: String?
    var searching = false
    var hasContent: Bool { !songs.isEmpty || !albums.isEmpty || !artists.isEmpty || !stations.isEmpty }
}

enum CarSearchTarget {
    case album(Record)
    case song(id: String)
    case artist(Record)
    case station(id: String)
}

final class CarSearchPayload: NSObject {
    let target: CarSearchTarget
    init(_ target: CarSearchTarget) { self.target = target }
}

@MainActor final class CarAlbumSession {
    let album: Record
    let server: Server
    let template: CPListTemplate
    var songs = [Record]()
    var loaded = false
    var loadError: String?
    var coverImage: UIImage?
    var coverRequested = false
    var favoriteBusy = false
    var loading = false

    init(album: Record, server: Server, template: CPListTemplate) {
        self.album = album
        self.server = server
        self.template = template
        self.coverImage = ArtworkLoader.shared.cached(album, on: server, size: 420)
    }
}

struct CarLocalSearchInputs {
    var songs = [Record]()
    var albums = [Record]()
    var artists = [Record]()
    var stations = [Reply.Radio]()
}

private enum LibraryShortcutAction {
    case shuffleAll, favorites, downloads, radio
}

private struct LibraryShortcut {
    let title: String
    let icon: String
    let action: LibraryShortcutAction
}

private enum AlbumActionKind {
    case play, shuffle, favorite, download, more
}

private struct AlbumAction {
    let kind: AlbumActionKind
    let title: String
    let icon: String
    let enabled: Bool
    let detail: String?
}

/// CarPlay browser. Public templates only: a tab bar with Home, Recents,
/// Search and Library, system lists/details, and the shared Now Playing
/// template. Playback still goes through the same Player as the phone UI.
@MainActor final class CarBrowser: NSObject, CPTabBarTemplateDelegate, @preconcurrency CPNowPlayingTemplateObserver, CPSearchTemplateDelegate {
    let interface: CPInterfaceController
    let player = Player.shared
    let server: Server?
    var live = true

    var cancellables = Set<AnyCancellable>()
    var snapshot = CarSnapshot()
    var tabBar: CPTabBarTemplate?
    var hasRecentsTab = true
    var hasSearchTab = true
    var hasLibraryTab = true
    var homeTemplate: CPListTemplate?
    var recentsTemplate: CPListTemplate?
    var libraryTemplate: CPListTemplate?
    let searchTemplate = CPSearchTemplate()
    var activeAlbum: CarAlbumSession?
    var stationListTemplate: CPListTemplate?
    var activeUpNext: CPListTemplate?
    var downloadsTemplate: CPListTemplate?

    var refreshTask: Task<Void, Never>?
    var refreshCoalesced: Task<Void, Never>?
    var searchTask: Task<Void, Never>?
    var searchCompletion: (([CPListItem]) -> Void)?
    var searchGeneration = 0
    var searchQuery = ""
    var searchResults = CarSearchResults()
    var lastStationID: String?
    var lastTransferSignature = ""
    var lastServerRefresh = Date.distantPast
    var nowPlayingRegistered = false

    init(interface: CPInterfaceController) {
        self.interface = interface
        let source = Vault.read()
        self.server = source
        if let source {
            self.snapshot = CarSnapshotFiles.load(scope: source.scope) ?? CarSnapshot()
            player.librarySource = source
        }
        super.init()
        RadioFavorites.shared.use(source)
        if let source {
            snapshot.counts.downloads = Media.shared.downloads(source).count
        }
        observe()
        configureNowPlaying()
        if let source {
            lastServerRefresh = Date()
            refreshTask = Task { @MainActor [weak self] in
                await self?.refreshSnapshot(includeCounts: true, server: source)
            }
        }
    }

    // MARK: Root tabs

    func root() -> CPTemplate {
        let maximum = CPTabBarTemplate.maximumTabCount
        hasRecentsTab = maximum >= 3
        hasSearchTab = false
        hasLibraryTab = maximum >= 2
        let home = homeListTemplate()
        home.tabTitle = NSLocalizedString("Home",comment:"")
        home.tabImage = UIImage(systemName:"house.fill")
        guard hasLibraryTab else { return home }
        var tabs:[CPTemplate] = [home]
        if hasRecentsTab {
            let recent = recentsListTemplate()
            recent.tabTitle = NSLocalizedString("Recents",comment:"")
            recent.tabImage = UIImage(systemName:"clock.fill")
            tabs.append(recent)
        }
        let library = libraryListTemplate()
        library.tabTitle = NSLocalizedString("Library",comment:"")
        library.tabImage = UIImage(systemName:"music.note.list")
        tabs.append(library)
        let bar = CPTabBarTemplate(templates:tabs)
        bar.delegate = self
        tabBar = bar
        return bar
    }

    func disconnect() {
        live = false
        refreshTask?.cancel()
        refreshCoalesced?.cancel()
        searchTask?.cancel()
        refreshTask = nil
        refreshCoalesced = nil
        searchTask = nil
        if nowPlayingRegistered {
            CPNowPlayingTemplate.shared.remove(self)
            nowPlayingRegistered = false
        }
        let now = CPNowPlayingTemplate.shared
        now.isUpNextButtonEnabled = false
        now.isAlbumArtistButtonEnabled = false
        now.updateNowPlayingButtons([])
        cancellables.removeAll()
        searchCompletion = nil
        activeAlbum = nil
        stationListTemplate = nil
        downloadsTemplate = nil
        activeUpNext = nil
    }

    // MARK: Tab bar delegate

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {}

    // MARK: Observation

    private func observe() {
        player.$playRevision
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] revision in self?.handlePlayRevision(revision) }
            .store(in: &cancellables)
        player.$radio
            .combineLatest(player.$track)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.handleTrackOrRadioChange() }
            .store(in: &cancellables)
        let stateChanges: [AnyPublisher<Void, Never>] = [
            player.$shuffle.map { _ in () }.eraseToAnyPublisher(),
            player.$repeatOne.map { _ in () }.eraseToAnyPublisher(),
            player.$repeatQueue.map { _ in () }.eraseToAnyPublisher(),
            player.$queue.map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(stateChanges)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handlePlaybackStateChange() }
            .store(in: &cancellables)
        RadioFavorites.shared.$ids
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handleFavoritesChange() }
            .store(in: &cancellables)
        Media.shared.$downloadsRevision
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handleDownloadsChange() }
            .store(in: &cancellables)
        Transfers.shared.$jobs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] jobs in
                guard let self, self.live else { return }
                let signature = jobs.map { job in
                    let bucket = Int(((job.fraction ?? -1) * 20).rounded())
                    return "\(job.id):\(bucket):\(job.failure ?? "")"
                }.joined(separator: "|")
                guard signature != self.lastTransferSignature else { return }
                self.lastTransferSignature = signature
                self.handleDownloadsChange()
            }
            .store(in: &cancellables)
    }

    private func handlePlayRevision(_ revision: Int) {
        guard live, !player.radio, let song = player.track else { return }
        snapshot.notePlayed(song)
        if let count = snapshot.counts.recentlyPlayed {
            snapshot.counts.recentlyPlayed = min(count + 1, CarSnapshot.maxRecentSongs)
        }
        saveSnapshot()
        rebuildHome()
        rebuildRecents()
        rebuildLibrary()
        scheduleRefresh(after: 5)
    }

    private func handleTrackOrRadioChange() {
        guard live else { return }
        if player.radio, let id = player.track?.id {
            if lastStationID != id {
                lastStationID = id
                snapshot.noteStation(id)
                saveSnapshot()
                rebuildHome()
                rebuildRecents()
                scheduleRefresh(after: 2)
            }
        } else {
            lastStationID = nil
        }
        updateNowPlaying()
        refreshActiveAlbum()
        refreshActiveRadio()
        refreshUpNext()
        rebuildHome()
        rebuildRecents()
    }

    private func handlePlaybackStateChange() {
        guard live else { return }
        updateNowPlaying()
        refreshUpNext()
    }

    private func handleFavoritesChange() {
        guard live else { return }
        rebuildHome()
        rebuildRecents()
        refreshActiveRadio()
        refreshActiveAlbum()
        updateNowPlaying()
    }

    private func handleDownloadsChange() {
        guard live else { return }
        if let server {
            let count = Media.shared.downloads(server).count
            if snapshot.counts.downloads != count {
                snapshot.counts.downloads = count
                saveSnapshot()
            }
        }
        rebuildLibrary()
        refreshActiveAlbum()
        rebuildDownloadsIfOpen()
        updateNowPlaying()
    }

    // MARK: Snapshot refresh

    func saveSnapshot() {
        guard let server else { return }
        CarSnapshotFiles.save(snapshot, scope: server.scope)
    }

    func scheduleRefresh(after delay: Double) {
        refreshCoalesced?.cancel()
        refreshCoalesced = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.live, let server = self.server else { return }
            guard Date().timeIntervalSince(self.lastServerRefresh) > 15 else { return }
            await self.refreshSnapshot(includeCounts: false, server: server)
        }
    }

    func refreshSnapshot(includeCounts: Bool, server: Server) async {
        guard live, !Options.enabled("localPlayback") else {
            snapshot.counts.downloads = Media.shared.downloads(server).count
            rebuildHome()
            rebuildRecents()
            rebuildLibrary()
            return
        }
        let recentTask = Task { () -> [Record]? in try? await server.recentSongs(played: true) }
        let newestTask = Task { () -> [Record]? in
            let reply = try? await server.get("getAlbumList2", ["type": "newest", "size": "50"])
            return reply?.albumList2?.album
        }
        let stationsTask = Task { () -> [Reply.Radio]? in try? await server.radioStations() }
        let recent = await recentTask.value
        let newest = await newestTask.value
        let stations = await stationsTask.value
        guard live, !Task.isCancelled else { return }
        lastServerRefresh = Date()
        let session = Array(player.sessionPlays.values)
        if let recent {
            snapshot.recentSongs = CarSnapshot.mergeRecentSongs(server: recent, session: session)
            snapshot.rebuildRecentAlbums()
        } else if !session.isEmpty {
            snapshot.recentSongs = CarSnapshot.mergeRecentSongs(server: snapshot.recentSongs, session: session)
            snapshot.rebuildRecentAlbums()
        }
        if let newest {
            snapshot.newestAlbums = Array(newest.prefix(CarSnapshot.maxNewestAlbums))
            snapshot.counts.recentlyAdded = newest.count
        }
        if let stations, !stations.isEmpty {
            snapshot.stations = stations
        }
        if !snapshot.stations.isEmpty {
            snapshot.counts.radio = snapshot.stations.count
        }
        snapshot.counts.recentlyPlayed = snapshot.recentSongs.count
        snapshot.counts.downloads = Media.shared.downloads(server).count
        snapshot.updated = Date()
        saveSnapshot()
        rebuildHome()
        rebuildRecents()
        rebuildLibrary()
        if includeCounts {
            await refreshCounts(server)
        }
    }

    func refreshCounts(_ server: Server) async {
        guard live else { return }
        let playlistsTask = Task { () -> Reply? in try? await server.get("getPlaylists") }
        let albumsTask = Task { () -> Reply? in try? await server.get("getAlbumList2", ["type": "alphabeticalByName", "size": "500"]) }
        let artistsTask = Task { () -> Reply? in try? await server.get("getArtists") }
        let songsTask = Task { () -> Reply? in try? await server.get("search3", ["query": "", "songCount": "500", "artistCount": "0", "albumCount": "0"]) }
        let favoritesTask = Task { () -> Reply? in try? await server.get("getStarred2") }
        let playlists = await playlistsTask.value
        let albums = await albumsTask.value
        let artists = await artistsTask.value
        let songs = await songsTask.value
        let favorites = await favoritesTask.value
        guard live, !Task.isCancelled else { return }
        if let playlists { snapshot.counts.playlists = playlists.playlists?.playlist?.count ?? 0 }
        if let albums { snapshot.counts.albums = albums.albumList2?.album?.count }
        if let artists { snapshot.counts.artists = artists.artistRows.count }
        if let songs { snapshot.counts.songs = songs.searchResult3?.song?.count }
        if let favorites { snapshot.counts.favorites = favorites.starred2?.song?.count ?? 0 }
        snapshot.counts.downloads = Media.shared.downloads(server).count
        if !snapshot.stations.isEmpty { snapshot.counts.radio = snapshot.stations.count }
        snapshot.counts.recentlyPlayed = snapshot.recentSongs.count
        saveSnapshot()
        rebuildLibrary()
        rebuildHome()
        rebuildRecents()
    }

    func refreshCountsSoon() {
        guard let server, live, !Options.enabled("localPlayback") else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.live else { return }
            await self.refreshCounts(server)
        }
    }

    // MARK: Now Playing template

    func configureNowPlaying() {
        let now = CPNowPlayingTemplate.shared
        now.isUpNextButtonEnabled = true
        now.isAlbumArtistButtonEnabled = false
        now.upNextTitle = NSLocalizedString("Up Next", comment: "")
        if #available(iOS 27.0, *) {
            now.allowsMiniPlayer = true
        }
        if !nowPlayingRegistered {
            now.add(self)
            nowPlayingRegistered = true
        }
        updateNowPlaying()
    }

    func heartImage(_ filled: Bool) -> UIImage {
        UIImage(systemName: filled ? "heart.fill" : "heart") ?? UIImage()
    }

    private func trackDownloadState(_ track: Record) -> (icon: String, saved: Bool, active: Bool, failed: Bool) {
        guard let server else { return ("arrow.down.circle", false, false, false) }
        if Media.shared.saved(server, track) { return ("checkmark.circle", true, false, false) }
        if let job = Transfers.shared.job(for: server, track) {
            if job.failure != nil { return ("arrow.down.circle", false, false, true) }
            return ("arrow.down.circle.fill", false, true, false)
        }
        return ("arrow.down.circle", false, false, false)
    }

    func updateNowPlaying() {
        guard live else { return }
        let template = CPNowPlayingTemplate.shared
        let hasTrack = player.track != nil
        template.isUpNextButtonEnabled = hasTrack
        guard let track = player.track else {
            template.isAlbumArtistButtonEnabled = false
            template.upNextTitle = NSLocalizedString("Up Next", comment: "")
            template.updateNowPlayingButtons([])
            return
        }
        if player.radio {
            template.isAlbumArtistButtonEnabled = false
            template.upNextTitle = NSLocalizedString("Stations", comment: "")
            let favorite = RadioFavorites.shared.isFavorite(track.id)
            let button = CPNowPlayingImageButton(image: heartImage(favorite)) { [weak self] _ in
                Task { @MainActor in self?.toggleRadioFavoriteFromNowPlaying() }
            }
            button.isSelected = favorite
            template.updateNowPlayingButtons([button])
            return
        }
        template.isAlbumArtistButtonEnabled = track.albumId != nil
        let upcoming = player.upNextSongs.count
        if upcoming > 0 {
            template.upNextTitle = String(format: NSLocalizedString("Up Next · %d", comment: ""), upcoming)
        } else {
            template.upNextTitle = NSLocalizedString("Up Next", comment: "")
        }
        var buttons = [CPNowPlayingButton]()
        let favorite = track.starred != nil
        let favoriteButton = CPNowPlayingImageButton(image: heartImage(favorite)) { [weak self] _ in
            Task { @MainActor in self?.toggleTrackFavoriteFromNowPlaying() }
        }
        favoriteButton.isSelected = favorite
        buttons.append(favoriteButton)
        let shuffleButton = CPNowPlayingShuffleButton { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.player.setShuffle(!self.player.shuffle)
                self.player.updateLockScreen()
                self.updateNowPlaying()
            }
        }
        buttons.append(shuffleButton)
        let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in
            Task { @MainActor in self?.cycleRepeatMode() }
        }
        buttons.append(repeatButton)
        let rateButton = CPNowPlayingPlaybackRateButton { [weak self] _ in
            Task { @MainActor in self?.cycleSpeed() }
        }
        buttons.append(rateButton)
        let download = trackDownloadState(track)
        let downloadButton = CPNowPlayingImageButton(image: UIImage(systemName: download.icon) ?? UIImage()) { [weak self] _ in
            Task { @MainActor in self?.downloadCurrentTrack() }
        }
        downloadButton.isSelected = download.saved
        downloadButton.isEnabled = !download.saved && !download.active
        buttons.append(downloadButton)
        template.updateNowPlayingButtons(Array(buttons.prefix(5)))
    }

    private func cycleRepeatMode() {
        if player.repeatOne {
            player.repeatOne = false
            player.repeatQueue = false
        } else if player.repeatQueue {
            player.repeatQueue = false
            player.repeatOne = true
        } else {
            player.repeatQueue = true
            player.repeatOne = false
        }
        player.prepareNext()
        player.updateLockScreen()
        updateNowPlaying()
    }

    private func cycleSpeed() {
        let options = [50, 75, 90, 100, 110, 125, 150, 175, 200]
        let current = Options.number("speedPercent", 100)
        let next = options.first { $0 > current } ?? options[0]
        Options.store.set(next, forKey: "speedPercent")
        player.applySpeed()
        player.updateLockScreen()
        updateNowPlaying()
    }

    private func downloadCurrentTrack() {
        guard let server, !player.radio, let track = player.track else { return }
        if Media.shared.saved(server, track) { return }
        do {
            try Transfers.shared.enqueue(server, track)
        } catch {
            presentMessage(NSLocalizedString("Download unavailable", comment: ""), error.localizedDescription)
        }
    }

    private func toggleTrackFavoriteFromNowPlaying() {
        guard let server, !player.radio, let track = player.track else { return }
        let adding = track.starred == nil
        Task { @MainActor [weak self] in
            do {
                _ = try await server.get(adding ? "star" : "unstar", ["id": track.id])
                guard let self, self.live else { return }
                let stamp: String? = adding ? CarDate.string(Date()) : nil
                self.applyFavorite(track.id, stamp)
                self.refreshActiveAlbum()
                self.refreshCountsSoon()
                self.updateNowPlaying()
            } catch {
                self?.presentMessage(NSLocalizedString("Favorite unavailable", comment: ""), error.localizedDescription)
            }
        }
    }

    private func toggleRadioFavoriteFromNowPlaying() {
        guard player.radio, let id = player.track?.id else { return }
        RadioFavorites.shared.toggle(id)
        updateNowPlaying()
    }

    func applyFavorite(_ id: String, _ stamp: String?) {
        player.sessionPlays[id]?.starred = stamp
        for index in player.queue.indices where player.queue[index].id == id {
            player.queue[index].starred = stamp
        }
        if player.track?.id == id { player.track?.starred = stamp }
        for index in snapshot.recentSongs.indices where snapshot.recentSongs[index].id == id {
            snapshot.recentSongs[index].starred = stamp
        }
        saveSnapshot()
    }

    // MARK: Now Playing observer

    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard live else { return }
        if let activeUpNext, interface.topTemplate === activeUpNext { return }
        let template = makeUpNextTemplate()
        activeUpNext = template
        interface.pushTemplate(template, animated: true, completion: nil)
    }

    func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard live, !player.radio, let track = player.track, let albumID = track.albumId,
              let server = player.server ?? server else { return }
        let album = Record(id: albumID, name: track.album, artist: track.artist, coverArt: track.coverArt)
        openAlbum(album, server)
    }

    // MARK: Search template delegate

    func searchTemplate(_ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
                        completionHandler: @escaping ([CPListItem]) -> Void) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration &+= 1
        let generation = searchGeneration
        searchTask?.cancel()
        if searchCompletion != nil { searchCompletion?([]) }
        searchCompletion = completionHandler
        searchQuery = query
        guard live, !query.isEmpty else {
            searchResults = CarSearchResults()
            completionHandler([])
            return
        }
        let offline = Options.enabled("localPlayback")
        let inputs = localSearchInputs()
        let local = CarSearch.local(query: query, songs: inputs.songs, albums: inputs.albums,
                                    artists: inputs.artists, stations: inputs.stations)
        var results = CarSearchResults()
        results.query = query
        results.songs = local.songs
        results.albums = local.albums
        results.artists = local.artists
        results.stations = local.stations
        results.top = CarSearch.top(query: query, songs: results.songs, albums: results.albums,
                                    artists: results.artists, stations: results.stations)
        if server == nil {
            results.notice = NSLocalizedString("No server connected. Showing local results.", comment: "")
        } else if offline {
            results.notice = NSLocalizedString("Offline search: showing downloads and cached audio.", comment: "")
        } else {
            results.searching = true
        }
        searchResults = results
        completionHandler(searchItems(for: results))
        guard let server, !offline else { return }
        searchTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, self.live, !Task.isCancelled, generation == self.searchGeneration else { return }
            do {
                async let searchRequest = server.get("search3", ["query": query, "songCount": "40", "albumCount": "20", "artistCount": "15"])
                async let stationRequest: [Reply.Radio]? = self.snapshot.stations.isEmpty ? try? await server.radioStations() : nil
                let reply = try await searchRequest
                let loadedStations = await stationRequest
                guard self.live, !Task.isCancelled, generation == self.searchGeneration, self.searchQuery == query else { return }
                if self.snapshot.stations.isEmpty, let loadedStations, !loadedStations.isEmpty {
                    self.snapshot.stations = loadedStations
                    self.snapshot.counts.radio = loadedStations.count
                    self.saveSnapshot()
                    self.rebuildHome()
                    self.rebuildRecents()
                    self.rebuildLibrary()
                }
                let remoteSongs = reply.searchResult3?.song ?? []
                let remoteAlbums = reply.searchResult3?.album ?? []
                let remoteArtists = reply.searchResult3?.artist ?? []
                let stations = self.snapshot.stations
                let remoteStationMatches = CarSearch.local(query: query, songs: [], albums: [], artists: [],
                                                           stations: stations).stations
                var merged = CarSearchResults()
                merged.query = query
                merged.songs = Self.dedupe(remoteSongs + local.songs, key: \.id)
                merged.albums = Self.dedupe(remoteAlbums + local.albums, key: \.id)
                merged.artists = Self.dedupe(remoteArtists + local.artists, key: \.id)
                merged.stations = Self.dedupe(remoteStationMatches + local.stations, key: \.id)
                merged.top = CarSearch.top(query: query, songs: merged.songs, albums: merged.albums,
                                           artists: merged.artists, stations: merged.stations)
                merged.notice = results.notice
                merged.searching = false
                self.searchResults = merged
                self.searchCompletion?(self.searchItems(for: merged))
            } catch {
                guard self.live, !Task.isCancelled, generation == self.searchGeneration else { return }
                var failed = results
                failed.searching = false
                failed.notice = NSLocalizedString("Server search unavailable. Showing downloads and recent items.", comment: "")
                self.searchResults = failed
                self.searchCompletion?(self.searchItems(for: failed))
            }
        }
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                        completionHandler: @escaping () -> Void) {
        let payload = item.userInfo as? CarSearchPayload
        completionHandler()
        if let payload { handleSearchTarget(payload.target) }
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        guard live else { return }
        let template = makeFullSearchTemplate()
        interface.pushTemplate(template, animated: true, completion: nil)
    }

    private static func dedupe<Item>(_ items: [Item], key: KeyPath<Item, String>) -> [Item] {
        var seen = Set<String>()
        return items.filter { seen.insert($0[keyPath: key]).inserted }
    }

    func localSearchInputs() -> CarLocalSearchInputs {
        var inputs = CarLocalSearchInputs()
        guard let server else { return inputs }
        let offline = Options.enabled("localPlayback")
        var songs = [Record]()
        if offline {
            songs = Media.shared.offlineSongs(server)
        } else {
            songs = Media.shared.downloads(server) + snapshot.recentSongs
        }
        inputs.songs = Self.dedupe(songs, key: \.id)
        var albums = [Record]()
        if !offline {
            albums += snapshot.recentAlbums
            albums += snapshot.newestAlbums
        }
        albums += CarSnapshot.recentAlbums(from: inputs.songs, limit: 100)
        inputs.albums = Self.dedupe(albums, key: \.id)
        var artists = [Record]()
        var keys = Set<String>()
        for song in inputs.songs {
            guard let artist = song.artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty else { continue }
            let key = (song.artistId?.isEmpty == false) ? song.artistId! : artist.lowercased()
            if keys.insert(key).inserted {
                artists.append(Record(id: song.artistId ?? "", name: artist))
            }
        }
        inputs.artists = artists
        inputs.stations = offline ? [] : snapshot.stations
        return inputs
    }

    private func searchPlaceholder(album: Bool) -> UIImage {
        (album ? CoverPlaceholder.album(size: 200) : CoverPlaceholder.song(size: 200)).carThumbnail(120)
    }

    private func searchCover(_ record: Record, album: Bool) -> UIImage {
        if let server, let cached = ArtworkLoader.shared.cached(record, on: server, size: 200) {
            return cached.carThumbnail(120)
        }
        return searchPlaceholder(album: album)
    }

    private func loadSearchCover(_ item: CPListItem, _ record: Record) {
        guard let server, ArtworkLoader.shared.cached(record, on: server, size: 200) == nil else { return }
        setRowCover(item, record, server, size: 200)
    }

    private func searchPayloadItem(text: String, detail: String?, image: UIImage?, target: CarSearchTarget) -> CPListItem {
        let item = CPListItem(text: text, detailText: detail, image: image)
        item.accessoryType = .none
        item.userInfo = CarSearchPayload(target)
        return item
    }

    private func searchTopText(_ top: CarSearchTop) -> (text: String, detail: String?, image: UIImage, target: CarSearchTarget, record: Record?) {
        switch top {
        case .album(let album):
            return ("Top Result · \(album.label)", CarFormat.joined(["Album", album.artist]),
                    searchCover(album, album: true), .album(album), album)
        case .song(let song):
            return ("Top Result · \(song.label)", CarFormat.joined(["Song", song.artist, song.album, CarFormat.duration(song.duration)]),
                    searchCover(song, album: false), .song(id: song.id), song)
        case .station(let station):
            let detail = station.tagLine.isEmpty ? NSLocalizedString("Station", comment: "") : station.tagLine
            return ("Top Result · \(station.displayName)", detail,
                    StationTile.image(for: station, size: 200).carThumbnail(120), .station(id: station.id), nil)
        case .artist(let artist):
            return ("Top Result · \(artist.label)", NSLocalizedString("Artist", comment: ""),
                    UIImage(systemName: "music.mic") ?? UIImage(), .artist(artist), nil)
        }
    }

    func searchItems(for results: CarSearchResults) -> [CPListItem] {
        guard live, !results.query.isEmpty else { return [] }
        let limit = rowLimit
        var rows = [CPListItem]()
        if let notice = results.notice {
            rows.append(messageRow(notice, icon: "info.circle"))
        }
        if let top = results.top {
            let info = searchTopText(top)
            let item = searchPayloadItem(text: info.text, detail: info.detail, image: info.image, target: info.target)
            if let record = info.record { loadSearchCover(item, record) }
            rows.append(item)
        }
        if results.hasContent {
            for song in results.songs where rows.count < limit {
                let item = searchPayloadItem(text: "Song · \(song.label)",
                                             detail: CarFormat.joined([song.artist, song.album, CarFormat.duration(song.duration)]),
                                             image: searchCover(song, album: false),
                                             target: .song(id: song.id))
                loadSearchCover(item, song)
                rows.append(item)
            }
            for album in results.albums where rows.count < limit {
                let item = searchPayloadItem(text: "Album · \(album.label)", detail: album.artist,
                                             image: searchCover(album, album: true), target: .album(album))
                loadSearchCover(item, album)
                rows.append(item)
            }
            for artist in results.artists where rows.count < limit {
                rows.append(searchPayloadItem(text: "Artist · \(artist.label)",
                                              detail: NSLocalizedString("Artist", comment: ""),
                                              image: UIImage(systemName: "music.mic"),
                                              target: .artist(artist)))
            }
            for station in results.stations where rows.count < limit {
                let detail = station.tagLine.isEmpty ? NSLocalizedString("Station", comment: "") : station.tagLine
                rows.append(searchPayloadItem(text: "Station · \(station.displayName)", detail: detail,
                                              image: StationTile.image(for: station, size: 200).carThumbnail(120),
                                              target: .station(id: station.id)))
            }
        } else if results.searching {
            rows.append(messageRow(NSLocalizedString("Searching…", comment: ""), icon: "magnifyingglass"))
        } else if results.notice == nil {
            rows.append(messageRow(String(format: NSLocalizedString("No results for “%@”", comment: ""), results.query),
                                   icon: "magnifyingglass"))
        }
        return Array(rows.prefix(limit))
    }

    private func fullSearchItem(text: String, detail: String?, image: UIImage?, target: CarSearchTarget,
                                record: Record? = nil) -> CPListItem {
        let item = CPListItem(text: text, detailText: detail, image: image)
        switch target {
        case .album, .artist:
            item.accessoryType = .disclosureIndicator
        case .song, .station:
            item.accessoryType = .none
        }
        if let record { loadSearchCover(item, record) }
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self, self.live else { completion(); return }
                self.handleSearchTarget(target)
                completion()
            }
        }
        return item
    }

    func makeFullSearchTemplate() -> CPListTemplate {
        let results = searchResults
        let title = results.query.isEmpty
            ? NSLocalizedString("Search", comment: "")
            : String(format: NSLocalizedString("Search · %@", comment: ""), results.query)
        let template = CPListTemplate(title: title, sections: [])
        var sections = [CPListSection]()
        if let notice = results.notice {
            sections.append(section([messageRow(notice, icon: "info.circle")]))
        }
        if let top = results.top {
            let info = searchTopText(top)
            let item = fullSearchItem(text: info.text, detail: info.detail, image: info.image,
                                      target: info.target, record: info.record)
            sections.append(section([item], header: NSLocalizedString("Top Result", comment: "")))
        }
        if !results.songs.isEmpty {
            let items = results.songs.prefix(rowLimit).map { song in
                fullSearchItem(text: song.label,
                               detail: CarFormat.joined([song.artist, song.album, CarFormat.duration(song.duration)]),
                               image: searchCover(song, album: false), target: .song(id: song.id), record: song)
            }
            sections.append(section(Array(items), header: NSLocalizedString("Songs", comment: "")))
        }
        if !results.albums.isEmpty {
            let items = results.albums.prefix(rowLimit).map { album in
                fullSearchItem(text: album.label, detail: album.artist,
                               image: searchCover(album, album: true), target: .album(album), record: album)
            }
            sections.append(section(Array(items), header: NSLocalizedString("Albums", comment: "")))
        }
        if !results.artists.isEmpty {
            let items = results.artists.prefix(rowLimit).map { artist in
                fullSearchItem(text: artist.label, detail: NSLocalizedString("Artist", comment: ""),
                               image: UIImage(systemName: "music.mic"), target: .artist(artist))
            }
            sections.append(section(Array(items), header: NSLocalizedString("Artists", comment: "")))
        }
        if !results.stations.isEmpty {
            let items = results.stations.prefix(rowLimit).map { station in
                let detail = station.tagLine.isEmpty ? NSLocalizedString("Station", comment: "") : station.tagLine
                return fullSearchItem(text: station.displayName, detail: detail,
                                      image: StationTile.image(for: station, size: 200).carThumbnail(120),
                                      target: .station(id: station.id))
            }
            sections.append(section(Array(items), header: NSLocalizedString("Stations", comment: "")))
        }
        if sections.isEmpty {
            if results.searching {
                sections.append(section([messageRow(NSLocalizedString("Searching…", comment: ""), icon: "magnifyingglass")]))
            } else if !results.query.isEmpty {
                sections.append(section([messageRow(String(format: NSLocalizedString("No results for “%@”", comment: ""), results.query),
                                                   icon: "magnifyingglass")]))
            }
        }
        template.updateSections(fit(sections))
        return template
    }

    func handleSearchTarget(_ target: CarSearchTarget) {
        guard live else { return }
        switch target {
        case .album(let album):
            guard let server = browseServer() else { return }
            openAlbum(album, server)
        case .song(let id):
            guard let server = self.server else {
                presentMessage(NSLocalizedString("No server", comment: ""),
                               NSLocalizedString("Open Open Pod on your iPhone to connect to a server first.", comment: ""))
                return
            }
            let songs = searchResults.songs
            guard let index = songs.firstIndex(where: { $0.id == id }) else {
                presentMessage(NSLocalizedString("Track unavailable", comment: ""),
                               NSLocalizedString("Search for the song again.", comment: ""))
                return
            }
            play(songs, at: index, on: server)
        case .artist(let artist):
            guard let server = browseServer() else { return }
            openArtist(artist, server: server)
        case .station(let id):
            guard let server = browseServer() else { return }
            guard let station = searchResults.stations.first(where: { $0.id == id })
                ?? snapshot.stations.first(where: { $0.id == id })
                ?? snapshot.recentStations(limit: CarSnapshot.maxRecentStations).first(where: { $0.id == id }) else {
                presentMessage(NSLocalizedString("Station unavailable", comment: ""),
                               NSLocalizedString("Search for the station again.", comment: ""))
                return
            }
            let lineup = fullRadioLineup()
            let includes = lineup.contains { $0.id == station.id }
            playStation(station, in: includes ? lineup : [station] + lineup, on: server)
        }
    }

    // MARK: Shared UI helpers

    func section(_ items: [any CPListTemplateItem], header: String? = nil, indexTitle: String? = nil) -> CPListSection {
        CPListSection(items: items, header: header, sectionIndexTitle: indexTitle)
    }

    func link(_ title: String, _ detail: String?, _ icon: String?,
              _ action: @escaping @MainActor () -> Void) -> CPListItem {
        let image = icon.flatMap { UIImage(systemName: $0) }
        let item = CPListItem(text: title, detailText: detail, image: image)
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, done in
            Task { @MainActor in
                done()
                guard self?.live == true else { return }
                action()
            }
        }
        return item
    }

    func seeAllRow(_ detail: String, _ action: @escaping @MainActor () -> Void) -> CPListItem {
        link(NSLocalizedString("See All", comment: ""), detail, nil, action)
    }

    func messageRow(_ text: String, detail: String? = nil, icon: String? = nil) -> CPListItem {
        let item = CPListItem(text: text, detailText: detail, image: icon.flatMap { UIImage(systemName: $0) })
        item.isEnabled = false
        item.accessoryType = .none
        return item
    }

    func push(_ template: CPListTemplate) {
        guard live else { return }
        interface.pushTemplate(template, animated: true, completion: nil)
    }

    func presentMessage(_ title: String, _ message: String) {
        guard live else { return }
        let close = CPAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { [weak self] _ in
            self?.interface.dismissTemplate(animated: true, completion: nil)
        }
        let variants = message.isEmpty || message == title ? [title] : [title + ". " + message, title]
        let alert = CPAlertTemplate(titleVariants: variants, actions: [close])
        interface.presentTemplate(alert, animated: true, completion: nil)
    }

    func browseServer() -> Server? {
        guard let server else {
            presentMessage(NSLocalizedString("No server", comment: ""), NSLocalizedString("Open Open Pod on your iPhone to connect to a server first.", comment: ""))
            return nil
        }
        guard !Options.enabled("localPlayback") else {
            presentMessage(NSLocalizedString("Offline mode", comment: ""), NSLocalizedString("Turn off offline mode in Open Pod to browse your server library.", comment: ""))
            return nil
        }
        return server
    }

    func quick(_ action: PodAction) {
        guard live else { return }
        Task { @MainActor [weak self] in
            do {
                try await self?.player.runAction(action)
                if self?.player.track != nil { self?.openNowPlaying() }
            } catch {
                self?.presentMessage(NSLocalizedString("Playback unavailable", comment: ""), error.localizedDescription)
            }
        }
    }

    func openNowPlaying() {
        guard live else { return }
        guard player.track != nil else {
            presentMessage(NSLocalizedString("Nothing playing", comment: ""), NSLocalizedString("Choose a song or radio station from the library first.", comment: ""))
            return
        }
        if interface.topTemplate !== CPNowPlayingTemplate.shared {
            interface.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }

    func play(_ songs: [Record], at index: Int, on server: Server) {
        guard songs.indices.contains(index) else { return }
        player.librarySource = server
        player.start(songs, index, server)
        openNowPlaying()
    }

    func playStation(_ station: Reply.Radio, in stations: [Reply.Radio], on server: Server) {
        var lineup = stations
        if !lineup.contains(where: { $0.id == station.id }) { lineup.insert(station, at: 0) }
        if lineup.isEmpty { lineup = [station] }
        do {
            player.librarySource = server
            try player.station(station, server, list: lineup)
            snapshot.noteStation(station.id)
            saveSnapshot()
            rebuildHome()
            rebuildRecents()
            openNowPlaying()
        } catch {
            presentMessage(NSLocalizedString("Radio unavailable", comment: ""), error.localizedDescription)
        }
    }

    // MARK: Cover loading

    func coverImage(for record: Record, server: Server, size: Int = 200) -> UIImage? {
        ArtworkLoader.shared.cached(record, on: server, size: size)
    }

    func loadCover(_ record: Record, server: Server?, size: Int, completion: @escaping @MainActor (UIImage) -> Void) {
        guard let server else { return }
        let local = Media.shared.saved(server, record) ? Media.shared.file(server, record, false) : nil
        guard record.coverArt != nil || local != nil else { return }
        Task { @MainActor [weak self] in
            let image = await ArtworkLoader.shared.image(for: record, on: server, size: size, local: local)
            guard let self, self.live, !Task.isCancelled, let image else { return }
            completion(image)
        }
    }

    func setRowCover(_ item: CPListItem?, _ record: Record, _ server: Server, size: Int = 200) {
        guard let item else { return }
        if let cached = ArtworkLoader.shared.cached(record, on: server, size: size) {
            item.setImage(cached.carThumbnail(120))
            return
        }
        loadCover(record, server: server, size: size) { [weak item] image in
            item?.setImage(image.carThumbnail(120))
        }
    }

    func rowImage(_ record: Record, server: Server, placeholder: UIImage) -> UIImage {
        (coverImage(for: record, server: server, size: 200)?.carThumbnail(120)) ?? placeholder
    }

    func countText(_ count: Int?, singular: String, plural: String, cap: Int? = nil) -> String? {
        guard let count else { return nil }
        let value: String
        if let cap, count >= cap { value = "\(count)+" } else { value = String(count) }
        let noun = count == 1 ? NSLocalizedString(singular, comment: "") : NSLocalizedString(plural, comment: "")
        return value + " " + noun
    }

    func fullRadioLineup() -> [Reply.Radio] {
        guard !snapshot.stations.isEmpty else { return [] }
        return snapshot.radioShelf(favorites: RadioFavorites.shared.ids, limit: snapshot.stations.count)
    }

    // MARK: Tabs / page access

    func openLibraryPage() {
        if hasLibraryTab, let bar = tabBar, let library = libraryTemplate {
            bar.select(library)
            return
        }
        if libraryTemplate == nil { libraryTemplate = libraryListTemplate() }
        if let library = libraryTemplate { push(library) }
    }

    func openRecentsPage() {
        if hasRecentsTab, let bar = tabBar, let recents = recentsTemplate {
            bar.select(recents)
            return
        }
        if recentsTemplate == nil { _ = recentsListTemplate() }
        if let recents = recentsTemplate { push(recents) }
    }

    func openSearchPage() {
        if hasSearchTab, let bar = tabBar {
            bar.select(searchTemplate)
            return
        }
        guard live, interface.topTemplate !== searchTemplate else { return }
        interface.pushTemplate(searchTemplate, animated: true, completion: nil)
    }

    // MARK: Home

    func homeListTemplate() -> CPListTemplate {
        let template = CPListTemplate(title: NSLocalizedString("Home", comment: ""), sections: [])
        homeTemplate = template
        rebuildHome()
        return template
    }

    func rebuildHome() {
        guard live, let template = homeTemplate else { return }
        template.updateSections(fit(homeSections()))
    }

    private func homeSections() -> [CPListSection] {
        guard let server else {
            return [section([messageRow(NSLocalizedString("No server connected", comment: ""), icon: "exclamationmark.triangle")],
                            header: NSLocalizedString("Open Pod", comment: ""))]
        }
        let offline = Options.enabled("localPlayback")
        var sections = [CPListSection]()

        let recentAlbums = Array(snapshot.recentAlbums.prefix(6))
        if !recentAlbums.isEmpty {
            sections.append(recentAlbumCards(recentAlbums, server: server,
                                             header: NSLocalizedString("Recently Played", comment: "")))
        }

        let newest = Array(snapshot.newestAlbums.prefix(8))
        if !newest.isEmpty {
            sections.append(albumShelf(newest, server: server,
                                       header: NSLocalizedString("Recently Added", comment: "")))
        }

        let stations = snapshot.radioShelf(favorites: RadioFavorites.shared.ids, limit: 8)
        if !stations.isEmpty {
            sections.append(stationShelf(stations, server: server,
                                         header: NSLocalizedString("Radio", comment: "")))
        }

        if sections.isEmpty {
            var rows = [CPListItem]()
            if offline {
                rows.append(messageRow(NSLocalizedString("Offline mode. Downloads are available in Library.", comment: ""),
                                       icon: "arrow.down.circle"))
            } else if snapshot.updated == nil {
                rows.append(messageRow(NSLocalizedString("Loading your library…", comment: ""), icon: "clock"))
            } else {
                rows.append(messageRow(NSLocalizedString("Nothing played yet", comment: ""), detail: NSLocalizedString("Choose music from Library.", comment: ""),
                                       icon: "music.note"))
            }
            rows.append(link(NSLocalizedString("Open Library", comment: ""), nil, "square.grid.2x2") { [weak self] in
                self?.openLibraryPage()
            })
            sections.append(section(rows))
        }

        if !hasRecentsTab || !hasLibraryTab {
            var more = [CPListItem]()
            if !hasRecentsTab {
                more.append(link(NSLocalizedString("Recents", comment: ""),
                                 NSLocalizedString("Recently played albums, stations and songs", comment: ""),
                                 "clock.arrow.circlepath") { [weak self] in self?.openRecentsPage() })
            }
            if !hasLibraryTab {
                more.append(link(NSLocalizedString("Library", comment: ""), nil, "square.grid.2x2") { [weak self] in
                    self?.openLibraryPage()
                })
            }
            if !more.isEmpty {
                sections.append(section(more, header: NSLocalizedString("More", comment: "")))
            }
        }
        return sections
    }

    private func albumIsPlaying(_ album: Record) -> Bool {
        guard !player.radio, player.server?.scope == server?.scope else { return false }
        return player.track?.albumId == album.id
    }

    /// Phone-style current/selected row glyph: speaker while playing, play triangle when paused.
    private func currentRowSymbol() -> String {
        player.playing ? "speaker.wave.2.fill" : "play.fill"
    }

    /// iOS 26 cards: condensed elements arranged in two columns.
    @available(iOS 26.0, *)
    private func recentAlbumCardsModern(_ albums: [Record], server: Server, header: String) -> CPListSection {
        let limit = min(albums.count, Int(CPMaximumNumberOfGridImages))
        let shown = Array(albums.prefix(limit))
        var elements = [CPListImageRowItemCondensedElement]()
        for album in shown {
            let image = rowImage(album, server: server, placeholder: CoverPlaceholder.album(size: 300).carThumbnail(300))
            let element = CPListImageRowItemCondensedElement(image: image, imageShape: .roundedRectangle,
                                                             title: album.label,
                                                             subtitle: album.artist,
                                                             accessorySymbolName: albumIsPlaying(album) ? currentRowSymbol() : nil)
            elements.append(element)
        }
        let row = CPListImageRowItem(text: nil, condensedElements: elements, allowsMultipleLines: true)
        row.listImageRowHandler = { [weak self] _, index, completion in
            Task { @MainActor in
                guard let self, self.live, shown.indices.contains(index) else { completion(); return }
                self.openAlbum(shown[index], server)
                completion()
            }
        }
        for (index, album) in shown.enumerated() where ArtworkLoader.shared.cached(album, on: server, size: 300) == nil {
            loadCover(album, server: server, size: 300) { [weak row] image in
                guard elements.indices.contains(index) else { return }
                elements[index].image = image.carThumbnail(300)
                row?.elements = elements
            }
        }
        return section([row], header: header)
    }

    private func recentAlbumCards(_ albums: [Record], server: Server, header: String) -> CPListSection {
        if #available(iOS 26.0, *) {
            return recentAlbumCardsModern(albums, server: server, header: header)
        }
        let rows = albums.prefix(6).map { albumRow($0, server: server) }
        return section(Array(rows), header: header)
    }

    @available(iOS 26.0, *)
    private func albumShelfModern(_ albums: [Record], server: Server, header: String) -> CPListSection {
        let limit = min(albums.count, Int(CPMaximumNumberOfGridImages))
        let shown = Array(albums.prefix(limit))
        var elements = [CPListImageRowItemCondensedElement]()
        for album in shown {
            let image = rowImage(album, server: server, placeholder: CoverPlaceholder.album(size: 300).carThumbnail(300))
            elements.append(CPListImageRowItemCondensedElement(image: image, imageShape: .roundedRectangle,
                                                               title: album.label,
                                                               subtitle: album.artist,
                                                               accessorySymbolName: albumIsPlaying(album) ? currentRowSymbol() : nil))
        }
        let row = CPListImageRowItem(text: nil, condensedElements: elements, allowsMultipleLines: false)
        row.listImageRowHandler = { [weak self] _, index, completion in
            Task { @MainActor in
                guard let self, self.live, shown.indices.contains(index) else { completion(); return }
                self.openAlbum(shown[index], server)
                completion()
            }
        }
        for (index, album) in shown.enumerated() where ArtworkLoader.shared.cached(album, on: server, size: 300) == nil {
            loadCover(album, server: server, size: 300) { [weak row] image in
                guard elements.indices.contains(index) else { return }
                elements[index].image = image.carThumbnail(300)
                row?.elements = elements
            }
        }
        return section([row], header: header)
    }

    private func albumShelf(_ albums: [Record], server: Server, header: String) -> CPListSection {
        if #available(iOS 26.0, *) {
            return albumShelfModern(albums, server: server, header: header)
        }
        return section(albums.prefix(6).map { albumRow($0, server: server) }, header: header)
    }

    @available(iOS 26.0, *)
    private func stationShelfModern(_ stations: [Reply.Radio], server: Server, header: String) -> CPListSection {
        let limit = min(stations.count, Int(CPMaximumNumberOfGridImages))
        let shown = Array(stations.prefix(limit))
        var elements = [CPListImageRowItemCondensedElement]()
        for station in shown {
            let current = player.radio && player.track?.id == station.id
            let image = StationTile.image(for: station, size: 300)
            let subtitle = current ? NSLocalizedString("LIVE", comment: "") : (station.tagLine.isEmpty ? nil : station.tagLine)
            elements.append(CPListImageRowItemCondensedElement(image: image, imageShape: .roundedRectangle,
                                                               title: station.displayName,
                                                               subtitle: subtitle,
                                                               accessorySymbolName: current ? currentRowSymbol() : nil))
        }
        let row = CPListImageRowItem(text: nil, condensedElements: elements, allowsMultipleLines: false)
        row.listImageRowHandler = { [weak self] _, index, completion in
            Task { @MainActor in
                guard let self, self.live, shown.indices.contains(index) else { completion(); return }
                let lineup = self.fullRadioLineup()
                self.playStation(shown[index], in: lineup.isEmpty ? shown : lineup, on: server)
                completion()
            }
        }
        return section([row], header: header)
    }

    private func stationShelf(_ stations: [Reply.Radio], server: Server, header: String) -> CPListSection {
        if #available(iOS 26.0, *) {
            return stationShelfModern(stations, server: server, header: header)
        }
        let full = fullRadioLineup()
        let order = full.isEmpty ? stations : full
        let rows = stations.prefix(6).map { stationRow($0, lineup: order, server: server) }
        return section(Array(rows), header: header)
    }

    // MARK: Recents

    func recentsListTemplate() -> CPListTemplate {
        let template = CPListTemplate(title: NSLocalizedString("Recents", comment: ""), sections: [])
        recentsTemplate = template
        rebuildRecents()
        return template
    }

    func rebuildRecents() {
        guard live, let template = recentsTemplate else { return }
        template.updateSections(fit(recentsSections()))
    }

    private func recentsSections() -> [CPListSection] {
        guard let server else {
            return [section([messageRow(NSLocalizedString("Connect to a server to see recent items.", comment: ""),
                                        icon: "exclamationmark.triangle")])]
        }
        var sections = [CPListSection]()
        let albums = Array(snapshot.recentAlbums.prefix(6))
        if !albums.isEmpty {
            var items: [CPListSection] = [recentAlbumCards(albums, server: server,
                                                          header: NSLocalizedString("Recently Played", comment: ""))]
            let all = snapshot.recentAlbums
            if all.count > albums.count {
                let seeAll = seeAllRow("\(all.count) albums") { [weak self] in self?.openRecentAlbums(server) }
                items.append(section([seeAll]))
            }
            sections.append(contentsOf: items)
        }

        let stations = snapshot.recentStations(limit: 8)
        if !stations.isEmpty {
            sections.append(stationShelf(stations, server: server,
                                         header: NSLocalizedString("Stations", comment: "")))
            let all = fullRadioLineup()
            if all.count > stations.count {
                sections.append(section([seeAllRow("\(all.count) stations") { [weak self] in self?.openRadio() }]))
            }
        }

        let recentSongs = Array(snapshot.recentSongs.prefix(12))
        if !recentSongs.isEmpty {
            var rows = recentSongs.enumerated().map { index, song in
                songRow(song, number: nil, server: server, current: false) { [weak self] in
                    guard let self else { return }
                    let songs = self.snapshot.recentSongs
                    let position = songs.firstIndex { $0.id == song.id } ?? index
                    self.play(songs, at: position, on: server)
                }
            }
            if snapshot.recentSongs.count > recentSongs.count {
                rows.append(seeAllRow("\(snapshot.recentSongs.count) songs") { [weak self] in
                    self?.openRecentSongs(server)
                })
            }
            sections.append(section(rows, header: NSLocalizedString("Recent Songs", comment: "")))
        }

        if sections.isEmpty {
            sections.append(section([
                messageRow(NSLocalizedString("Nothing played yet", comment: ""), detail: NSLocalizedString("Play music to see it here.", comment: ""),
                           icon: "clock.arrow.circlepath"),
                link(NSLocalizedString("Shuffle all", comment: ""), nil, "shuffle") { [weak self] in
                    self?.quick(.shuffle)
                }
            ], header: NSLocalizedString("Recents", comment: "")))
        }
        return sections
    }

    func openRecentAlbums(_ server: Server) {
        let template = loadingTemplate(NSLocalizedString("Recently Played", comment: ""))
        push(template)
        let albums = snapshot.recentAlbums
        if albums.isEmpty {
            template.updateSections([section([messageRow(NSLocalizedString("No recently played albums yet.", comment: ""))])])
            return
        }
        template.updateSections(fit([section(albums.map { albumRow($0, server: server) })]))
    }

    func openRecentSongs(_ server: Server) {
        let template = loadingTemplate(NSLocalizedString("Recent Songs", comment: ""))
        push(template)
        let songs = snapshot.recentSongs
        guard !songs.isEmpty else {
            template.updateSections([section([messageRow(NSLocalizedString("No recently played songs yet.", comment: ""))])])
            return
        }
        let rows = songs.enumerated().map { index, song in
            songRow(song, number: nil, server: server, current: false) { [weak self] in
                self?.play(songs, at: index, on: server)
            }
        }
        template.updateSections(fit([section(rows)]))
    }

    // MARK: Row builders

    func albumRow(_ album: Record, server: Server) -> CPListItem {
        let placeholder = CoverPlaceholder.album(size: 200).carThumbnail(120)
        let image = rowImage(album, server: server, placeholder: placeholder)
        let item = CPListItem(text: album.label, detailText: album.artist, image: image)
        item.accessoryType = .disclosureIndicator
        if ArtworkLoader.shared.cached(album, on: server, size: 200) == nil {
            setRowCover(item, album, server, size: 200)
        }
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self, self.live else { completion(); return }
                self.openAlbum(album, server)
                completion()
            }
        }
        return item
    }

    func stationRow(_ station: Reply.Radio, lineup: [Reply.Radio], server: Server) -> CPListItem {
        let image = StationTile.image(for: station, size: 200).carThumbnail(120)
        let current = player.radio && player.track?.id == station.id
        var detail: String? = station.tagLine.isEmpty ? nil : station.tagLine
        if current {
            detail = NSLocalizedString("LIVE", comment: "")
            if let now = player.radioNowPlaying, !now.isEmpty { detail = "LIVE · " + now }
        }
        let item = CPListItem(text: station.displayName, detailText: detail, image: image)
        item.accessoryType = .none
        if current {
            item.setAccessoryImage(UIImage(systemName: currentRowSymbol()))
        } else if RadioFavorites.shared.isFavorite(station.id) {
            item.setAccessoryImage(UIImage(systemName: "heart.fill"))
        }
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self, self.live else { completion(); return }
                let order = lineup.isEmpty ? [station] : lineup
                self.playStation(station, in: order, on: server)
                completion()
            }
        }
        return item
    }

    func songRow(_ song: Record, number: Int?, server: Server, current: Bool,
                 accessory: String? = nil, action: @escaping @MainActor () -> Void) -> CPListItem {
        let placeholder = CoverPlaceholder.song(size: 200).carThumbnail(120)
        let image = rowImage(song, server: server, placeholder: placeholder)
        let title = number.map { "\($0 + 1). " + song.label } ?? song.label
        let detail = CarFormat.joined([song.artist, song.album, CarFormat.duration(song.duration)])
        let item = CPListItem(text: title, detailText: detail, image: image)
        if let accessory {
            item.setAccessoryImage(UIImage(systemName: accessory))
        } else if current {
            item.setAccessoryImage(UIImage(systemName: currentRowSymbol()))
        } else if song.starred != nil {
            item.setAccessoryImage(UIImage(systemName: "heart.fill"))
        } else {
            item.accessoryType = .none
        }
        if ArtworkLoader.shared.cached(song, on: server, size: 200) == nil {
            setRowCover(item, song, server, size: 200)
        }
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self, self.live else { completion(); return }
                action()
                completion()
            }
        }
        return item
    }

    func loadingTemplate(_ title: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        if #available(iOS 18.4, *) {
            template.showsSpinnerWhileEmpty = true
        } else {
            template.updateSections([section([messageRow(NSLocalizedString("Loading…", comment: ""))])])
        }
        template.emptyViewTitleVariants = [NSLocalizedString("Nothing here yet", comment: "")]
        template.emptyViewSubtitleVariants = [NSLocalizedString("Items will appear here once they are available.", comment: "")]
        return template
    }

    func fit(_ sections: [CPListSection]) -> [CPListSection] {
        let maxSections = max(1, Int(CPListTemplate.maximumSectionCount))
        let maxItems = max(1, Int(CPListTemplate.maximumItemCount))
        var remaining = maxItems
        var result = [CPListSection]()
        for section in sections.prefix(maxSections) {
            let items = section.items
            guard !items.isEmpty else { continue }
            if items.count <= remaining {
                result.append(section)
                remaining -= items.count
            } else if remaining > 0 {
                result.append(CPListSection(items: Array(items.prefix(remaining)),
                                            header: section.header,
                                            sectionIndexTitle: section.sectionIndexTitle))
                remaining = 0
            }
            if remaining <= 0 { break }
        }
        return result
    }

    // MARK: Library

    func libraryListTemplate() -> CPListTemplate {
        let template = CPListTemplate(title: NSLocalizedString("Library", comment: ""), sections: [])
        libraryTemplate = template
        rebuildLibrary()
        return template
    }

    func rebuildLibrary() {
        guard live, let template = libraryTemplate else { return }
        if #available(iOS 26.0, *) {
            let maxButtons = max(0, min(Int(CPListTemplate.maximumHeaderGridButtonCount), shortcuts.count))
            let buttons = shortcuts.prefix(maxButtons).map { shortcut -> CPGridButton in
                let image = gridButtonImage(shortcut.icon)
                return CPGridButton(titleVariants: [shortcut.title], image: image) { [weak self] _ in
                    Task { @MainActor in self?.performShortcut(shortcut.action) }
                }
            }
            template.headerGridButtons = buttons.isEmpty ? nil : Array(buttons)
        }
        let counts = snapshot.counts
        let server = self.server
        var rows = [CPListItem]()
        rows.append(libraryRow(NSLocalizedString("Playlists", comment: ""),
                               countText(counts.playlists, singular: "playlist", plural: "playlists"),
                               icon: "music.note.list") { [weak self] in self?.openPlaylists() })
        rows.append(libraryRow(NSLocalizedString("Albums", comment: ""),
                               countText(counts.albums, singular: "album", plural: "albums"),
                               icon: "square.stack") { [weak self] in self?.openAlbums() })
        rows.append(libraryRow(NSLocalizedString("Artists", comment: ""),
                               countText(counts.artists, singular: "artist", plural: "artists"),
                               icon: "music.mic") { [weak self] in self?.openArtists() })
        rows.append(libraryRow(NSLocalizedString("Songs", comment: ""),
                               countText(counts.songs, singular: "song", plural: "songs", cap: 500),
                               icon: "music.note") { [weak self] in self?.openSongs() })
        rows.append(libraryRow(NSLocalizedString("Recently Added", comment: ""),
                               countText(snapshot.counts.recentlyAdded, singular: "album", plural: "albums", cap: 500),
                               icon: "sparkles") { [weak self] in self?.openRecentlyAdded() })
        rows.append(libraryRow(NSLocalizedString("Recently Played", comment: ""),
                               countText(snapshot.recentSongs.isEmpty ? counts.recentlyPlayed : snapshot.recentSongs.count,
                                         singular: "song", plural: "songs"),
                               icon: "clock.arrow.circlepath") { [weak self] in self?.openRecentlyPlayed() })
        rows.append(libraryRow(NSLocalizedString("Favorites", comment: ""),
                               countText(counts.favorites, singular: "song", plural: "songs"),
                               icon: "heart") { [weak self] in self?.openFavorites() })
        let downloads = server.map { Media.shared.downloads($0).count } ?? counts.downloads
        rows.append(libraryRow(NSLocalizedString("Downloads", comment: ""),
                               countText(downloads, singular: "song", plural: "songs"),
                               icon: "arrow.down.circle") { [weak self] in self?.openDownloads() })
        rows.append(libraryRow(NSLocalizedString("Radio", comment: ""),
                               countText(snapshot.stations.isEmpty ? counts.radio : snapshot.stations.count,
                                         singular: "station", plural: "stations"),
                               icon: "antenna.radiowaves.left.and.right") { [weak self] in self?.openRadio() })

        var sections = [CPListSection]()
        if #available(iOS 26.0, *) {
            let maxButtons = min(Int(CPListTemplate.maximumHeaderGridButtonCount), shortcuts.count)
            if maxButtons < shortcuts.count {
                let overflow = shortcuts.dropFirst(maxButtons).map { shortcutRow($0) }
                sections.append(section(overflow, header: NSLocalizedString("Shortcuts", comment: "")))
            }
        } else {
            sections.append(section(shortcuts.map { shortcutRow($0) }, header: NSLocalizedString("Shortcuts", comment: "")))
        }
        sections.append(section(rows))
        template.updateSections(fit(sections))
    }

    @available(iOS 26.0, *)
    private func gridButtonImage(_ icon: String) -> UIImage {
        let size = CPListTemplate.maximumGridButtonImageSize
        let side = max(24, min(size.width, size.height))
        let bounds = CGSize(width: side, height: side)
        let config = UIImage.SymbolConfiguration(pointSize: side * 0.46, weight: .semibold)
        guard let symbol = UIImage(systemName: icon, withConfiguration: config) else { return UIImage() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: bounds, format: format).image { _ in
            // Header grid artwork is displayed verbatim on some head units.
            // Keep contrast independent of both the phone and dashboard appearance.
            let color: UIColor
            switch icon {
            case "heart.fill": color = UIColor(red:0.76,green:0.09,blue:0.29,alpha:1)
            case "arrow.down.circle.fill": color = UIColor(red:0.03,green:0.43,blue:0.38,alpha:1)
            case "antenna.radiowaves.left.and.right": color = UIColor(red:0.10,green:0.35,blue:0.76,alpha:1)
            default: color = UIColor(red:0.40,green:0.22,blue:0.76,alpha:1)
            }
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin:.zero,size:bounds).insetBy(dx:side*0.04,dy:side*0.04),
                         cornerRadius:side*0.24).fill()
            let ratio = side * 0.59 / max(symbol.size.width,symbol.size.height)
            let rect = CGRect(x:(side-symbol.size.width*ratio)/2,y:(side-symbol.size.height*ratio)/2,
                              width:symbol.size.width*ratio,height:symbol.size.height*ratio)
            symbol.withTintColor(.white, renderingMode:.alwaysOriginal).draw(in:rect)
        }
        return rendered.withRenderingMode(.alwaysOriginal)
    }

    private var shortcuts: [LibraryShortcut] {
        [
            LibraryShortcut(title: NSLocalizedString("Shuffle", comment: ""), icon: "shuffle", action: .shuffleAll),
            LibraryShortcut(title: NSLocalizedString("Favorites", comment: ""), icon: "heart.fill", action: .favorites),
            LibraryShortcut(title: NSLocalizedString("Downloads", comment: ""), icon: "arrow.down.circle.fill", action: .downloads),
            LibraryShortcut(title: NSLocalizedString("Radio", comment: ""), icon: "antenna.radiowaves.left.and.right", action: .radio)
        ]
    }

    private func performShortcut(_ action: LibraryShortcutAction) {
        switch action {
        case .shuffleAll: quick(.shuffle)
        case .favorites: openFavorites()
        case .downloads: openDownloads()
        case .radio: openRadio()
        }
    }

    private func shortcutRow(_ shortcut: LibraryShortcut) -> CPListItem {
        link(shortcut.title, nil, shortcut.icon) { [weak self] in
            self?.performShortcut(shortcut.action)
        }
    }

    private func libraryRow(_ title: String, _ detail: String?, icon: String,
                            _ action: @escaping @MainActor () -> Void) -> CPListItem {
        link(title, detail, icon, action)
    }

    private func localServer() -> Server? {
        guard let server else {
            presentMessage(NSLocalizedString("No server", comment: ""),
                           NSLocalizedString("Open Open Pod on your iPhone to connect to a server first.", comment: ""))
            return nil
        }
        return server
    }

    func loadInto(_ template: CPListTemplate, server: Server,
                  _ load: @escaping @MainActor () async throws -> [CPListSection]) {
        if #available(iOS 18.4, *) {
            template.showsSpinnerWhileEmpty = true
        } else {
            template.updateSections([section([messageRow(NSLocalizedString("Loading…", comment: ""))])])
        }
        Task { @MainActor [weak self, weak template] in
            guard let self, let template else { return }
            do {
                let sections = try await load()
                guard self.live, !Task.isCancelled else { return }
                if #available(iOS 18.4, *) { template.showsSpinnerWhileEmpty = false }
                template.updateSections(self.fit(sections))
            } catch {
                guard self.live, !Task.isCancelled else { return }
                if #available(iOS 18.4, *) { template.showsSpinnerWhileEmpty = false }
                self.showListError(error, in: template, server: server, reload: load)
            }
        }
    }

    private func showListError(_ error: Error, in template: CPListTemplate, server: Server,
                               reload: @escaping @MainActor () async throws -> [CPListSection]) {
        let retry = link(NSLocalizedString("Try Again", comment: ""), nil, "arrow.clockwise") { [weak self, weak template] in
            guard let self, let template else { return }
            self.loadInto(template, server: server, reload)
        }
        let message = NSLocalizedString("Couldn't load this list.", comment: "") + " " + error.localizedDescription
        template.updateSections([section([
            messageRow(message, icon: "exclamationmark.triangle"),
            retry
        ])])
    }

    private func emptySections(_ text: String, icon: String = "music.note") -> [CPListSection] {
        [section([messageRow(text, icon: icon)])]
    }

    // MARK: Playlists / library lists

    func openPlaylists() {
        guard let server = browseServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Playlists", comment: ""))
        push(template)
        loadInto(template, server: server) { [weak self] in
            let reply = try await server.get("getPlaylists")
            let lists = reply.playlists?.playlist ?? []
            guard let self else { return [] }
            guard !lists.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("No playlists yet", comment: ""), detail: NSLocalizedString("Create a playlist on your iPhone.", comment: ""),
                                                       icon: "music.note.list")])]
            }
            let rows = lists.prefix(self.rowLimit).map { list in
                self.link(list.label, NSLocalizedString("Playlist", comment: ""), "music.note.list") { [weak self] in
                    self?.openPlaylist(list, server: server)
                }
            }
            return [self.section(Array(rows))]
        }
    }

    func openPlaylist(_ list: Record, server: Server) {
        let template = loadingTemplate(list.label)
        push(template)
        loadInto(template, server: server) { [weak self] in
            let reply = try await server.get("getPlaylist", ["id": list.id])
            let songs = reply.playlist?.entry ?? []
            guard let self else { return [] }
            guard !songs.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("This playlist is empty", comment: ""), detail: NSLocalizedString("Add songs in Open Pod on iPhone.", comment: ""),
                                                       icon: "music.note.list")])]
            }
            let shown = songs.prefix(self.rowLimit)
            var rows = [CPListItem]()
            if shown.count > 1 {
                rows.append(self.link(NSLocalizedString("Shuffle playlist", comment: ""), nil, "shuffle") { [weak self] in
                    self?.play(Array(songs).shuffled(), at: 0, on: server)
                })
            }
            for (index, song) in shown.enumerated() {
                let current = !self.player.radio && self.player.track?.id == song.id
                rows.append(self.songRow(song, number: index, server: server, current: current) { [weak self] in
                    self?.play(songs, at: index, on: server)
                })
            }
            return [self.section(rows)]
        }
    }

    func openAlbums() {
        guard let server = browseServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Albums", comment: ""))
        push(template)
        loadInto(template, server: server) { [weak self] in
            let reply = try await server.get("getAlbumList2", ["type": "alphabeticalByName", "size": "500"])
            let albums = reply.albumList2?.album ?? []
            guard let self else { return [] }
            guard !albums.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("No albums found.", comment: ""), icon: "square.stack")])]
            }
            return [self.section(albums.prefix(self.rowLimit).map { self.albumRow($0, server: server) })]
        }
    }

    func openArtists() {
        guard let server = browseServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Artists", comment: ""))
        push(template)
        loadInto(template, server: server) { [weak self] in
            let reply = try await server.get("getArtists")
            let artists = reply.artistRows
            guard let self else { return [] }
            guard !artists.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("No artists found.", comment: ""), icon: "music.mic")])]
            }
            let rows = artists.prefix(self.rowLimit).map { artist in
                self.link(artist.label, nil, "music.mic") { [weak self] in
                    self?.openArtist(artist, server: server)
                }
            }
            return [self.section(Array(rows))]
        }
    }

    func openArtist(_ artist: Record, server: Server) {
        let template = loadingTemplate(artist.label)
        push(template)
        loadInto(template, server: server) { [weak self] in
            var artistID = artist.id
            if artistID.isEmpty {
                let lookup = try await server.get("search3", ["query": artist.label, "artistCount": "10",
                                                              "songCount": "0", "albumCount": "0"])
                artistID = lookup.searchResult3?.artist?.first {
                    $0.label.caseInsensitiveCompare(artist.label) == .orderedSame
                }?.id ?? ""
            }
            guard let self else { return [] }
            guard !artistID.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("Artist unavailable on this server.", comment: ""),
                                                       icon: "music.mic")])]
            }
            let reply = try await server.get("getArtist", ["id": artistID])
            let albums = reply.artist?.album ?? []
            guard !albums.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("No albums found for this artist.", comment: ""),
                                                       icon: "square.stack")])]
            }
            return [self.section(albums.prefix(self.rowLimit).map { self.albumRow($0, server: server) })]
        }
    }

    func openSongs() {
        guard let server = browseServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Songs", comment: ""))
        push(template)
        loadInto(template, server: server) { [weak self] in
            let reply = try await server.get("search3", ["query": "", "songCount": "500", "artistCount": "0", "albumCount": "0"])
            let songs = (reply.searchResult3?.song ?? []).sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            guard let self else { return [] }
            guard !songs.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("No songs found.", comment: ""), icon: "music.note")])]
            }
            var rows = [CPListItem]()
            if songs.count > 1 {
                rows.append(self.link(NSLocalizedString("Shuffle songs", comment: ""), nil, "shuffle") { [weak self] in
                    self?.play(songs.shuffled(), at: 0, on: server)
                })
            }
            let shown = songs.prefix(max(0, self.rowLimit - rows.count))
            for (index, song) in shown.enumerated() {
                let current = !self.player.radio && self.player.track?.id == song.id
                rows.append(self.songRow(song, number: nil, server: server, current: current) { [weak self] in
                    self?.play(songs, at: index, on: server)
                })
            }
            return [self.section(rows)]
        }
    }

    func openRecentlyAdded() {
        guard let server = browseServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Recently Added", comment: ""))
        push(template)
        loadInto(template, server: server) { [weak self] in
            let reply = try await server.get("getAlbumList2", ["type": "newest", "size": "500"])
            let albums = reply.albumList2?.album ?? []
            guard let self else { return [] }
            guard !albums.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("No recently added albums yet.", comment: ""),
                                                       icon: "sparkles")])]
            }
            return [self.section(albums.prefix(self.rowLimit).map { self.albumRow($0, server: server) })]
        }
    }

    func openRecentlyPlayed() {
        guard let server = localServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Recently Played", comment: ""))
        push(template)
        let songs = snapshot.recentSongs
        guard !songs.isEmpty else {
            template.updateSections([section([
                messageRow(NSLocalizedString("No recently played songs yet.", comment: ""), icon: "clock.arrow.circlepath")
            ])])
            return
        }
        let shown = songs.prefix(rowLimit)
        var rows = [CPListItem]()
        if songs.count > 1 {
            rows.append(link(NSLocalizedString("Shuffle recent songs", comment: ""), nil, "shuffle") { [weak self] in
                self?.play(songs.shuffled(), at: 0, on: server)
            })
        }
        for (index, song) in shown.enumerated() {
            let current = !player.radio && player.track?.id == song.id
            rows.append(songRow(song, number: nil, server: server, current: current) { [weak self] in
                self?.play(songs, at: index, on: server)
            })
        }
        template.updateSections(fit([section(rows)]))
    }

    func openFavorites() {
        guard let server = browseServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Favorites", comment: ""))
        push(template)
        loadInto(template, server: server) { [weak self] in
            let reply = try await server.get("getStarred2")
            let songs = reply.starred2?.song ?? []
            guard let self else { return [] }
            guard !songs.isEmpty else {
                return [self.section([self.messageRow(NSLocalizedString("No favorite songs yet", comment: ""), detail: NSLocalizedString("Tap the heart in Now Playing.", comment: ""),
                                                       icon: "heart")])]
            }
            var rows = [CPListItem]()
            if songs.count > 1 {
                rows.append(self.link(NSLocalizedString("Shuffle favorites", comment: ""), nil, "shuffle") { [weak self] in
                    self?.play(songs.shuffled(), at: 0, on: server)
                })
            }
            let shown = songs.prefix(max(0, self.rowLimit - rows.count))
            for (index, song) in shown.enumerated() {
                let current = !self.player.radio && self.player.track?.id == song.id
                rows.append(self.songRow(song, number: nil, server: server, current: current) { [weak self] in
                    self?.play(songs, at: index, on: server)
                })
            }
            return [self.section(rows)]
        }
    }

    // MARK: Downloads list

    func openDownloads() {
        guard localServer() != nil else { return }
        let template = loadingTemplate(NSLocalizedString("Downloads", comment: ""))
        downloadsTemplate = template
        push(template)
        rebuildDownloadsIfOpen()
    }

    func rebuildDownloadsIfOpen() {
        guard live, let server, let template = downloadsTemplate else { return }
        template.updateSections(fit(downloadsSections(server)))
    }

    private func downloadsSections(_ server: Server) -> [CPListSection] {
        let songs = Media.shared.downloads(server)
        guard !songs.isEmpty else {
            return [section([
                messageRow(NSLocalizedString("No downloads yet.", comment: ""), detail: NSLocalizedString("Save songs from Now Playing.", comment: ""), icon: "arrow.down.circle")
            ], header: NSLocalizedString("Downloads", comment: ""))]
        }
        let shown = songs.prefix(rowLimit)
        var rows = [CPListItem]()
        if songs.count > 1 {
            rows.append(link(NSLocalizedString("Shuffle downloads", comment: ""), nil, "shuffle") { [weak self] in
                self?.play(songs.shuffled(), at: 0, on: server)
            })
        }
        for (index, song) in shown.enumerated() {
            let current = !player.radio && player.track?.id == song.id
            rows.append(songRow(song, number: nil, server: server, current: current) { [weak self] in
                self?.play(songs, at: index, on: server)
            })
        }
        return [section(rows, header: NSLocalizedString("Saved for offline", comment: ""))]
    }

    // MARK: Radio list

    func openRadio() {
        guard let server = browseServer() else { return }
        let template = loadingTemplate(NSLocalizedString("Radio", comment: ""))
        stationListTemplate = template
        push(template)
        if snapshot.stations.isEmpty {
            loadInto(template, server: server) { [weak self] in
                let loaded = try await server.radioStations()
                guard let self else { return [] }
                if !loaded.isEmpty {
                    self.snapshot.stations = loaded
                    self.snapshot.counts.radio = loaded.count
                    self.saveSnapshot()
                    self.rebuildHome()
                    self.rebuildRecents()
                    self.rebuildLibrary()
                }
                return self.radioSections(server)
            }
        } else {
            template.updateSections(fit(radioSections(server)))
        }
    }

    func refreshActiveRadio() {
        guard live, let server, let template = stationListTemplate else { return }
        template.updateSections(fit(radioSections(server)))
    }

    private func radioSections(_ server: Server) -> [CPListSection] {
        let all = snapshot.stations
        guard !all.isEmpty else {
            return [section([
                messageRow(NSLocalizedString("No radio stations yet.", comment: ""), icon: "antenna.radiowaves.left.and.right"),
                messageRow(NSLocalizedString("Add stations in Navidrome to listen here.", comment: ""), icon: "server.rack")
            ])]
        }
        let lineup = fullRadioLineup()
        let favorites = lineup.filter { RadioFavorites.shared.isFavorite($0.id) }
        var sections = [CPListSection]()
        // Favorites, all stations grouped by country, then uncategorized — mirroring
        // the phone's folder list (Favorites · one folder per country · uncategorized).
        if !favorites.isEmpty {
            sections.append(section(RadioFavorites.shared.sorted(favorites).map { stationRow($0, lineup: lineup, server: server) },
                                    header: NSLocalizedString("Favorites", comment: "")))
        }
        for code in Reply.Radio.countries(lineup) {
            let stations = RadioFavorites.shared.sorted(lineup.filter { $0.info.code == code })
            guard !stations.isEmpty else { continue }
            sections.append(section(stations.map { stationRow($0, lineup: lineup, server: server) },
                                    header: StationName.country(code)))
        }
        let uncategorized = RadioFavorites.shared.sorted(lineup.filter { $0.info.code == nil })
        if !uncategorized.isEmpty {
            sections.append(section(uncategorized.map { stationRow($0, lineup: lineup, server: server) },
                                    header: NSLocalizedString("Other Stations", comment: "")))
        }
        return sections
    }

    // MARK: Limits

    var rowLimit: Int {
        max(1, Int(CPListTemplate.maximumItemCount) - 2)
    }

    // MARK: Album detail

    func openAlbum(_ album: Record, _ server: Server) {
        let template = CPListTemplate(title: album.label, sections: [])
        if #available(iOS 18.4, *) { template.showsSpinnerWhileEmpty = true }
        let session = CarAlbumSession(album: album, server: server, template: template)
        activeAlbum = session
        refreshAlbum(session)
        push(template)
        loadAlbum(session)
    }

    func loadAlbum(_ session: CarAlbumSession) {
        guard !session.loading else { return }
        session.loading = true
        session.loadError = nil
        if #available(iOS 18.4, *) {
            session.template.showsSpinnerWhileEmpty = true
        } else {
            session.template.updateSections([section([messageRow(NSLocalizedString("Loading…", comment: ""))])])
        }
        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            do {
                let reply = try await session.server.get("getAlbum", ["id": session.album.id])
                guard self.live, !Task.isCancelled, self.activeAlbum === session else { return }
                session.songs = reply.album?.song ?? []
                session.loaded = true
                session.loading = false
                if #available(iOS 18.4, *) { session.template.showsSpinnerWhileEmpty = false }
                self.refreshAlbum(session)
                self.requestAlbumCover(session)
            } catch {
                guard self.live, !Task.isCancelled, self.activeAlbum === session else { return }
                session.loading = false
                session.loadError = error.localizedDescription
                if #available(iOS 18.4, *) { session.template.showsSpinnerWhileEmpty = false }
                session.template.updateSections([self.section([
                    self.messageRow(NSLocalizedString("Couldn't load this album.", comment: "") + " " + error.localizedDescription,
                                    icon: "exclamationmark.triangle"),
                    self.link(NSLocalizedString("Try Again", comment: ""), nil, "arrow.clockwise") { [weak self, weak session] in
                        guard let self, let session else { return }
                        self.loadAlbum(session)
                    }
                ])])
            }
        }
    }

    func requestAlbumCover(_ session: CarAlbumSession) {
        guard !session.coverRequested, session.coverImage == nil else { return }
        session.coverRequested = true
        loadCover(session.album, server: session.server, size: 420) { [weak self, weak session] image in
            guard let self, let session, self.live else { return }
            session.coverImage = image
            if self.activeAlbum === session { self.refreshAlbum(session) }
        }
    }

    func refreshActiveAlbum() {
        guard live, let session = activeAlbum else { return }
        refreshAlbum(session)
    }

    private func refreshAlbum(_ session: CarAlbumSession) {
        guard live else { return }
        let template = session.template
        guard session.loaded else {
            if session.loadError == nil, session.songs.isEmpty {
                // Leave the loading spinner / loading row in place while the request runs.
                if #unavailable(iOS 18.4) {
                    template.updateSections([section([messageRow(NSLocalizedString("Loading…", comment: ""))])])
                }
            }
            return
        }
        let songs = session.songs
        let album = session.album
        let server = session.server

        if songs.isEmpty {
            if #available(iOS 26.4, *), let header = makeAlbumHeader(session) { template.listHeader = header }
            template.updateSections([section([messageRow(NSLocalizedString("This album has no tracks.", comment: ""),
                                                         icon: "music.note")])])
            return
        }

        let actions = albumActions(session)
        let headerCount: Int
        if #available(iOS 26.4, *) {
            headerCount = max(0, min(actions.count, Int(CPListTemplateDetailsHeader.maximumActionButtonCount)))
            if let header = makeAlbumHeader(session) {
                let buttons = actions.prefix(headerCount).map { makeAlbumHeaderButton($0, session: session) }
                header.actionButtons = Array(buttons)
                template.listHeader = header
            }
        } else {
            headerCount = 0
        }
        let overflow = Array(actions.dropFirst(headerCount))

        var sections = [CPListSection]()
        var actionRows = [CPListItem]()
        if #available(iOS 26.4, *) {
            if !overflow.isEmpty {
                actionRows = overflow.map { albumActionRow($0, session: session) }
            }
        } else {
            // Pre-26.4 fallback: compact cover row then every action row.
            let placeholder = CoverPlaceholder.album(size: 200).carThumbnail(120)
            let image = rowImage(album, server: server, placeholder: placeholder)
            let meta = albumSubtitle(songs)
            let cover = CPListItem(text: album.label, detailText: CarFormat.joined([album.artist, meta]), image: image)
            cover.isEnabled = false
            cover.accessoryType = .none
            if ArtworkLoader.shared.cached(album, on: server, size: 200) == nil {
                setRowCover(cover, album, server, size: 200)
            }
            actionRows.append(cover)
            actionRows.append(contentsOf: actions.map { albumActionRow($0, session: session) })
        }
        if !actionRows.isEmpty {
            sections.append(section(actionRows))
        }

        let shown = songs.prefix(rowLimit)
        var trackRows = [CPListItem]()
        for (index, song) in shown.enumerated() {
            let current = !player.radio && player.track?.id == song.id
            trackRows.append(songRow(song, number: index, server: server, current: current) { [weak self] in
                guard let self else { return }
                if !self.player.radio, self.player.track?.id == song.id {
                    self.openNowPlaying()
                } else {
                    self.play(songs, at: index, on: server)
                }
            })
        }
        sections.append(section(trackRows))
        template.updateSections(fit(sections))
    }

    private func albumSubtitle(_ songs: [Record]) -> String? {
        let countText = songs.count == 1
            ? NSLocalizedString("1 track", comment: "")
            : String(format: NSLocalizedString("%d tracks", comment: ""), songs.count)
        return CarFormat.joined([countText, CarFormat.totalDuration(songs)])
    }

    @available(iOS 26.4, *)
    private func makeAlbumHeader(_ session: CarAlbumSession) -> CPListTemplateDetailsHeader? {
        let image = session.coverImage
            ?? CoverPlaceholder.album(size: 420)
        let meta = albumSubtitle(session.songs)
        let artist = session.album.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasArtist = artist?.isEmpty == false
        let subtitle = hasArtist ? artist : meta
        let header = CPListTemplateDetailsHeader(thumbnail: CPThumbnailImage(image: image),
                                                 title: session.album.label,
                                                 subtitle: subtitle,
                                                 actionButtons: [])
        if hasArtist, let meta {
            header.bodyVariants = [NSAttributedString(string: meta)]
        }
        header.wantsAdaptiveBackgroundStyle = session.coverImage != nil
        return header
    }

    @available(iOS 26.4, *)
    private func makeAlbumHeaderButton(_ action: AlbumAction, session: CarAlbumSession) -> CPButton {
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        let image = UIImage(systemName: action.icon, withConfiguration: config) ?? UIImage()
        let button = CPButton(image: image) { [weak self, weak session] _ in
            Task { @MainActor in
                guard let self, let session else { return }
                self.performAlbumAction(action.kind, session: session)
            }
        }
        button.title = action.title
        button.isEnabled = action.enabled
        return button
    }

    private func albumActionRow(_ action: AlbumAction, session: CarAlbumSession) -> CPListItem {
        let image = UIImage(systemName: action.icon)
        let item = CPListItem(text: action.title, detailText: action.detail, image: image)
        item.isEnabled = action.enabled
        if action.enabled {
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self, weak session] _, completion in
                Task { @MainActor in
                    guard let self, let session else { completion(); return }
                    self.performAlbumAction(action.kind, session: session)
                    completion()
                }
            }
        } else {
            item.accessoryType = .none
        }
        return item
    }

    private func albumActions(_ session: CarAlbumSession) -> [AlbumAction] {
        let songs = session.songs
        let server = session.server
        let allStarred = !songs.isEmpty && songs.allSatisfy { $0.starred != nil }
        let favoriteDetail: String? = session.favoriteBusy
            ? NSLocalizedString("Updating…", comment: "")
            : (allStarred ? NSLocalizedString("All songs are favorites", comment: "") : NSLocalizedString("Star all songs in this album", comment: ""))
        let unsaved = songs.filter { !Media.shared.saved(server, $0) }
        let jobs = unsaved.compactMap { Transfers.shared.job(for: server, $0) }
        let failed = jobs.first(where: { $0.failure != nil })
        let active = jobs.filter { $0.failure == nil }
        let downloadAction: AlbumAction
        if unsaved.isEmpty {
            downloadAction = AlbumAction(kind: .download, title: NSLocalizedString("Downloaded", comment: ""),
                                         icon: "checkmark.circle", enabled: false,
                                         detail: NSLocalizedString("Available offline", comment: ""))
        } else if let failed {
            downloadAction = AlbumAction(kind: .download, title: NSLocalizedString("Retry Download", comment: ""),
                                         icon: "arrow.down.circle", enabled: true,
                                         detail: failed.failure ?? NSLocalizedString("Download failed. Tap to retry.", comment: ""))
        } else if !active.isEmpty {
            let fractions = active.compactMap(\.fraction)
            let progress = fractions.isEmpty ? nil : fractions.reduce(0, +) / Double(fractions.count)
            let detail: String
            if let progress {
                detail = String(format: NSLocalizedString("Downloading %d%%", comment: ""), Int((progress * 100).rounded()))
            } else {
                detail = NSLocalizedString("Downloading…", comment: "")
            }
            downloadAction = AlbumAction(kind: .download, title: NSLocalizedString("Downloading", comment: ""),
                                         icon: "arrow.down.circle.fill", enabled: false, detail: detail)
        } else {
            let count = unsaved.count
            let detail = count == 1
                ? NSLocalizedString("Save 1 track for offline listening", comment: "")
                : String(format: NSLocalizedString("Save %d tracks for offline listening", comment: ""), count)
            downloadAction = AlbumAction(kind: .download, title: NSLocalizedString("Download", comment: ""),
                                         icon: "arrow.down.circle", enabled: true, detail: detail)
        }
        return [
            AlbumAction(kind: .play, title: NSLocalizedString("Play", comment: ""), icon: "play.fill",
                        enabled: !songs.isEmpty, detail: NSLocalizedString("Play from the first track", comment: "")),
            AlbumAction(kind: .shuffle, title: NSLocalizedString("Shuffle", comment: ""), icon: "shuffle",
                        enabled: songs.count > 1, detail: NSLocalizedString("Play this album shuffled", comment: "")),
            AlbumAction(kind: .favorite, title: allStarred ? NSLocalizedString("Unfavorite", comment: "") : NSLocalizedString("Favorite", comment: ""),
                        icon: allStarred ? "heart.fill" : "heart", enabled: !session.favoriteBusy && !songs.isEmpty,
                        detail: favoriteDetail),
            downloadAction,
            AlbumAction(kind: .more, title: NSLocalizedString("More", comment: ""), icon: "ellipsis.circle",
                        enabled: !songs.isEmpty, detail: NSLocalizedString("Play next, add to queue or start album radio", comment: ""))
        ]
    }

    private func performAlbumAction(_ kind: AlbumActionKind, session: CarAlbumSession) {
        let server = session.server
        let songs = session.songs
        switch kind {
        case .play:
            guard !songs.isEmpty else { return }
            play(songs, at: 0, on: server)
        case .shuffle:
            guard !songs.isEmpty else { return }
            play(songs.shuffled(), at: 0, on: server)
        case .favorite:
            toggleAlbumFavorite(session)
        case .download:
            let unsaved = songs.filter { !Media.shared.saved(server, $0) }
            guard !unsaved.isEmpty else { return }
            var firstError: Error?
            for song in unsaved {
                do {
                    try Transfers.shared.enqueue(server, song)
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            if let error = firstError {
                presentMessage(NSLocalizedString("Download unavailable", comment: ""), error.localizedDescription)
            }
            refreshActiveAlbum()
            updateNowPlaying()
        case .more:
            presentAlbumMore(session)
        }
    }

    private func toggleAlbumFavorite(_ session: CarAlbumSession) {
        guard !session.favoriteBusy, !session.songs.isEmpty else { return }
        session.favoriteBusy = true
        let adding = !session.songs.allSatisfy { $0.starred != nil }
        let stamp = adding ? CarDate.string(Date()) : nil
        let ids = session.songs.map(\.id)
        refreshActiveAlbum()
        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            var failed: Error?
            for id in ids {
                do {
                    _ = try await session.server.get(adding ? "star" : "unstar", ["id": id])
                    for index in session.songs.indices where session.songs[index].id == id {
                        session.songs[index].starred = stamp
                    }
                    self.applyFavorite(id, stamp)
                } catch {
                    if failed == nil { failed = error }
                    break
                }
            }
            session.favoriteBusy = false
            self.refreshActiveAlbum()
            self.refreshCountsSoon()
            if let failed {
                self.presentMessage(NSLocalizedString("Favorite unavailable", comment: ""), failed.localizedDescription)
            }
        }
    }

    private func presentAlbumMore(_ session: CarAlbumSession) {
        let title = session.album.label
        let playNext = CPAlertAction(title: NSLocalizedString("Play Next", comment: ""), style: .default) { [weak self, weak session] _ in
            Task { @MainActor in
                guard let self else { return }
                self.interface.dismissTemplate(animated: true, completion: nil)
                guard let session else { return }
                let albumSongs = session.songs
                guard !albumSongs.isEmpty else { return }
                if self.player.track == nil || self.player.radio || self.player.queue.isEmpty
                    || self.player.server?.scope != session.server.scope {
                    self.play(albumSongs, at: 0, on: session.server)
                } else {
                    for song in albumSongs.reversed() {
                        self.player.enqueue(song, on: session.server, next: true)
                    }
                    self.updateNowPlaying()
                }
            }
        }
        let addQueue = CPAlertAction(title: NSLocalizedString("Add to Queue", comment: ""), style: .default) { [weak self, weak session] _ in
            Task { @MainActor in
                guard let self else { return }
                self.interface.dismissTemplate(animated: true, completion: nil)
                guard let session else { return }
                let albumSongs = session.songs
                guard !albumSongs.isEmpty else { return }
                if self.player.track == nil || self.player.radio || self.player.queue.isEmpty
                    || self.player.server?.scope != session.server.scope {
                    self.play(albumSongs, at: 0, on: session.server)
                } else {
                    for song in albumSongs {
                        self.player.enqueue(song, on: session.server, next: false)
                    }
                    self.updateNowPlaying()
                }
            }
        }
        let albumRadio = CPAlertAction(title: NSLocalizedString("Start Album Radio", comment: ""), style: .default) { [weak self, weak session] _ in
            Task { @MainActor in
                guard let self, let session else { return }
                self.interface.dismissTemplate(animated: true, completion: nil)
                await self.startAlbumRadio(session)
            }
        }
        let cancel = CPAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel) { [weak self] _ in
            Task { @MainActor in self?.interface.dismissTemplate(animated: true, completion: nil) }
        }
        let sheet = CPActionSheetTemplate(title: title, message: NSLocalizedString("Album actions", comment: ""),
                                          actions: [playNext, addQueue, albumRadio, cancel])
        interface.presentTemplate(sheet, animated: true, completion: nil)
    }

    private func startAlbumRadio(_ session: CarAlbumSession) async {
        let album = session.album
        var seed: Record?
        if let first = session.songs.first {
            seed = first
            if seed?.albumId == nil { seed?.albumId = album.id }
            if seed?.album == nil || seed?.album?.isEmpty == true { seed?.album = album.label }
            if seed?.artist == nil { seed?.artist = album.artist }
        } else if !album.id.isEmpty {
            var record = album
            record.albumId = album.id
            seed = record
        }
        guard let song = seed else { return }
        do {
            let tracks = try await session.server.mix(.album(song), history: [song.id])
            guard live, !Options.enabled("localPlayback"), Vault.read()?.scope == session.server.scope else { return }
            player.repeatOne = false
            player.repeatQueue = false
            player.setShuffle(false)
            player.librarySource = session.server
            player.start([song] + tracks, 0, session.server, mix: .album(song))
            openNowPlaying()
        } catch {
            presentMessage(NSLocalizedString("Radio unavailable", comment: ""), error.localizedDescription)
        }
    }

    // MARK: Up Next / Queue

    func makeUpNextTemplate() -> CPListTemplate {
        let title = player.radio ? NSLocalizedString("Stations", comment: "") : NSLocalizedString("Up Next", comment: "")
        let template = CPListTemplate(title: title, sections: [])
        activeUpNext = template
        template.updateSections(fit(upNextSections()))
        return template
    }

    func refreshUpNext() {
        guard live, let template = activeUpNext else { return }
        template.updateSections(fit(upNextSections()))
    }

    private func upNextSections() -> [CPListSection] {
        if player.radio { return radioUpNextSections() }
        let server = player.server ?? self.server
        var sections = [CPListSection]()
        if let track = player.track {
            let image: UIImage
            if let server {
                image = rowImage(track, server: server, placeholder: CoverPlaceholder.song(size: 200).carThumbnail(120))
            } else {
                image = CoverPlaceholder.song(size: 200).carThumbnail(120)
            }
            let item = CPListItem(text: track.label, detailText: CarFormat.joined([track.artist, track.album]), image: image)
            item.isEnabled = false
            item.accessoryType = .none
            if let server, ArtworkLoader.shared.cached(track, on: server, size: 200) == nil {
                setRowCover(item, track, server, size: 200)
            }
            sections.append(section([item], header: NSLocalizedString("Now Playing", comment: "")))
        }
        let upcoming = player.upNextSongs
        guard !upcoming.isEmpty else {
            let text = player.track == nil
                ? NSLocalizedString("Nothing queued", comment: "")
                : NSLocalizedString("End of queue", comment: "")
            sections.append(section([messageRow(text, icon: "list.bullet")],
                                    header: NSLocalizedString("Up Next", comment: "")))
            return sections
        }
        let startPosition = player.index + 1
        let shown = Array(upcoming.prefix(rowLimit))
        var rows = [CPListItem]()
        if let server {
            for (offset, song) in shown.enumerated() {
                rows.append(songRow(song, number: nil, server: server, current: false) { [weak self] in
                    self?.jumpToQueuedSong(song.id, fallback: startPosition + offset)
                })
            }
        } else {
            rows = shown.map { CPListItem(text: $0.label, detailText: $0.artist) }
        }
        let header = String(format: NSLocalizedString("Up Next · %d", comment: ""), upcoming.count)
        sections.append(section(rows, header: header))
        return sections
    }

    private func radioUpNextSections() -> [CPListSection] {
        var sections = [CPListSection]()
        if let track = player.track {
            let station = snapshot.stations.first { $0.id == track.id }
            let image = station.map { StationTile.image(for: $0, size: 200).carThumbnail(120) }
                ?? StationTile.image(title: track.label, seed: track.id, size: 200).carThumbnail(120)
            let detail = (player.radioNowPlaying?.isEmpty == false ? player.radioNowPlaying : NSLocalizedString("LIVE", comment: ""))
            let item = CPListItem(text: track.label, detailText: detail, image: image)
            item.isEnabled = false
            item.accessoryType = .none
            sections.append(section([item], header: NSLocalizedString("Now Playing", comment: "")))
        }
        let full = fullRadioLineup()
        let lineup = player.radioLineup.isEmpty ? full : player.radioLineup
        let following = CarQueue.radioFollowing(stations: lineup, current: player.track?.id)
        guard let server = player.server ?? self.server, !following.isEmpty else {
            sections.append(section([messageRow(NSLocalizedString("No other stations", comment: ""), icon: "antenna.radiowaves.left.and.right")],
                                    header: NSLocalizedString("Following Stations", comment: "")))
            return sections
        }
        let order = lineup.isEmpty ? following : lineup
        let rows = following.prefix(rowLimit).map { stationRow($0, lineup: order, server: server) }
        sections.append(section(Array(rows), header: NSLocalizedString("Following Stations", comment: "")))
        return sections
    }

    func jumpToQueuedSong(_ id: String, fallback: Int) {
        guard !player.radio, player.queue.indices.contains(fallback) || !player.queue.isEmpty else { return }
        var target: Int?
        if player.queue.indices.contains(fallback), player.queue[fallback].id == id {
            target = fallback
        } else if let found = player.queue.indices.first(where: { $0 > player.index && player.queue[$0].id == id }) {
            target = found
        } else if let found = player.queue.firstIndex(where: { $0.id == id }) {
            target = found
        }
        guard let target, target != player.index else { return }
        player.jump(to: target)
        openNowPlaying()
    }
}
