import CryptoKit
import Foundation
import NaturalLanguage

// SwiftHeardLyrics Core ML conversion of torchaudio WAV2VEC2_ASR_BASE_960H.
// The model host receives only these fixed requests, never audio or lyrics.
@available(iOS 18, *)
enum KaraokeTiming {
  private static let base =
    "https://huggingface.co/ssmall256/wav2vec2-base-960h-ctc-coreml/resolve/f4ec5a12ab136a151aea44b97de4bb320a899943/Wav2Vec2CTC.mlmodelc/"
  private static let parts: [(String, Int, String)] = [
    (
      "analytics/coremldata.bin", 243,
      "1ac2cb502e4ae39062edc13569eccd46ffa4f6926d509009f8dc3bd0e8887888"
    ),
    ("coremldata.bin", 480, "7809bc5d04cd88a718a2887dc733dc27fe8ac05ce44684b499dc182db225e939"),
    ("metadata.json", 2315, "4ba8c6877270f7dbe7efb3cee369715201f8d60f9da94b346d478b6ef30d8368"),
    ("model.mil", 164996, "b5396b962cb00832af470822ae13d5a69ca0b99e591d832c8d621d47c8e20288"),
    (
      "weights/weight.bin", 188_799_802,
      "de51193fe73fb3aad085f9c794f08bfde1b939fc12f92e0834edcd4cb712e642"
    ),
  ]
  static var modelURL: URL {
    URL.applicationSupportDirectory.appendingPathComponent("OpenPod-WordTime-v1.mlmodelc")
  }
  private static func check(_ url: URL, _ size: Int, _ hash: String) throws -> Bool {
    guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size else { return false }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var h = SHA256()
    while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
      try Task.checkCancellation()
      h.update(data: data)
    }
    return h.finalize().map { String(format: "%02x", $0) }.joined() == hash
  }
  static func model() async throws -> URL {
    let fm = FileManager.default
    let root = modelURL
    var valid = true
    for (file, size, hash) in parts {
      if try !check(root.appendingPathComponent(file), size, hash) {
        valid = false
        break
      }
    }
    if valid { return root }
    guard !Options.enabled("localPlayback") else { throw URLError(.notConnectedToInternet) }
    let stage = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: stage) }
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    for (file, size, hash) in parts {
      try Task.checkCancellation()
      var request = URLRequest(url: URL(string: base + file)!)
      request.allowsCellularAccess = Options.number("wifiOnly", 1) == 0
      let (temp, response) = try await session.download(for: request)
      defer { try? fm.removeItem(at: temp) }
      guard (response as? HTTPURLResponse)?.statusCode == 200, try check(temp, size, hash) else {
        throw URLError(.badServerResponse)
      }
      let target = stage.appendingPathComponent(file)
      try fm.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.moveItem(at: temp, to: target)
    }
    try Task.checkCancellation()
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var folder = stage
    try folder.setResourceValues(values)
    if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    try fm.moveItem(at: stage, to: root)
    return root
  }
  static func validate(_ lyrics: Reply.Lyrics) throws {
    let text = SingingLine.lines(lyrics).prefix(100).map(\.text).joined(separator: " ")
    guard NLLanguageRecognizer.dominantLanguage(for: text) == .english else {
      throw KaraokeAlignment.Failure.unsupported
    }
  }
  static func run(
    _ lyrics: Reply.Lyrics, voice: URL, model: URL, progress: @escaping @Sendable (Double) -> Void
  ) async throws -> KaraokeAlignment.Result {
    let scores = try await KaraokeAcoustics.infer(voice, modelURL: model, progress: progress)
    try Task.checkCancellation()
    let result = try KaraokeAlignment.align(lyrics, scores)
    guard result.reliable else { throw KaraokeAlignment.Failure.uncertain }
    return result
  }
}
