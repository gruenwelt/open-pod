import SwiftUI
import UIKit

extension View {
    func ratingAccessibility(_ stars:Int,current:Int) -> some View {
        let title = stars == 1 ? NSLocalizedString("Rate 1 star",comment:"") :
            String(format:NSLocalizedString("Rate %d stars",comment:""),stars)
        return accessibilityLabel(title)
            .accessibilityValue("\(current) / 5")
            .accessibilityAddTraits(stars == current ? .isSelected : [])
    }
}

struct TrackTools:View {
    @ObservedObject var player:Player
    let s:Server
    let song:Record
    var showsDone = false
    var onRating:(String,Int) -> Void = { _,_ in }
    var onLibraryChange: () -> Void = {}
    @ObservedObject var media = Media.shared
    @ObservedObject var transfers = Transfers.shared
    @ViewState private var playlist:CollectionScope?
    @ViewState var bio:Reply.Bio?
    @ViewState var related = [Record]()
    @AppStorage("lyricsOnCover") private var showFrontLyrics = false
    @State private var karaoke = false
    @ViewState var lyrics:Reply.Lyrics?
    @State private var shareURL:URL?
    @State private var askShare = false
    @ViewState var rating = 0
    @ViewState var coverURL: URL?
    @ViewState var notice = ""
    @ViewState var pending = false
    @Environment(\.dismiss) var dismiss
    var body:some View {
        List {
            Section {
                HStack(spacing:12) {
                    if let coverURL {
                        CachedArtwork(url:coverURL).frame(width:58,height:58).clipShape(RoundedRectangle(cornerRadius:9))
                    }
                    VStack(alignment:.leading,spacing:4) {
                        Text(song.label).font(.headline).lineLimit(2)
                        Text([song.artist,song.album].compactMap{$0}.joined(separator:" · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.listRowSeparator(.hidden)
                NavigationLink("Create Siri Shortcut") { ShortcutHelp(kind:"Song",name:song.label) }
                HStack(spacing:0) {
                    ForEach(1...5,id:\.self) { i in
                        Button {
                            let score = i == rating ? 0 : i
                            perform {
                                _ = try await s.get("setRating",["id":song.id,"rating":String(score)])
                                rating = score
                                if player.track?.id == song.id { player.track?.userRating = score }
                                for n in player.queue.indices where player.queue[n].id == song.id { player.queue[n].userRating = score }
                                player.sessionPlays[song.id]?.userRating = score
                                onRating(song.id,score)
                            }
                        } label:{ Image(systemName:i <= rating ? "star.fill":"star").foregroundStyle(.orange).frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle()) }
                        .buttonStyle(.plain).ratingAccessibility(i,current:rating)
                    }
                }
            }
            Section {
                if let station = player.station {
                    Label(station.title,systemImage:"waveform")
                    Button("Stop adding station songs") { player.stopStation() }
                }
                Button { tune(.song(song)) } label: { Label("Song radio",systemImage:"dot.radiowaves.left.and.right") }
                if song.albumId != nil {
                    Button { tune(.album(song)) } label: { Label("Album radio",systemImage:"square.stack") }
                }
                if song.artistId != nil {
                    Button { tune(.artist(song)) } label: { Label("Artist radio",systemImage:"person.wave.2") }
                }
            } header: { Text("Library radio") } footer: {
                Text("Starts a new queue from this song or artist. Includes other library music when suggestions run out.")
            }
            Section {
                Button("Play next") { player.enqueue(song,on:s,next:true); dismiss() }
                Button("Add to queue") { player.enqueue(song,on:s,next:false); dismiss() }
                if !s.isDemo {
                    if let shareURL { ShareLink(item:shareURL) }
                    else {
                        Button("Create share link") { askShare = true }
                            .alert("Anyone with the link may listen until it expires or you revoke it.",isPresented:$askShare) {
                                Button("Cancel",role:.cancel) {}
                                Button("Create 24-hour link") { perform {
                                    let expires = String(Int(Date().addingTimeInterval(86400).timeIntervalSince1970*1000))
                                    shareURL = try await s.get("createShare",["id":song.id,"expires":expires]).shares?.share?.first?.link
                                    if shareURL == nil { notice = "No link returned." }
                                } }
                            }
                    }
                }
                if !s.isDemo && !Options.enabled("localPlayback") { NavigationLink("Track details & discovery") { TrackDiscovery(server:s,player:player,song:song) } }
                Button { playlist = .song(song) } label: { Label("Add to playlist",systemImage:"text.badge.plus") }
                if s.isDemo { Label("Demo",systemImage:"music.note") } else if media.saved(s,song) {
                    Label("Downloaded",systemImage:"checkmark.circle")
                } else if let job = transfer, job.failure == nil {
                    HStack(spacing:10) {
                        ProgressView(value:job.fraction)
                        Text(job.fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? NSLocalizedString("Starting…",comment:""))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(minWidth:58,alignment:.trailing)
                    }.accessibilityElement(children:.combine).accessibilityLabel("Downloading original")
                    Button("Cancel download") { transfers.discard(job) }
                } else {
                    Button { perform { try Transfers.shared.enqueue(s,song) } } label: {
                        Label(transfer?.failure == nil ? "Download original":"Retry download",systemImage:"arrow.down.circle")
                    }
                    if let failure = transfer?.failure {
                        Text(failure).font(.caption).foregroundStyle(.red)
                    }
                }
                if let id=song.albumId { collectionMenu(.album(id:id,name:song.album ?? "Album"),"square.stack") }
                if let id=song.artistId { collectionMenu(.artist(id:id,name:song.artist ?? "Artist"),"music.mic") }
            }
            Section {
                if player.track?.id == song.id, !player.radio {
                    Toggle("Lyrics on front screen",isOn:$showFrontLyrics)
                }
                Button { karaoke = true } label: { Label("Karaoke",systemImage:"music.mic") }
                Button("Lyrics") { perform {
                    let result = try await s.get("getLyricsBySongId",["id":song.id])
                    lyrics = result.lyricsList?.preferred
                    if lyrics?.line?.isEmpty != false { notice = "No lyrics available." }
                } }
                if let lyrics,let lines = lyrics.line {
                    NavigationLink("Show lyrics") { LyricsView(player:player,song:song,lines:lines,offset:lyrics.offset ?? 0) }
                }
                Button("Artist biography & similar artists") { perform {
                    guard let id = song.artistId else { notice = "No artist ID."; return }
                    bio = try await s.get("getArtistInfo2",["id":id]).artistInfo2
                    if bio?.biography == nil && bio?.similarArtist?.isEmpty != false { notice = "No artist details available." }
                } }
                if let bio {
                    if let image = bio.largeImageUrl,let url = URL(string:image),url.scheme == "https" {
                        CachedArtwork(url:url).frame(height:140)
                    }
                    if let text = bio.biography { Text(text.replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)) }
                    ForEach(bio.similarArtist ?? []) { artist in
                        Button(artist.label) { perform {
                            related = try await s.get("search3",["query":artist.label,"songCount":"30"]).searchResult3?.song ?? []
                            if related.isEmpty { notice = "No matching tracks." }
                        } }
                    }
                }
                Button("Related songs") { perform {
                    guard let id = song.artistId else { notice = "No artist ID."; return }
                    related = try await s.get("getSimilarSongs2",["id":id]).similarSongs2?.song ?? []
                    if related.isEmpty { notice = "No suggestions available." }
                } }
                ForEach(related.indices,id:\.self) { i in
                    Button(related[i].label) { player.start(related,i,s); dismiss() }
                }
            }
        }.navigationTitle("Track tools").navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented:$karaoke) { KaraokeRoom(player:player,server:s,initial:song) }
            .sheet(item:$playlist) { scope in AddToPlaylistView(server:s,collection:scope) { _,_ in onLibraryChange() } }
            .toolbar {
                if showsDone { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
            }
            .keepNavigationBarVisible()
            .onAppear {
                rating = player.sessionPlays[song.id]?.userRating ?? song.userRating ?? 0
                if coverURL == nil, let cover = song.coverArt { coverURL = s.url("getCoverArt",["id":cover,"size":"300"]) }
            }
            .disabled(pending).overlay { if pending { ProgressView() } }
            .alert("Open Pod",isPresented:Binding(get:{!notice.isEmpty},set:{ if !$0 { notice = "" } })) { Button("OK") {} } message:{Text(NSLocalizedString(notice,comment:""))}
    }
    private var transfer: Transfers.Job? { transfers.job(for:s,song) }
    private func tune(_ seed:MixSeed) {
        perform {
            let tracks = try await s.mix(seed,history:[song.id])
            guard !Options.enabled("localPlayback"), Vault.read()?.scope == s.scope else { return }
            player.repeatOne = false
            player.repeatQueue = false
            player.setShuffle(false)
            player.start([song]+tracks,0,s,mix:seed)
            dismiss()
        }
    }
    private func collectionMenu(_ scope:CollectionScope,_ icon:String) -> some View {
        Menu {
            Button(NSLocalizedString(scope.playlistActionName,comment:"")) { playlist = scope }
            if !s.isDemo { Button(NSLocalizedString(scope.actionName,comment:"")) { perform { _ = try await media.download(s,scope) } } }
        } label: { Label(scope.name,systemImage:icon).lineLimit(1) }
    }
    func perform(_ job:@escaping () async throws -> Void) {
        pending = true
        Task { defer { pending = false }; do { try await job() } catch { notice = error.localizedDescription } }
    }
}

final class ArtworkCache {
    static let shared = ArtworkCache()
    private let images = NSCache<NSURL,UIImage>()
    func image(for url:URL) -> UIImage? { images.object(forKey:url as NSURL) }
    func store(_ image:UIImage,for url:URL) { images.setObject(image,forKey:url as NSURL) }
}

/// Loads artwork once per stable URL and keeps it across view updates to avoid flicker.
struct CachedArtwork: View {
    let url: URL?
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image {
                Image(uiImage:image).resizable().scaledToFit()
            } else {
                Color.clear
            }
        }
        .task(id:url) {
            guard let url else { image = nil; return }
            if let cached = ArtworkCache.shared.image(for:url) { image = cached; return }
            guard let (data,_) = try? await URLSession.shared.data(from:url),
                  let loaded = UIImage(data:data), !Task.isCancelled else { return }
            ArtworkCache.shared.store(loaded,for:url)
            image = loaded
        }
    }
}

