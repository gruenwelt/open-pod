import CryptoKit
import Foundation

// The website can advertise compatible revisions, never a new download host,
// file layout or substitute contents for a version already trusted by the app.
struct KaraokeModelCatalog: Decodable {
  struct Part: Codable, Equatable {
    let path: String
    let size: Int
    let offset: Int
    let sha256: String
  }
  struct Release: Codable, Equatable {
    let version: Int
    let size: Int
    let sha256: String
    let upstream: String
    let files: [Part]

    func compatible(with current: Release) -> Bool {
      guard version > current.version, version < 10000,
        (1...(current.size > 512_000_000 ? 1_800_000_000 : 512_000_000)).contains(size), Self.hex(sha256, 64), Self.hex(upstream, 40),
        files.map(\.path) == current.files.map(\.path)
      else { return false }
      var end = 0
      for part in files {
        guard part.offset >= end, part.offset < size, part.size > 0,
          part.size <= size - part.offset, Self.hex(part.sha256, 64)
        else { return false }
        end = part.offset + part.size
      }
      return true
    }

    private static func hex(_ s: String, _ count: Int) -> Bool {
      s.utf8.count == count
        && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func verify(_ directory: URL) throws {
      for part in files {
        try Task.checkCancellation()
        try Self.verify(
          directory.appendingPathComponent(part.path), size: part.size, hash: part.sha256)
      }
    }

    static func verify(_ url: URL, size: Int, hash: String) throws {
      guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size else {
        throw URLError(.cannotDecodeContentData)
      }
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var h = SHA256()
      while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
        try Task.checkCancellation()
        h.update(data: data)
      }
      guard h.finalize().map({ String(format: "%02x", $0) }).joined() == hash else {
        throw URLError(.cannotDecodeContentData)
      }
    }

    // Tools/package_models.py writes ZIP_STORED. Use bounded, verified ranges
    // instead of asking a general unzipper to create files named by the ZIP.
    func unpack(_ archive: URL, to stage: URL) throws {
      try Self.verify(archive, size: size, hash: sha256)
      let handle = try FileHandle(forReadingFrom: archive)
      defer { try? handle.close() }
      for part in files {
        try Task.checkCancellation()
        let url = stage.appendingPathComponent(part.path)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url, options: .withoutOverwriting)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        try handle.seek(toOffset: UInt64(part.offset))
        var bytes = part.size
        while bytes > 0 {
          try Task.checkCancellation()
          guard let data = try handle.read(upToCount: min(bytes, 1024 * 1024)), !data.isEmpty else {
            throw URLError(.cannotDecodeContentData)
          }
          try out.write(contentsOf: data)
          bytes -= data.count
        }
      }
    }
  }

  let schema: Int
  let models: [String: Release]
  static let bundled: Self? = {
    guard let url = Bundle.main.url(forResource: "karaoke-models", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }()

  static func published() async throws -> Self {
    guard !Options.enabled("localPlayback") else { throw URLError(.notConnectedToInternet) }
    let url = URL(string: "https://open-pod.de/karaoke-models.json")!
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    request.allowsCellularAccess = Options.number("wifiOnly", 1) == 0
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let (temp, response) = try await session.download(for: request)
    defer { try? FileManager.default.removeItem(at: temp) }
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url,
      let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 32768
    else { throw URLError(.badServerResponse) }
    let catalog = try JSONDecoder().decode(Self.self, from: Data(contentsOf: temp))
    guard catalog.schema == 1 else { throw URLError(.cannotDecodeContentData) }
    return catalog
  }
}
