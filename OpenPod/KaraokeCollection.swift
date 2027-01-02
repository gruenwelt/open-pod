import SwiftUI

struct KaraokeRun: Codable, Identifiable {
  var id = UUID()
  let songID: String
  var date = Date()
  let scores: [Int?]
  let pitch: [Int?]
  let streak: [Int]
  var overall: Int? {
    let values = scores.compactMap { $0 }
    guard !values.isEmpty else { return nil }
    return Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
  }
  init(song: Record, score: SingingScore, split: Bool) {
    songID = song.id
    let channels = split ? [0, 1] : [0]
    scores = channels.map(score.percent)
    pitch = channels.map(score.accuracy)
    streak = channels.map { score.best[$0] }
  }
}

struct KaraokeCollection: Codable {
  var queue = [String]()
  var favorites = Set<String>()
  var runs = [KaraokeRun]()
  var best = [String: Int]()
  mutating func record(_ run: KaraokeRun) {
    runs.insert(run, at: 0)
    if runs.count > 500 { runs.removeLast(runs.count - 500) }
    if let n = run.overall {
      let key = Self.key(run)
      best[key] = max(best[key] ?? 0, n)
    }
  }
  static func key(_ run: KaraokeRun) -> String { "\(run.scores.count)." + run.songID }
  static func load(_ server: Server) -> Self {
    guard !server.isDemo, let data = UserDefaults.standard.data(forKey: "sing.v1." + server.scope),
      let stored = try? JSONDecoder().decode(Self.self, from: data)
    else { return Self() }
    return stored
  }
  func save(_ server: Server) {
    guard !server.isDemo, let data = try? JSONEncoder().encode(self) else { return }
    UserDefaults.standard.set(data, forKey: "sing.v1." + server.scope)
  }
}

struct KaraokeSummary: View {
  let run: KaraokeRun
  let best: Int?
  var body: some View {
    VStack(spacing: 6) {
      if let total = run.overall {
        Text(verbatim: "\(total)%").font(.largeTitle.bold().monospacedDigit()).foregroundStyle(
          .mint)
        if let best { LabeledContent("Personal best", value: "\(best)%") }
        ForEach(run.scores.indices, id: \.self) { i in
          if run.scores.count == 2 {
            LabeledContent(
              i == 0 ? "Singer A" : "Singer B", value: run.scores[i].map { "\($0)%" } ?? "–"
            ).font(.headline)
          }
          if let pitch = run.pitch[i] {
            LabeledContent("Pitch accuracy", value: "\(pitch)%")
            LabeledContent(
              "Best streak",
              value: Duration.seconds(Double(run.streak[i]) / 10).formatted(
                .units(allowed: [.seconds], fractionalPart: .show(length: 1))))
          }
        }
      }
    }.font(.subheadline)
  }
}
enum SingingFilter: String, CaseIterable {
  case all, ready, favorites, recent, queue
  var title: LocalizedStringKey {
    switch self {
    case .all: "Songs"
    case .ready: "Karaoke ready"
    case .favorites: "Karaoke favorites"
    case .recent: "Recently sung"
    case .queue: "Party queue"
    }
  }
}
struct KaraokeHistory: View {
  let collection: KaraokeCollection
  let songs: [Record]
  let play: (Record) -> Void
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      List {
        ForEach(collection.runs) { run in
          if let song = songs.first(where: { $0.id == run.songID }) {
            VStack(alignment: .leading, spacing: 8) {
              Text(song.label).font(.headline)
              Text(run.date.formatted()).font(.caption)
              KaraokeSummary(run: run, best: collection.best[KaraokeCollection.key(run)])
              Button("Sing again") {
                dismiss()
                play(song)
              }.buttonStyle(.bordered)
            }
          }
        }
      }.navigationTitle("Score history").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }
  }
}
