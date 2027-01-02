import Foundation
import WhisperKit

struct KaraokeDraftLine: Identifiable {
  let id = UUID()
  let start: Double
  let end: Double
  var text: String
}

enum KaraokeDraft {
  enum Failure: Error { case noVocals, hot, busy, length }
  static func mustCool(_ state:ProcessInfo.ThermalState)->Bool {state == .serious || state == .critical}
  static var hot: Bool { mustCool(ProcessInfo.processInfo.thermalState) }
  static func check() throws {
    try Task.checkCancellation()
    if hot { throw Failure.hot }
  }

  static func lines(_ segments: [(Double, Double, String)], duration: Double) throws
    -> [KaraokeDraftLine]
  {
    var rows = [KaraokeDraftLine]()
    var bytes = 0
    for (from, to, text) in segments {
      let cleaned = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      guard from.isFinite, to.isFinite, from >= 0, from < duration, to > from,
        cleaned.contains(where: { $0.isLetter || $0.isNumber }),
        !["[music]", "(music)", "[instrumental]", "[applause]", "[silence]"].contains(
          cleaned.lowercased())
      else { continue }
      guard rows.last.map({ $0.start < from }) ?? true else { continue }
      bytes += cleaned.utf8.count
      guard rows.count < 1500, bytes < 60000 else { throw Failure.length }
      rows.append(.init(start: from, end: min(duration, to), text: cleaned))
    }
    guard !rows.isEmpty else { throw Failure.noVocals }
    return rows
  }

  // Flag long runs within or across segments. Repeated choruses may be intentional.
  static func repeats(_ rows: [KaraokeDraftLine]) -> Set<UUID> {
    var tokens = [(String, UUID)]()
    var flags = Set<UUID>()
    for row in rows {
      for word in row.text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
        tokens.append((String(word), row.id))
      }
      if row.text.count > 240 { flags.insert(row.id) }
    }
    for width in 1...8 where tokens.count >= width * 6 {
      var run = 0
      for i in width..<tokens.count {
        run = tokens[i].0 == tokens[i - width].0 ? run + 1 : 0
        if run >= width * 5 {
          flags.insert(tokens[i].1)
          if run == width * 5 {
            for j in (i - run - width + 1)...i { flags.insert(tokens[j].1) }
          }
        }
      }
    }
    return flags
  }

  static func lyrics(_ rows: [KaraokeDraftLine]) throws -> Reply.Lyrics {
    let kept = rows.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    guard !kept.isEmpty else { throw Failure.noVocals }
    guard kept.reduce(0, { $0 + $1.text.utf8.count }) < 60000 else { throw Failure.length }
    let lines = kept.enumerated().map { i, row in
      Reply.Line(
        value: row.text.trimmingCharacters(in: .whitespacesAndNewlines), start: row.start,
        end: i + 1 < kept.count ? min(row.end, kept[i + 1].start) : row.end)
    }
    let result = Reply.Lyrics(line: lines)
    guard KaraokeFiles.Availability(result) == .timed else { throw Failure.noVocals }
    return result
  }
}

// Ownership is scoped to a single karaoke room. Constructing the actor does no I/O.
actor KaraokeTranscriber {
  private var model: WhisperKit?
  private var busy = false
  private var revision = 0
  var loaded: Bool { model != nil }

  static func validate(_ url: URL) async throws {
    let config = WhisperKitConfig(modelFolder:url.path,tokenizerFolder:url,verbose:false,prewarm:false,load:true,download:false)
    _ = try await WhisperKit(config)
  }

  func release() {
    revision += 1
    model = nil
  }

  func generate(
    _ voice: URL, duration: Double, language: String,
    started: @Sendable () -> Void
  ) async throws -> [KaraokeDraftLine] {
    guard !busy else { throw KaraokeDraft.Failure.busy }
    try KaraokeDraft.check()
    busy = true
    defer { busy = false }
    let current = revision
    let pipe: WhisperKit
    if let model {
      pipe = model
    } else {
      let path = try await KaraokeModelAsset.turbo.local()
      try KaraokeDraft.check()
      let config = WhisperKitConfig(
        modelFolder: path.path, tokenizerFolder: path,
        verbose: false, prewarm: false, load: true, download: false)
      pipe = try await WhisperKit(config)
      try KaraokeDraft.check()
      guard revision == current else { throw CancellationError() }
      model = pipe
    }
    let auto = language == "auto"
    let opts = DecodingOptions(
      language: auto ? nil : language, temperatureFallbackCount: 2,
      detectLanguage: auto, skipSpecialTokens: true, concurrentWorkerCount: 1)
    started()
    let output: [TranscriptionResult] = try await pipe.transcribe(
      audioPath: voice.path, decodeOptions: opts,
      callback: { _ in
        Task.isCancelled || KaraokeDraft.hot ? false : nil
      })
    try KaraokeDraft.check()
    guard revision == current else { throw CancellationError() }
    let segments = output.flatMap(\.segments).map {
      (Double($0.start) * 1000, Double($0.end) * 1000, $0.text)
    }
    return try KaraokeDraft.lines(segments, duration: duration * 1000)
  }
}