struct LyricsView:View {
    @ObservedObject var player:Player
    let song:Record
    let lines:[Reply.Line]
    let offset:Double
    @AppStorage("lyricsSize") var size = 22.0
    @State private var follow = true
    @State private var adjusting = false
    @State private var correction = 0.0
    var body:some View {
        let active = player.track?.id == song.id ? Reply.Lyrics.active(lines,seconds:player.seconds,offset:offset+correction) : nil
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing:16) {
                    ForEach(lines.indices,id:\.self) { i in
                        Text(lines[i].value).font(.system(size:size)).bold(i == active).multilineTextAlignment(.center).frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                            .foregroundStyle(active == nil || active == i ? Color.primary : Color.secondary)
                            .id(i).onTapGesture {
                                if player.track?.id == song.id,let t = lines[i].start { player.seek((t-offset-correction)/1000) }
                            }
                    }
                }.padding()
            }.onChange(of:active,initial:true) { _,i in
                if follow,let i { withAnimation(.easeOut(duration:0.25)) { reader.scrollTo(i,anchor:.center) } }
            }
            .onChange(of:follow) { _,on in if on,let active { reader.scrollTo(active,anchor:.center) } }
            .safeAreaInset(edge:.bottom) {
                HStack {
                    if lines.contains(where:{ $0.start != nil }) {
                        Toggle("Follow",isOn:$follow).fixedSize()
                        Spacer()
                    }
                    Button { adjusting = true } label: { Label("Lyrics settings",systemImage:"textformat.size").frame(minHeight:44) }
                    .sheet(isPresented:$adjusting) {
                        VStack(spacing:18) {
                        Stepper("Text size: \(Int(size))",value:$size,in:16...40,step:2)
                        if lines.contains(where:{ $0.start != nil }) {
                            Stepper("Timing: \(Int(correction)) ms",value:$correction,in:-5000...5000,step:250)
                            Button("Reset timing") { correction = 0 }
                        }
                        Button("Done") { adjusting = false }.buttonStyle(.borderedProminent)
                        }.padding().presentationDetents([.medium,.large])
                    }
                }.padding(.horizontal).background(.regularMaterial)
            }
        }.navigationTitle(song.label).keepNavigationBarVisible()
    }
}

