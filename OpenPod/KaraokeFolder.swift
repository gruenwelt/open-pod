import AVFoundation
import CryptoKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// The user grants access on each device. The bookmark never leaves that device.
actor KaraokeFolder {
  static let shared = KaraokeFolder()
  struct Options: Codable, Equatable {
    var bookmark: Data
    var name: String
    var audio = true
    var lyrics = false
    var timing = false
    var any: Bool { audio || lyrics || timing }
  }
  private struct Shift: Codable {
    let milliseconds: Double
    let date: Date
  }
  private struct SharedAudio: Codable {
    let pack: KaraokeFiles.Pack
    let musicBytes, voiceBytes: Int
  }
  private struct Words: Codable {
    let id: String
    let date: Date
    let lyrics: Reply.Lyrics
    var generated: Bool?
  }
  // Corrections have their own durable storage. A server refresh only updates the original.
  private struct Correction: Codable {
    let song: Record
    let words: Words
  }
  static func correctionRoot(_ server: Server) -> URL {
    URL.applicationSupportDirectory.appendingPathComponent("KaraokeTiming/" + server.scope)
  }
  private func correction(_ song: Record, _ server: Server) -> Words? {
    let key = KaraokeAI.key(song)
    let url = Self.correctionRoot(server).appendingPathComponent(key)
    guard let stored = try? read(Correction.self, url), stored.words.id == key else { return nil }
    return stored.words
  }
  private func store(_ words: Words, _ song: Record, _ server: Server) throws {
    let root = Self.correctionRoot(server)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    try JSONEncoder().encode(Correction(song: song, words: words)).write(
      to: root.appendingPathComponent(words.id), options: .atomic)
    // An offset chosen for the previous timestamps must not move the new cues.
    UserDefaults.standard.set(words.date, forKey: Self.shiftKey(song, server) + ".alignedAt")
  }
  enum TimingSave { case local, synced, pending }
  func accept(_ lyrics: Reply.Lyrics, song: Record, server: Server) throws -> TimingSave {
    try Task.checkCancellation()
    guard !server.isDemo, KaraokeFiles.Availability(lyrics) != .missing else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let words = Words(id: KaraokeAI.key(song), date: Date(), lyrics: lyrics, generated: true)
    let prior =
      correction(song, server)?.lyrics
      ?? (try? read(Reply.Lyrics.self, KaraokeFiles.lyricURL(song, server)))
    if let prior {
      try fm.createDirectory(at: Self.undoRoot(server), withIntermediateDirectories: true)
      try JSONEncoder().encode(prior).write(
        to: Self.undoRoot(server).appendingPathComponent(words.id), options: .atomic)
    }
    try store(words, song, server)
    guard let config = Self.options(server), config.lyrics else { return .local }
    do {
      try access(server, config: config, write: true) { root in
        guard let dir = try songFolder(root, song, server, create: true) else {
          throw CocoaError(.fileWriteUnknown)
        }
        _ = try mergeWords(song, server, dir)
      }
      return .synced
    } catch {
      report(error, server)
      return .pending
    }
  }
  private let fm = FileManager.default
  private static func preference(_ server: Server) -> String { "karaoke.save.v1." + server.scope }
  static func options(_ server: Server) -> Options? {
    guard let data = UserDefaults.standard.data(forKey: preference(server)) else { return nil }
    return try? JSONDecoder().decode(Options.self, from: data)
  }
  static func set(_ options: Options?, for server: Server) {
    UserDefaults.standard.set(
      options.flatMap { try? JSONEncoder().encode($0) }, forKey: preference(server))
  }
  static func failureKey(_ server: Server) -> String { "karaoke.save.failed." + server.scope }
  private static func component(_ label: String, fallback: String) -> String {
    let cleaned = label.components(
      separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
    ).joined(separator: "-")
      .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
    let name = String(cleaned.precomposedStringWithCanonicalMapping.unicodeScalars.prefix(44))
    return name.isEmpty ? fallback : name
  }
  static func albumName(_ song: Record, _ server: Server) -> String {
    let title = component(song.album ?? "", fallback: "Unknown Album")
    // Album artists can vary on compilations. Use the library album ID across all tracks.
    let identity = server.scope + "\n" + (song.albumId ?? song.album ?? "")
    let suffix = SHA256.hash(data: Data(identity.utf8)).prefix(6).map { String(format: "%02x", $0) }
      .joined()
    return title + " - " + suffix
  }
  static func itemName(_ song: Record) -> String {
    component(song.label, fallback: "Track") + " - " + KaraokeAI.key(song).prefix(12)
  }
  private func songFolder(_ root: URL, _ song: Record, _ server: Server, create: Bool) throws
    -> URL?
  {
    let album = root.appendingPathComponent(Self.albumName(song, server))
    if !create && !fm.fileExists(atPath: album.path) { return nil }
    try directory(album, create: create)
    let dir = album.appendingPathComponent(Self.itemName(song))
    if !create && !fm.fileExists(atPath: dir.path) { return nil }
    try directory(dir, create: create)
    return dir
  }

  private func coordinate<T>(_ folder: URL, write: Bool, _ body: (URL) throws -> T) throws -> T {
    let manager = NSFileCoordinator()
    var error: NSError?
    var outcome: Result<T, Error>?
    if write {
      manager.coordinate(writingItemAt: folder, options: .forMerging, error: &error) { url in
        outcome = Result { try body(url) }
      }
    } else {
      manager.coordinate(readingItemAt: folder, options: .withoutChanges, error: &error) { url in
        outcome = Result { try body(url) }
      }
    }
    if let error { throw error }
    guard let outcome else { throw CocoaError(.fileReadUnknown) }
    return try outcome.get()
  }
  private func directory(_ url: URL, create: Bool) throws {
    if create && !fm.fileExists(atPath: url.path) {
      try fm.createDirectory(at: url, withIntermediateDirectories: false)
    }
    let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard info.isDirectory == true, info.isSymbolicLink != true else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
  func connect(_ folder: URL, server: Server, choices: Options? = nil) throws -> Options {
    let access = folder.startAccessingSecurityScopedResource()
    defer { if access { folder.stopAccessingSecurityScopedResource() } }
    let bookmark = try folder.bookmarkData(
      options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    try coordinate(folder, write: true) { root in
      try directory(root, create: false)
      let probe = root.appendingPathComponent(UUID().uuidString + ".tmp")
      try Data([1]).write(to: probe, options: .withoutOverwriting)
      try fm.removeItem(at: probe)
    }
    var config =
      choices ?? Self.options(server) ?? Options(bookmark: bookmark, name: folder.lastPathComponent)
    config.bookmark = bookmark
    config.name = folder.lastPathComponent
    Self.set(config, for: server)
    UserDefaults.standard.removeObject(forKey: Self.failureKey(server))
    return config
  }
  private func access<T>(_ server: Server, config: Options, write: Bool, _ body: (URL) throws -> T)
    throws -> T
  {
    try Task.checkCancellation()
    guard Self.options(server) == config else { throw CancellationError() }
    var stale = false
    let folder = try URL(
      resolvingBookmarkData: config.bookmark, options: [], relativeTo: nil,
      bookmarkDataIsStale: &stale)
    let scoped = folder.startAccessingSecurityScopedResource()
    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
    guard !stale else { throw CocoaError(.fileReadNoPermission) }
    try directory(folder, create: false)
    return try coordinate(folder, write: write) { url in
      try Task.checkCancellation()
      guard Self.options(server) == config else { throw CancellationError() }
      return try body(url)
    }
  }
  private func fileSize(_ url: URL, limit: Int) throws -> Int {
    let v = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
    guard v.isSymbolicLink != true, v.isRegularFile == true, let size = v.fileSize, size > 0,
      size <= limit
    else { throw CocoaError(.fileReadCorruptFile) }
    return size
  }
  private func read<T: Decodable>(_ type: T.Type, _ file: URL) throws -> T {
    _ = try fileSize(file, limit: 8_000_000)
    return try JSONDecoder().decode(type, from: Data(contentsOf: file))
  }
  private func report(_ error: Error, _ server: Server) {
    if !(error is CancellationError) {
      UserDefaults.standard.set(true, forKey: Self.failureKey(server))
    }
  }

  // Only the two generated stems and their pitch guide are portable. Rebuild the
  // local entry with the receiving phone's own Record, never an imported path.
  private func audio(_ folder: URL, _ song: Record) throws -> SharedAudio {
    try directory(folder, create: false)
    let info = try read(SharedAudio.self, folder.appendingPathComponent("Guide.json"))
    guard info.pack.id == KaraokeAI.key(song), info.pack.matches(song), info.pack.duration <= 601,
      try fileSize(folder.appendingPathComponent("Backing.m4a"), limit: 64_000_000)
        == info.musicBytes,
      try fileSize(folder.appendingPathComponent("Vocals.m4a"), limit: 64_000_000)
        == info.voiceBytes
    else { throw CocoaError(.fileReadCorruptFile) }
    return info
  }
  private func exportAudio(_ song: Record, _ server: Server, _ dir: URL) throws {
    guard let (pack, local) = KaraokeAI.cached(song, server: server) else { return }
    let target = dir.appendingPathComponent("Audio")
    if fm.fileExists(atPath: target.path) {
      _ = try audio(target, song)
      return
    }
    let tmp = dir.appendingPathComponent(UUID().uuidString + ".partial")
    try directory(tmp, create: true)
    defer { try? fm.removeItem(at: tmp) }
    let backing = tmp.appendingPathComponent("Backing.m4a")
    let voice = tmp.appendingPathComponent("Vocals.m4a")
    try fm.copyItem(at: local.appendingPathComponent("music.m4a"), to: backing)
    try fm.copyItem(at: local.appendingPathComponent("voice.m4a"), to: voice)
    let guide = try SharedAudio(
      pack: pack, musicBytes: fileSize(backing, limit: 64_000_000),
      voiceBytes: fileSize(voice, limit: 64_000_000))
    try JSONEncoder().encode(guide).write(to: tmp.appendingPathComponent("Guide.json"))
    try Task.checkCancellation()
    try fm.moveItem(at: tmp, to: target)
  }

  func restore(_ song: Record, server: Server) -> (KaraokeFiles.Pack, URL)? {
    guard let config = Self.options(server), config.audio else { return nil }
    do {
      return try access(server, config: config, write: false) { root in
        guard let dir = try songFolder(root, song, server, create: false) else { return nil }
        let source = dir.appendingPathComponent("Audio")
        guard fm.fileExists(atPath: source.path) else { return nil }
        let meta = try audio(source, song)
        let cache = KaraokeAI.root(server)
        let tmp = cache.appendingPathComponent("." + UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        for (external, local) in [("Backing", "music"), ("Vocals", "voice")] {
          try Task.checkCancellation()
          let file = tmp.appendingPathComponent(local + ".m4a")
          try fm.copyItem(at: source.appendingPathComponent(external + ".m4a"), to: file)
          let audio = try AVAudioFile(forReading: file)
          guard
            abs(Double(audio.length) / audio.processingFormat.sampleRate - meta.pack.duration) < 0.2
          else { throw CocoaError(.fileReadCorruptFile) }
        }
        try Task.checkCancellation()
        return try KaraokeAI.install(song, server: server, pack: meta.pack, stems: tmp)
      }
    } catch {
      report(error, server)
      return nil
    }
  }
  func available(_ songs: [Record], server: Server) -> Set<String> {
    guard let config = Self.options(server), config.audio else { return [] }
    do {
      return try access(server, config: config, write: false) { root in
        let names = Set(try fm.contentsOfDirectory(atPath: root.path))
        var ready = Set<String>()
        for song in songs where names.contains(Self.albumName(song, server)) {
          try Task.checkCancellation()
          guard let dir = try? songFolder(root, song, server, create: false) else { continue }
          let files = dir.appendingPathComponent("Audio")
          guard (try? directory(files, create: false)) != nil else { continue }
          let list = Set((try? fm.contentsOfDirectory(atPath: files.path)) ?? [])
          if list.isSuperset(of: ["Guide.json", "Backing.m4a", "Vocals.m4a"]) {
            ready.insert(song.id)
          }
        }
        return ready
      }
    } catch {
      report(error, server)
      return []
    }
  }

  func lyricStatuses(_ songs: [Record], server: Server) -> [String: KaraokeFiles.Availability] {
    var localStatuses = [String: KaraokeFiles.Availability]()
    if let files = try? fm.contentsOfDirectory(atPath: Self.correctionRoot(server).path) {
      let keys = Set(files)
      for song in songs where keys.contains(KaraokeAI.key(song)) {
        if let current = correction(song, server) { localStatuses[song.id] = .init(current.lyrics) }
      }
    }
    guard let config = Self.options(server), config.lyrics else { return localStatuses }
    do {
      return try access(server, config: config, write: false) { root in
        let names = Set(try fm.contentsOfDirectory(atPath: root.path))
        var statuses = localStatuses
        for song in songs where names.contains(Self.albumName(song, server)) {
          try Task.checkCancellation()
          guard let dir = try? songFolder(root, song, server, create: false),
            let shared = try? read(Words.self, dir.appendingPathComponent("Lyrics.json")),
            shared.id == KaraokeAI.key(song)
          else { continue }
          if statuses[song.id] == nil {
            statuses[song.id] = KaraokeFiles.Availability(shared.lyrics)
          }
        }
        return statuses
      }
    } catch {
      report(error, server)
      return localStatuses
    }
  }

  private static func shiftKey(_ song: Record, _ server: Server) -> String {
    "karaoke.shift." + server.scope + "." + KaraokeAI.key(song)
  }
  private static func shift(_ song: Record, _ server: Server) -> Shift? {
    guard let data = UserDefaults.standard.data(forKey: shiftKey(song, server)) else { return nil }
    return try? JSONDecoder().decode(Shift.self, from: data)
  }
  static func adjustment(_ song: Record, _ server: Server) -> Double {
    guard let value = shift(song, server) else { return 0 }
    if let date = UserDefaults.standard.object(forKey: shiftKey(song, server) + ".alignedAt")
      as? Date,
      value.date <= date
    {
      return 0
    }
    return value.milliseconds
  }
  static func storeAdjustment(_ ms: Double, _ song: Record, _ server: Server) {
    guard ms.isFinite, abs(ms) <= 5000 else { return }
    let value = Shift(milliseconds: ms, date: Date())
    UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: shiftKey(song, server))
  }
  private func local(_ server: Server) -> URL {
    URL.cachesDirectory.appendingPathComponent("Karaoke/" + server.scope + "/Opened")
  }
  private func remember(_ song: Record, _ server: Server) {
    let folder = local(server)
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try? JSONEncoder().encode(song).write(
      to: folder.appendingPathComponent(KaraokeAI.key(song)), options: .atomic)
  }
  private func mergeShift(_ song: Record, _ server: Server, _ dir: URL) throws {
    let url = dir.appendingPathComponent("Timing.json")
    let current = Self.shift(song, server)
    if fm.fileExists(atPath: url.path) {
      let other = try read(Shift.self, url)
      guard abs(other.milliseconds) <= 5000, other.date.timeIntervalSinceNow < 86400 else {
        throw CocoaError(.fileReadCorruptFile)
      }
      if other.date >= (current?.date ?? .distantPast) {
        UserDefaults.standard.set(
          try JSONEncoder().encode(other), forKey: Self.shiftKey(song, server))
        return
      }
    }
    if let current { try JSONEncoder().encode(current).write(to: url, options: .atomic) }
  }
  private func mergeWords(_ song: Record, _ server: Server, _ dir: URL) throws -> Reply.Lyrics? {
    let external = dir.appendingPathComponent("Lyrics.json")
    let cache = KaraokeFiles.lyricURL(song, server)
    let local = try? read(Reply.Lyrics.self, cache)
    let stamp =
      (try? cache.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
      ?? .distantPast
    let key = KaraokeAI.key(song)
    let edited = correction(song, server)
    if fm.fileExists(atPath: external.path) {
      let saved = try read(Words.self, external)
      guard saved.id == key, KaraokeFiles.Availability(saved.lyrics) != .missing else {
        throw CocoaError(.fileReadCorruptFile)
      }
      if saved.generated == true {
        guard saved.date.timeIntervalSinceNow < 86400,
          KaraokeFiles.Availability(saved.lyrics) != .missing
        else { throw CocoaError(.fileReadCorruptFile) }
        if edited == nil || saved.date > (edited?.date ?? .distantPast) {
          try store(saved, song, server)
          return saved.lyrics
        }
        if edited?.date == saved.date { return edited?.lyrics }
      }
      if let edited {
        try JSONEncoder().encode(edited).write(to: external, options: .atomic)
        return edited.lyrics
      }
      if local == nil
        || (KaraokeFiles.Availability(local) == .plain
          && KaraokeFiles.Availability(saved.lyrics).timedLyrics)
      {
        try fm.createDirectory(
          at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved.lyrics).write(to: cache, options: .atomic)
        return saved.lyrics
      }
      if saved.date >= stamp { return local }
      if try JSONEncoder.sorted.encode(saved.lyrics) == JSONEncoder.sorted.encode(local) {
        return local
      }
    }
    if let edited {
      try JSONEncoder().encode(edited).write(to: external, options: .atomic)
      return edited.lyrics
    }
    if let local, KaraokeFiles.Availability(local) != .missing {
      try JSONEncoder().encode(Words(id: key, date: stamp, lyrics: local)).write(
        to: external, options: .atomic)
    }
    return local
  }

  private func exchange(_ song: Record, _ server: Server, _ config: Options, includeAudio: Bool)
    throws -> Reply.Lyrics?
  {
    let hasAudio = includeAudio && config.audio && KaraokeAI.cached(song, server: server) != nil
    guard hasAudio || config.lyrics || config.timing else { return nil }
    return try access(server, config: config, write: true) { root in
      let create =
        hasAudio
        || (config.lyrics
          && (try? fileSize(KaraokeFiles.lyricURL(song, server), limit: 8_000_000)) != nil)
        || (config.lyrics && correction(song, server) != nil)
        || (config.timing && Self.shift(song, server) != nil)
      guard let dir = try songFolder(root, song, server, create: create) else { return nil }
      if hasAudio { try exportAudio(song, server, dir) }
      if config.timing { try mergeShift(song, server, dir) }
      return config.lyrics ? try mergeWords(song, server, dir) : nil
    }
  }
  func opened(_ song: Record, server: Server) -> Reply.Lyrics? {
    guard !server.isDemo else { return nil }
    remember(song, server)
    let fallback = correction(song, server)?.lyrics
    guard let config = Self.options(server) else { return fallback }
    do { return try exchange(song, server, config, includeAudio: false) ?? fallback } catch {
      report(error, server)
      return fallback
    }
  }
  func saveAudio(_ song: Record, server: Server) {
    guard let config = Self.options(server), config.audio else { return }
    do {
      try access(server, config: config, write: true) { root in
        guard let dir = try songFolder(root, song, server, create: true) else { return }
        try exportAudio(song, server, dir)
      }
    } catch { report(error, server) }
  }
  func sync(_ server: Server) async throws {
    guard let config = Self.options(server), config.any else { return }
    var songs = await KaraokeAI.records(server)
    if config.lyrics,
      let corrections = try? fm.contentsOfDirectory(
        at: Self.correctionRoot(server), includingPropertiesForKeys: nil)
    {
      songs += corrections.compactMap { try? read(Correction.self, $0).song }
    }
    let files =
      (try? fm.contentsOfDirectory(at: local(server), includingPropertiesForKeys: nil)) ?? []
    songs += files.compactMap { try? read(Record.self, $0) }
    var seen = Set<String>()
    var failed = false
    for song in songs where seen.insert(KaraokeAI.key(song)).inserted {
      try Task.checkCancellation()
      do { _ = try exchange(song, server, config, includeAudio: true) } catch is CancellationError {
        throw CancellationError()
      } catch { failed = true }
    }
    if failed { throw CocoaError(.fileWriteUnknown) }
    try access(server, config: config, write: false) { _ in }
    UserDefaults.standard.removeObject(forKey: Self.failureKey(server))
  }
}

extension JSONEncoder {
  fileprivate static var sorted: JSONEncoder {
    let value = JSONEncoder()
    value.outputFormatting = .sortedKeys
    return value
  }
}

struct KaraokeFolderLink: View {
  let server: Server
  @AppStorage private var failed: Bool
  init(server: Server) {
    self.server = server
    _failed = AppStorage(wrappedValue: false, KaraokeFolder.failureKey(server))
  }
  var body: some View {
    Section {
      NavigationLink {
        KaraokeFolderSettings(server: server)
      } label: {
        Label("Save folder & sync", systemImage: "folder.badge.gearshape")
      }.accessibilityIdentifier("KaraokeSaveFolder")
    } footer: {
      if failed {
        Text("Check folder access and retry. Local copies are still available.").foregroundStyle(
          .orange)
      }
    }
  }
}

private struct KaraokeFolderSettings: View {
  let server: Server
  @State private var config: KaraokeFolder.Options?
  @State private var draft = KaraokeFolder.Options(bookmark: Data(), name: "")
  @State private var choosing = false
  @State private var busy = false
  @State private var done = false
  @State private var readOnly = false
  @AppStorage private var failed: Bool
  init(server: Server) {
    self.server = server
    _config = State(initialValue: KaraokeFolder.options(server))
    _failed = AppStorage(wrappedValue: false, KaraokeFolder.failureKey(server))
  }
  private func setting(_ path: WritableKeyPath<KaraokeFolder.Options, Bool>) -> Binding<Bool> {
    Binding(
      get: { (config ?? draft)[keyPath: path] },
      set: { value in
        guard var next = config else {
          draft[keyPath: path] = value
          return
        }
        next[keyPath: path] = value
        config = next
        done = false
        KaraokeFolder.set(next, for: server)
      })
  }
  var body: some View {
    List {
      Section {
        if let config {
          Label(config.name, systemImage: "folder.fill").lineLimit(2)
        } else {
          Label("On this iPhone", systemImage: "iphone")
        }
        Button {
          choosing = true
        } label: {
          Label("Choose save folder", systemImage: "folder.badge.plus")
        }.accessibilityIdentifier("PickKaraokeFolder")
      } footer: {
        VStack(alignment: .leading, spacing: 5) {
          Text("Album and song folders are created automatically.")
          Text(
            "Files stay local until you choose a folder. For sharing, select the same iCloud Drive or network folder on both phones, outside your music library."
          )
        }
      }
      Section {
        Toggle("Backing tracks & vocals", isOn: setting(\.audio))
        Toggle("Lyrics & timestamps", isOn: setting(\.lyrics))
        Toggle("Timing adjustments", isOn: setting(\.timing))
      } header: {
        Text("What to sync")
      } footer: {
        Text(
          "Audio includes the pitch guide. Lyrics are saved for songs you open in Karaoke. Timing changes are personal and leave Navidrome unchanged."
        )
      }
      if let config {
        Section {
          Button {
            busy = true
            done = false
            Task {
              defer { busy = false }
              do {
                try await KaraokeFolder.shared.sync(server)
                done = true
              } catch { failed = true }
            }
          } label: {
            Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
          }
          .disabled(!config.any)
          if done && !failed { Label("Folder updated", systemImage: "checkmark.circle") }
          Button("Disconnect folder", role: .destructive) {
            KaraokeFolder.set(nil, for: server)
            draft = config
            draft.bookmark = Data()
            draft.name = ""
            self.config = nil
            done = false
            failed = false
          }
        } footer: {
          Text(
            "Sync now includes existing local karaoke files. Other devices load shared tracks when played. Disconnecting leaves saved files in place."
          )
        }
      }
      if busy { ProgressView() }
      if failed && readOnly {
        Text("This folder is read-only in Files. Choose a writable folder.").foregroundStyle(.orange)
      } else if failed {
        Text("Check folder access and retry. Local copies are still available.").foregroundStyle(
          .orange)
      }
    }
    .disabled(busy)
    .navigationTitle("Save folder & sync")
    .keepNavigationBarVisible()
    .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
      do {
        let folder = try result.get()
        busy = true
        done = false
        Task {
          defer { busy = false }
          do {
            config = try await KaraokeFolder.shared.connect(
              folder, server: server, choices: config ?? draft)
            readOnly = false
          } catch {
            readOnly = (error as? CocoaError)?.code == .fileWriteVolumeReadOnly
            failed = true
          }
        }
      } catch { if (error as? CocoaError)?.code != .userCancelled { failed = true } }
    }
  }
}
extension KaraokeFolder {
  static func undoRoot(_ server: Server) -> URL {
    correctionRoot(server).appendingPathComponent("Previous")
  }
  func previous(_ song: Record, _ server: Server) -> Reply.Lyrics? {
    try? read(Reply.Lyrics.self, Self.undoRoot(server).appendingPathComponent(KaraokeAI.key(song)))
  }

  struct LocalItem: Identifiable {
    let song: Record
    let audio: Bool
    let bytes: Int64
    var id: String { (audio ? "track." : "words.") + KaraokeAI.key(song) }
  }
  static func size(_ root: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    guard let info = try? root.resourceValues(forKeys: keys), info.isSymbolicLink != true else {
      return 0
    }
    if info.isRegularFile == true { return Int64(info.fileSize ?? 0) }
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: Array(keys))) ?? []
    return files.reduce(0) { $0 + size($1) }
  }
  func inventory(_ server: Server) async -> [LocalItem] {
    var items = await KaraokeAI.records(server).map { song in
      LocalItem(
        song: song, audio: true,
        bytes: Self.size(KaraokeAI.root(server).appendingPathComponent(KaraokeAI.key(song))))
    }
    for file
      in (try? fm.contentsOfDirectory(
        at: Self.correctionRoot(server), includingPropertiesForKeys: nil)) ?? []
    {
      guard file.lastPathComponent != "Previous", let value = try? read(Correction.self, file),
        KaraokeAI.key(value.song) == file.lastPathComponent
      else { continue }
      items.append(
        LocalItem(
          song: value.song, audio: false,
          bytes: Self.size(file)
            + Self.size(Self.undoRoot(server).appendingPathComponent(file.lastPathComponent))))
    }
    return items.sorted { $0.bytes > $1.bytes }
  }
  func discard(_ item: LocalItem, server: Server) throws {
    let key = KaraokeAI.key(item.song)
    guard !server.isDemo, !key.isEmpty else { throw CocoaError(.fileWriteUnknown) }
    if item.audio {
      guard let (_, url) = KaraokeAI.cached(item.song, server: server) else { return }
      try fm.removeItem(at: url)
    } else {
      try fm.removeItem(at: Self.correctionRoot(server).appendingPathComponent(key))
      let undo = Self.undoRoot(server).appendingPathComponent(key)
      if fm.fileExists(atPath: undo.path) { try fm.removeItem(at: undo) }
      UserDefaults.standard.removeObject(forKey: Self.shiftKey(item.song, server) + ".alignedAt")
    }
  }
}

