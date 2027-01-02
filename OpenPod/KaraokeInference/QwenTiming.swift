import Foundation

@available(iOS 18, macOS 15, *)
enum QwenTiming {
  struct Word {
    let text: String
    let first: Int
    let last: Int
  }

  // Qwen expects separate Han characters. Retain offsets into the original UTF-8 lyric.
  static func split(_ text: String) -> [Word] {
    var result = [Word]()
    var pos = 0
    var start = 0
    var buffer = ""
    func flush() {
      if !buffer.isEmpty {
        result.append(.init(text: buffer, first: start, last: pos - 1))
        buffer = ""
      }
    }
    for ch in text {
      let han = ch.unicodeScalars.first.map { $0.properties.isIdeographic } ?? false
      if han { flush() }
      if ch.isLetter || ch.isNumber || ((ch == "'" || ch == "’") && !buffer.isEmpty) {
        if buffer.isEmpty { start = pos }
        buffer.append(ch == "’" ? "'" : ch)
      } else {
        flush()
      }
      pos += ch.utf8.count
      if han { flush() }
    }
    flush()
    return result
  }

  static func hasAnchors(_ lyrics: Reply.Lyrics) -> Bool {
    let lines = SingingLine.lines(lyrics)
    let starts = lines.compactMap(\.start)
    return !starts.isEmpty && starts.count == lines.count
      && zip(starts, starts.dropFirst()).allSatisfy { $0 < $1 }
  }

  // Untimed long recordings need anchors to fit the 30s encoder. Match the user's
  // existing words to a transient Whisper transcript. Never substitute its text.
  static func anchors(_ source: [SingingLine], _ draft: [KaraokeDraftLine]) throws -> [Double] {
    let words = source.map { split($0.text).map { $0.text.lowercased() } }
    let a = words.flatMap { $0 }
    var b = [String]()
    var times = [Double]()
    for row in draft {
      let parts = split(row.text)
      for (i, p) in parts.enumerated() {
        b.append(p.text.lowercased())
        times.append(row.start + (row.end - row.start) * Double(i) / Double(parts.count))
      }
    }
    guard !a.isEmpty, !b.isEmpty, a.count <= 3500, b.count <= 3500 else {
      throw KaraokeAlignment.Failure.uncertain
    }
    var path = [UInt8](repeating: 0, count: a.count * b.count)
    var prev = [Int](repeating: 0, count: b.count + 1)
    for i in a.indices {
      try Task.checkCancellation()
      var row = [Int](repeating: 0, count: b.count + 1)
      for j in b.indices {
        if a[i] == b[j] {
          row[j + 1] = prev[j] + 1
        } else if prev[j + 1] > row[j] {
          row[j + 1] = prev[j + 1]
          path[i * b.count + j] = 1
        } else {
          row[j + 1] = row[j]
          path[i * b.count + j] = 2
        }
      }
      prev = row
    }
    var i = a.count
    var j = b.count
    var hits = [Int: Double]()
    while i > 0 && j > 0 {
      switch path[(i - 1) * b.count + j - 1] {
      case 1: i -= 1
      case 2: j -= 1
      default:
        i -= 1
        j -= 1
        hits[i] = times[j]
      }
    }
    guard hits.count * 2 >= a.count else { throw KaraokeAlignment.Failure.uncertain }
    var cursor = 0
    return try words.map { line in
      defer { cursor += line.count }
      guard let first = line.indices.first(where: { hits[cursor + $0] != nil }),
        let t = hits[cursor + first]
      else { throw KaraokeAlignment.Failure.uncertain }
      return max(0, t - Double(first) * 300)
    }
  }

