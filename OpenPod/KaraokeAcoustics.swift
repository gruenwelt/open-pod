import AVFoundation
import Accelerate
import CoreML

// 16 kHz audio, one CTC frame every 20 ms. Fixed-size windows bound peak memory.
@available(iOS 18, macOS 15, *)
enum KaraokeAcoustics {
  static func decode(_ url: URL) async throws -> [Float] {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
      ])
    guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
    reader.add(output)
    guard reader.startReading() else { throw CocoaError(.fileReadCorruptFile) }
    defer { reader.cancelReading() }
    var audio = [Float]()
    while let block = output.copyNextSampleBuffer() {
      try Task.checkCancellation()
      guard let data = CMSampleBufferGetDataBuffer(block) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let bytes = CMBlockBufferGetDataLength(data)
      guard bytes > 0, bytes % 4 == 0, audio.count + bytes / 4 <= 16000 * 601 else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let pos = audio.count
      audio.append(contentsOf: repeatElement(0, count: bytes / 4))
      let status = audio.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(
          data, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!.advanced(by: pos * 4))
      }
      guard status == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
    guard reader.status == .completed, audio.count >= 16000 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return audio
  }
  static func infer(_ url: URL, modelURL: URL, progress: @Sendable (Double) -> Void) async throws
    -> [Float]
  {
    let audio = try await decode(url)
    let config = MLModelConfiguration()
    config.computeUnits = .cpuOnly
    let net = try MLModel(contentsOf: modelURL, configuration: config)
    let step = 320
    let span = 500
    let context = 75
    let count = (span + 2 * context) * step
    let input = try MLMultiArray(shape: [1, NSNumber(value: count)], dataType: .float16)
    let features = try MLDictionaryFeatureProvider(dictionary: [
      "audio": MLFeatureValue(multiArray: input)
    ])
    var scores = [Float]()
    let frames = audio.count / step
    for start in stride(from: 0, to: frames, by: span) {
      try Task.checkCancellation()
      try autoreleasepool {
        let left = max(0, min((start - context) * step, audio.count - count))
        let slice = audio[left..<min(audio.count, left + count)]
        var mean: Float = 0
        var deviation: Float = 0
        slice.withUnsafeBufferPointer {
          vDSP_normalize($0.baseAddress!, 1, nil, 1, &mean, &deviation, vDSP_Length(slice.count))
        }
        let scale = 1 / max(0.005, deviation)
        let ptr = input.dataPointer.assumingMemoryBound(to: UInt16.self)
        for j in 0..<count {
          ptr[j] = Float16(j < slice.count ? (audio[left + j] - mean) * scale : 0).bitPattern
        }
        let prediction = try net.prediction(from: features)
        guard let out = prediction.featureValue(for: "log_probs")?.multiArrayValue,
          out.dataType == .float16, out.shape.count == 3, out.shape[2].intValue == 29,
          out.shape[1].intValue >= count / step - 2
        else { throw CocoaError(.fileReadCorruptFile) }
        let rowStride = out.strides[1].intValue
        let colStride = out.strides[2].intValue
        let base = out.dataPointer.assumingMemoryBound(to: UInt16.self)
        for frame in start..<min(frames, start + span) {
          let row = min(out.shape[1].intValue - 1, frame - left / step) * rowStride
          for i in 0..<29 {
            let value = Float(Float16(bitPattern: base[row + i * colStride]))
            guard !value.isNaN else { throw CocoaError(.fileReadCorruptFile) }
            scores.append(max(-50, min(0, value)))
          }
        }
      }
      progress(min(1, Double(start + span) / Double(frames)))
    }
    return scores
  }
}