struct KaraokeStorage: View {
  let server: Server
  @State private var items = [KaraokeFolder.LocalItem]()
  @State private var sizes = [KaraokeModelAsset: Int64]()
  @State private var target: KaraokeFolder.LocalItem?
  @State private var failed = false
  @State private var loading = true
  var body: some View {
    List {
      Section {
        NavigationLink {
          KaraokeModelSettings()
        } label: {
          LabeledContent(
            "AI models", value: sizes.values.reduce(0, +).formatted(.byteCount(style: .file)))
        }
        LabeledContent(
          "Backing tracks",
          value: items.filter(\.audio).map(\.bytes).reduce(0, +).formatted(.byteCount(style: .file))
        )
        LabeledContent(
          "Lyrics",
          value: items.filter { !$0.audio }.map(\.bytes).reduce(0, +).formatted(
            .byteCount(style: .file)))
      } footer: {
        Text("Deletes local copies only. Shared files can return when you sync.")
      }
      if loading { ProgressView() }
      ForEach(items) { item in
        HStack {
          Image(systemName: item.audio ? "music.note" : "text.alignleft")
          VStack(alignment: .leading) {
            Text(item.song.label)
            Text(item.song.credit).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Text(item.bytes.formatted(.byteCount(style: .file))).font(.caption)
          Button(role: .destructive) {
            target = item
          } label: {
            Label("Delete", systemImage: "trash").labelStyle(.iconOnly).frame(width: 44, height: 44)
          }.buttonStyle(.borderless)
        }
      }
    }.navigationTitle("Karaoke storage").keepNavigationBarVisible()
      .task { await update() }
      .confirmationDialog(
        "Delete local copy?",
        isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
        presenting: target
      ) { item in
        Button("Delete", role: .destructive) {
          Task {
            do {
              try await KaraokeFolder.shared.discard(item, server: server)
              await update()
            } catch { failed = true }
          }
        }.accessibilityIdentifier("ConfirmDeleteLocal")
      } message: { item in
        Text(item.song.label)
      }
      .alert("Couldn’t delete file.", isPresented: $failed) { Button("OK") {} }
  }
  private func update() async {
    items = await KaraokeFolder.shared.inventory(server)
    sizes = await Task.detached {
      Dictionary(
        uniqueKeysWithValues: KaraokeModelAsset.allCases.map { asset in
          var size = KaraokeFolder.size(asset.root)
          if asset == .vocals {
            size += KaraokeFolder.size(
              URL.cachesDirectory.appendingPathComponent(
                asset.root.deletingPathExtension().lastPathComponent + ".mlmodelc"))
          }
          return (asset, size)
        })
    }.value
    loading = false
  }
}