  static func run(
    _ original: Reply.Lyrics, voice: URL, model: URL, draft: [KaraokeDraftLine]?,
    progress: @Sendable (Double) -> Void
  ) async throws -> KaraokeAlignment.Preview {
    let source = SingingLine.lines(original)
    let offset = original.offset ?? 0
    guard !source.isEmpty, source.count <= 1500, offset.isFinite, abs(offset) < 600000,
      source.reduce(0, { $0 + $1.text.utf8.count }) < 60000
    else { throw KaraokeAlignment.Failure.tooLong }
    let starts =
      try draft.map { try anchors(source, $0) }
      ?? source.compactMap { $0.start.map { $0 - offset } }
    let samples = try await KaraokeAcoustics.decode(voice)
    let duration = Double(samples.count) / 16
    guard starts.count == source.count,
      starts.allSatisfy({ $0.isFinite && $0 >= -1500 && $0 < duration }),
      zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 })
    else { throw KaraokeAlignment.Failure.uncertain }
    try KaraokeDraft.check()
    let network = try QwenNetwork(model)
    var output = original.line ?? []
    // Retain every original line when only some words can be aligned. Untimed
    // lyrics still need the reviewed Whisper line estimates for scrolling.
    if draft != nil {
      for (line, start) in zip(source, starts) {
        output[line.id].start = start + offset
        output[line.id].end = nil
      }
    }
    var cueLines = original.cueLine ?? []
    var changes = [Int]()
    var i = 0
    var lastEnd = -Double.infinity
    while i < source.count {
      try KaraokeDraft.check()
      let from = max(0, starts[i] - 1800)
      var end = i + 1
      while end < source.count && starts[end] - from < 17700 { end += 1 }
      let to = min(
        duration, from + 29800, end < source.count ? starts[end] + 800 : starts[end - 1] + 12000)
      let words = source[i..<end].map { split($0.text) }
      let flat = words.flatMap { $0 }
      let tokens = try flat.map { try network.tokens($0.text) }
      let left = Int(from * 16)
      let right = Int(to * 16)
      var times = [Int]()
      if right - left >= 1600 && !flat.isEmpty {
        do {
          times = try autoreleasepool {
            try network.times(Array(samples[left..<right]), words: tokens)
          }
        } catch QwenNetwork.Failure.overflow { /* Leave dense sections untouched. */
        } catch QwenNetwork.Failure.unreliable { /* Keep original lines. */  }
      }
      if times.count == 2 * flat.count {
        var index = 0
        for line in i..<end {
          let current = source[line]
          let parts = words[line - i]
          defer { index += parts.count * 2 }
          guard !parts.isEmpty else { continue }
          let next = line + 1 < source.count ? starts[line + 1] : duration
          let first = from + Double(times[index])
          guard abs(first - starts[line]) < (draft == nil ? 2500 : 4000),
            first >= lastEnd, line == 0 || first > starts[line - 1]
          else { continue }
          var cues = [Reply.Cue]()
          for (n, part) in parts.enumerated() {
            let at = index + n * 2
            let start = from + Double(times[at])
            let limit = n + 1 < parts.count ? from + Double(times[at + 2]) : next
            let stop = min(to, limit, max(start + 60, from + Double(times[at + 1])))
            guard start < stop, start < next, start >= first, stop <= duration else { break }
            cues.append(
              .init(
                start: start + offset, end: stop + offset, byteStart: part.first, byteEnd: part.last
              ))
          }
          guard cues.count == parts.count, let stop = cues.last?.end else { continue }
          let pos = cueLines.firstIndex { $0.index == current.id }
          let update = Reply.CueLine(
            index: current.id, agentId: pos.flatMap { cueLines[$0].agentId },
            value: current.text, start: first + offset, end: stop, cue: cues)
          if let pos { cueLines[pos] = update } else { cueLines.append(update) }
          output[current.id].start = first + offset
          output[current.id].end = stop
          lastEnd = stop - offset
          changes.append(line)
        }
      }
      i = end
      progress(Double(i) / Double(source.count))
    }
    try KaraokeDraft.check()
    guard !changes.isEmpty else { throw KaraokeAlignment.Failure.uncertain }
    var result = original
    result.line = output
    result.cueLine = cueLines
    return .init(lyrics: result, changedLines: changes.count == source.count ? [] : changes)
  }
}
