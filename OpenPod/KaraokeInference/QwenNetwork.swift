import CoreML
import Foundation

// Fixed-shape Qwen3 ForcedAligner 0.6B INT8. The embedding table is mapped, not copied
// into the heap. Each call processes one bounded window of isolated 16 kHz vocals.
@available(iOS 18, macOS 15, *)
final class QwenNetwork {
  enum Failure: Error { case invalid, overflow, unreliable }
  private let encoder: MLModel
  private let decoder: MLModel
  private let embeddings: Data
  private let vocabulary: [String: Int]
  private var ranks = [String: Int]()
  private let features = QwenMelExtractor()

  init(_ root: URL) throws {
    let config = MLModelConfiguration()
    #if targetEnvironment(simulator)
      config.computeUnits = .cpuOnly
    #else
      config.computeUnits = .cpuAndNeuralEngine
    #endif
    encoder = try MLModel(
      contentsOf: root.appendingPathComponent("audio_encoder.mlmodelc"), configuration: config)
    try Task.checkCancellation()
    decoder = try MLModel(
      contentsOf: root.appendingPathComponent("text_decoder_ane_v1.mlmodelc"), configuration: config
    )
    embeddings = try Data(
      contentsOf: root.appendingPathComponent("embed_tokens.fp16.bin"), options: .mappedIfSafe)
    guard embeddings.count == 152064 * 1024 * 2 else { throw Failure.invalid }
    let raw = try Data(contentsOf: root.appendingPathComponent("vocab.json"))
    guard let vocab = try JSONSerialization.jsonObject(with: raw) as? [String: Int] else {
      throw Failure.invalid
    }
    vocabulary = vocab
    let list = try String(contentsOf: root.appendingPathComponent("merges.txt"), encoding: .utf8)
    for (index, line) in list.split(separator: "\n").enumerated() where !line.hasPrefix("#version")
    {
      ranks[String(line)] = index
    }
  }

  // GPT-style reversible byte alphabet. Merge within a cleaned word only.
  private static let alphabet: [String] = {
    var spare = 255
    return (0...255).map { v in
      if (33...126).contains(v) || (161...172).contains(v) || (174...255).contains(v) {
        return String(UnicodeScalar(v)!)
      }
      spare += 1
      return String(UnicodeScalar(spare)!)
    }
  }()
  func tokens(_ word: String) throws -> [Int] {
    guard !word.isEmpty, word.utf8.count <= 160 else { throw Failure.overflow }
    var parts = word.utf8.map { Self.alphabet[Int($0)] }
    while parts.count > 1 {
      var index: Int?
      var priority = Int.max
      for i in 1..<parts.count {
        if let rank = ranks[parts[i - 1] + " " + parts[i]], rank < priority {
          index = i
          priority = rank
        }
      }
      guard let i = index else { break }
      parts[i - 1] += parts.remove(at: i)
    }
    return try parts.map {
      guard let id = vocabulary[$0], (0..<152064).contains(id) else { throw Failure.invalid }
      return id
    }
  }

  private func audioFeatures(_ samples: [Float]) throws -> (MLMultiArray, Int) {
    guard (1600...480000).contains(samples.count) else { throw Failure.overflow }
    let f = features.extractFeaturesRaw(samples)
    guard f.melBins == 128, (1...3000).contains(f.timeFrames) else { throw Failure.invalid }
    let mel = try MLMultiArray(shape: [1, 128, 3000], dataType: .float32)
    let target = mel.dataPointer.assumingMemoryBound(to: Float.self)
    target.initialize(repeating: 0, count: mel.count)
    f.data.withUnsafeBufferPointer { source in
      for bin in 0..<128 {
        (target + bin * 3000).update(
          from: source.baseAddress! + bin * f.timeFrames, count: f.timeFrames)
      }
    }
    let length = try MLMultiArray(shape: [1], dataType: .int32)
    length[0] = NSNumber(value: f.timeFrames)
    let input = try MLDictionaryFeatureProvider(dictionary: ["mel": mel, "mel_length": length])
    let output = try encoder.prediction(from: input)
    guard let a = output.featureValue(for: "audio_embeddings")?.multiArrayValue,
      let n = output.featureValue(for: "output_length")?.multiArrayValue?[0].intValue,
      a.shape.count == 3, a.shape[2].intValue == 1024, n > 0, n <= a.shape[1].intValue, n <= 390,
      a.strides[2].intValue == 1, a.dataType == .float32 || a.dataType == .float16
    else { throw Failure.invalid }
    return (a, n)
  }

  func times(_ samples: [Float], words: [[Int]]) throws -> [Int] {
    let (a, n) = try audioFeatures(samples)
    try Task.checkCancellation()
    var ids = [151669] + Array(repeating: 0, count: n) + [151670]
    var slots = [Int]()
    for word in words {
      ids += word
      slots += [ids.count, ids.count + 1]
      ids += [151705, 151705]
    }
    guard ids.count <= 768 else { throw Failure.overflow }
    let input = try MLMultiArray(shape: [1, 768, 1024], dataType: .float32)
    let dest = input.dataPointer.assumingMemoryBound(to: Float.self)
    try embeddings.withUnsafeBytes { bytes in
      let table = bytes.bindMemory(to: Float16.self)
      for row in 0..<768 {
        let p = dest + row * 1024
        if row > 0 && row <= n {
          let base = (row - 1) * a.strides[1].intValue
          if a.dataType == .float32 {
            p.update(from: a.dataPointer.assumingMemoryBound(to: Float.self) + base, count: 1024)
          } else {
            let src = a.dataPointer.assumingMemoryBound(to: Float16.self) + base
            for i in 0..<1024 { p[i] = Float(src[i]) }
          }
        } else {
          let id = row < ids.count ? ids[row] : 0
          guard (0..<152064).contains(id) else { throw Failure.invalid }
          for i in 0..<1024 { p[i] = Float(table[id * 1024 + i]) }
        }
      }
    }
    let args = try MLDictionaryFeatureProvider(dictionary: ["inputs_embeds": input])
    let output = try decoder.prediction(from: args)
    guard let scores = output.featureValue(for: "logits")?.multiArrayValue,
      scores.shape.map(\.intValue) == [1, 768, 5000],
      scores.dataType == .float16 || scores.dataType == .float32
    else { throw Failure.invalid }
    let stride = scores.strides.map(\.intValue)
    return try slots.map { slot in
      var peak = -Float.infinity
      var index = -1
      for c in 0..<5000 {
        let offset = slot * stride[1] + c * stride[2]
        let value =
          scores.dataType == .float32
          ? scores.dataPointer.assumingMemoryBound(to: Float.self)[offset]
          : Float(scores.dataPointer.assumingMemoryBound(to: Float16.self)[offset])
        if value > peak {
          peak = value
          index = c
        }
      }
      guard peak.isFinite, index >= 0 else { throw Failure.unreliable }
      return index * 80
    }
  }
}
