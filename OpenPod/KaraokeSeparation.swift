import AVFoundation
import Accelerate
import CoreML

// 44.1 kHz stereo. Six overlapping periodic Hann windows sum to 2.25 after squaring.
private let N = 6144
private let F = 3072
private let H = 1024
private let B = 256
private struct Fault: Error, CustomStringConvertible {
  let description: String
  init(_ s: String) { description = s }
}
private func require(_ ok: Bool, _ why: String) throws { if !ok { throw Fault(why) } }
private final class Separator {
  let forward: vDSP_DFT_Setup
  let reverse: vDSP_DFT_Setup
  let model: MLModel
  let input: MLMultiArray
  let window = (0..<N).map { Float(0.5 - 0.5 * cos(Double($0) * 2 * Double.pi / Double(N))) }
  let zeros = [Float](repeating: 0, count: N)
  var real = [Float](repeating: 0, count: N)
  var imag = [Float](repeating: 0, count: N)
  var time = [Float](repeating: 0, count: N)
  var tmp = [Float](repeating: 0, count: N)

  init(_ path: URL) throws {
    let config = MLModelConfiguration()
    #if targetEnvironment(simulator)
      config.computeUnits = .cpuOnly
    #else
      config.computeUnits = .all
    #endif
    model = try MLModel(contentsOf: path, configuration: config)
    input = try MLMultiArray(shape: [1, 4, 3072, 256], dataType: .float16)
    guard let a = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(N), .FORWARD) else { throw Fault("fft") }
    guard let b = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(N), .INVERSE) else {
      vDSP_DFT_DestroySetup(a)
      throw Fault("fft")
    }
    forward = a
    reverse = b
  }
  deinit {
    vDSP_DFT_DestroySetup(forward)
    vDSP_DFT_DestroySetup(reverse)
  }
  func run(_ samples: AVAudioPCMBuffer, _ output: AVAudioPCMBuffer, _ progress: (Double) -> Void)
    throws
  {
    let length = Int(samples.frameLength)
    try require(length > N * 4 && samples.format.channelCount == 2, "format")
    output.frameLength = samples.frameLength
    let x = samples.floatChannelData!
    let y = output.floatChannelData!
    for ch in 0...1 { vDSP_vclr(y[ch], 1, vDSP_Length(length)) }
    let end = (length + F - 1) / H
    let first = -2
    let strideFrames = 224
    let provider = try MLDictionaryFeatureProvider(dictionary: [
      "input": MLFeatureValue(multiArray: input)
    ])
    let ptr = input.dataPointer.assumingMemoryBound(to: Float16.self)
    try require(input.strides.map { $0.intValue } == [4 * F * B, F * B, B, 1], "stride")

    // Keep the central 224 frames of each prediction, discarding the context at either edge.
    for block in stride(from: first, to: end, by: strideFrames) {
      try Task.checkCancellation()
      try require(ProcessInfo.processInfo.thermalState.rawValue < 2, "cooling")
      try autoreleasepool {
        for ch in 0...1 {
          for j in 0..<B {
            let start = (block + j - 16) * H - F
            if start >= 0 && start + N <= length {
              vDSP_vmul(x[ch] + start, 1, window, 1, &time, 1, vDSP_Length(N))
            } else {
              for i in 0..<N {
                let k = abs(start + i)
                time[i] = window[i] * x[ch][k < length ? k : max(0, 2 * length - 2 - k)]
              }
            }
            vDSP_DFT_Execute(forward, time, zeros, &real, &imag)
            let a = ptr + (2 * ch * F * B + j)
            let b = a + F * B
            for k in 0..<F {
              a[k * B] = Float16(real[k])
              b[k * B] = Float16(imag[k])
            }
          }
        }

        let result = try model.prediction(from: provider)
        guard let out = result.featureValue(for: "output")?.multiArrayValue else {
          throw Fault("prediction")
        }
        let p = out.dataPointer.assumingMemoryBound(to: Float16.self)

        let s = out.strides.map { $0.intValue }
        try require(
          out.dataType == .float16 && out.shape.map({ $0.intValue }) == [1, 4, F, B], "dtype")
        for ch in 0...1 {
          for j in 16..<(16 + min(strideFrames, end - block)) {
            let start = (block + j - 16) * H - F
            let a = p + (ch * 2 * s[1] + j * s[3])
            let b = a + s[1]
            real[0] = Float(a[0])
            imag[0] = 0
            real[F] = 0
            imag[F] = 0
            for k in 1..<F {
              let r = Float(a[k * s[2]])
              let q = Float(b[k * s[2]])
              real[k] = r
              real[N - k] = r
              imag[k] = q
              imag[N - k] = -q
            }
            vDSP_DFT_Execute(reverse, real, imag, &time, &tmp)
            let scale: Float = 1 / (Float(N) * 2.25)
            for i in max(0, -start)..<min(N, length - start) {
              y[ch][start + i] += time[i] * window[i] * scale
            }
          }
        }
        withExtendedLifetime(out) {}
      }
      progress(min(1, Double(block + strideFrames - first) / Double(end - first)))
    }
  }
}
private func pcm(_ url: URL) throws -> AVAudioPCMBuffer {
  let file = try AVAudioFile(forReading: url)
  let rate = file.processingFormat.sampleRate
  try require(
    rate >= 8000 && file.length > 0 && Double(file.length) / rate <= 600
      && file.length * Int64(file.processingFormat.channelCount) <= 60_000_000, "length")
  guard
    let raw = AVAudioPCMBuffer(
      pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
  else { throw Fault("buffer") }
  try file.read(into: raw)
  if raw.format.sampleRate == 44100 && raw.format.channelCount == 2 { return raw }
  let target = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
  guard let conv = AVAudioConverter(from: raw.format, to: target) else { throw Fault("format") }
  guard
    let res = AVAudioPCMBuffer(
      pcmFormat: target,
      frameCapacity: AVAudioFrameCount(
        ceil(Double(raw.frameLength) * 44100 / raw.format.sampleRate)) + 1024)
  else { throw Fault("memory") }
  var sent = false
  var err: NSError?
  let code = conv.convert(to: res, error: &err) { _, status in
    if sent {
      status.pointee = .endOfStream
      return nil
    }
    sent = true
    status.pointee = .haveData
    return raw
  }
  if let err { throw err }
  try require(code != .error, "resample")
  return res
}

// Serial isolation prevents two full-song buffers from surviving a fast song switch.
actor KaraokeSeparation {
  static let shared = KaraokeSeparation()
  func render(
    model: URL, from file: URL, into directory: URL, expected: Double?,
    progress: @Sendable (Double) -> Void
  ) throws -> (Double, [Double]) {
    try Task.checkCancellation()
    let raw = try pcm(file)
    let length = Int(raw.frameLength)
    let duration = Double(length) / 44100
    if let expected, expected > 0 { try require(abs(expected - duration) <= 2, "duration") }
    guard let music = AVAudioPCMBuffer(pcmFormat: raw.format, frameCapacity: raw.frameLength) else {
      throw Fault("memory")
    }
    try autoreleasepool {
      let engine = try Separator(model)
      try engine.run(raw, music) { progress($0 * 0.8) }
    }
    // The model estimates accompaniment directly. Keep both stems at the same gain
    // so adding the residual back restores the original balance.
    let voice = raw
    var peak: Float = 0
    for ch in 0...1 {
      let a = music.floatChannelData![ch]
      let b = voice.floatChannelData![ch]
      vDSP_vsub(a, 1, b, 1, b, 1, vDSP_Length(length))
      for buffer in [a, b] {
        var m: Float = 0
        vDSP_maxmgv(buffer, 1, &m, vDSP_Length(length))
        peak = max(peak, m)
      }
    }
    try require(peak.isFinite && peak > 0.001 && peak < 8, "peak")
    var pitch = [Double]()
    let left = voice.floatChannelData![0]
    let right = voice.floatChannelData![1]
    var mono = [Float](repeating: 0, count: 4410)
    for start in stride(from: 0, to: length, by: 4410) {
      try Task.checkCancellation()
      let count = min(length - start, 4410)
      if count < 2205 {
        pitch.append(0)
        break
      }
      vDSP_vasm(left + start, 1, right + start, 1, [Float(0.5)], &mono, 1, vDSP_Length(count))
      pitch.append(
        VocalReading.measure(count == 4410 ? mono : Array(mono.prefix(count)), rate: 44100)
          .frequency)
    }
    var gain = min(1, 0.96 / peak)
    for (name, buffer) in [("music", music), ("voice", voice)] {
      try Task.checkCancellation()
      progress(name == "music" ? 0.85 : 0.93)
      for ch in 0...1 {
        let p = buffer.floatChannelData![ch]
        vDSP_vsmul(p, 1, &gain, p, 1, vDSP_Length(length))
      }
      let dest = directory.appendingPathComponent(name + ".m4a")
      try autoreleasepool {
        let writer = try AVAudioFile(
          forWriting: dest,
          settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 256000,
          ])
        try writer.write(from: buffer)
      }
      let encoded = try AVAudioFile(forReading: dest)
      try require(abs(encoded.length - Int64(length)) < 4410, "incomplete output")
    }
    return (duration, pitch)
  }
}
