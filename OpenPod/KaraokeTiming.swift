import Foundation
import NaturalLanguage

// SwiftHeardLyrics Core ML conversion of torchaudio WAV2VEC2_ASR_BASE_960H.
@available(iOS 18, *)
enum KaraokeTiming {
  static func validate(_ lyrics: Reply.Lyrics) throws {
    let text = SingingLine.lines(lyrics).prefix(100).map(\.text).joined(separator: " ")
    guard NLLanguageRecognizer.dominantLanguage(for: text) == .english else {
      throw KaraokeAlignment.Failure.unsupported
    }
  }
  static func run(
    _ lyrics: Reply.Lyrics, voice: URL, model: URL, progress: @escaping @Sendable (Double) -> Void
  ) async throws -> KaraokeAlignment.Preview {
    let scores = try await KaraokeAcoustics.infer(voice, modelURL: model, progress: progress)
    try Task.checkCancellation()
    return try KaraokeAlignment.preview(lyrics, scores)
  }
}