struct PlaylistEditor:View {
    let server:Server
    let list:Record
    let changed:()->Void
    @Environment(\.dismiss) var dismiss
    @ViewState var songs = [Record]()
    @ViewState var original = [String]()
    @ViewState var name = ""
    @ViewState var ready = false
    @ViewState var deleting = false
    @ViewState var notice = ""
    var body:some View {
        List {
            TextField("Playlist name",text:$name)
            if ready && songs.isEmpty {
                Section {
                    PlaylistHint()
                }
            } else {
                Section("Drag to reorder or remove songs") {
                    ForEach(songs.indices,id:\.self) { i in Text(songs[i].label) }
                        .onMove { songs.move(fromOffsets:$0,toOffset:$1) }
                        .onDelete { songs.remove(atOffsets:$0) }
                }
            }
            Button("Save changes") { save(false) }.disabled(!ready || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Button("Delete playlist",role:.destructive) { deleting = true }.disabled(!ready)
                .confirmationDialog("Delete this playlist from Navidrome?",isPresented:$deleting,titleVisibility:.visible) {
                    Button("Delete playlist",role:.destructive) { save(true) }
                }
        }.environment(\.editMode,.constant(.active)).navigationTitle(list.label).keepNavigationBarVisible()
            .task {
                name = list.label
                do { songs = try await server.get("getPlaylist",["id":list.id]).playlist?.entry ?? []; original = songs.map(\.id); ready = true }
                catch { notice = error.localizedDescription }
            }.alert("Playlist",isPresented:Binding(get:{!notice.isEmpty},set:{if !$0 {notice = ""}})) {Button("OK") {}} message:{Text(NSLocalizedString(notice,comment:""))}
    }
    func save(_ delete:Bool) {
        ready = false
        Task {
            do {
                guard list.readonly != true else { throw ConnectionIssue("This playlist is read-only.") }
                if delete { _ = try await server.get("deletePlaylist",["id":list.id]) }
                else {
                    if songs.map(\.id) != original {
                        let current = try await server.get("getPlaylist",["id":list.id]).playlist?.entry ?? []
                        guard current.map(\.id) == original else { throw ConnectionIssue("Playlist changed elsewhere. Reopen it before saving.") }
                        if songs.isEmpty {
                            try await server.post("updatePlaylist",["playlistId":list.id],"songIndexToRemove",original.indices.reversed().map(String.init))
                        } else { try await server.post("createPlaylist",["playlistId":list.id],"songId",songs.map(\.id)) }
                        original = songs.map(\.id)
                    }
                    if name != list.label { _ = try await server.get("updatePlaylist",["playlistId":list.id,"name":name]) }
                }
                changed(); dismiss()
            } catch { ready = true; notice = error.localizedDescription }
        }
    }
}

/// A hold and a tap must never fire for the same touch.
struct TrackPress<Content:View>:View {
    let action: () -> Void
    let hold: () -> Void
    @ViewBuilder let label: () -> Content
    var body: some View {
        label().contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration:0.45).exclusively(before:TapGesture()).onEnded { result in
                switch result {
                case .first: hold()
                case .second: action()
                }
            })
            .accessibilityElement(children:.combine).accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
            .accessibilityAction(named:Text("Track tools")) { hold() }
    }
}
