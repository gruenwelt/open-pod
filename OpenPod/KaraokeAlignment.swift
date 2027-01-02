import Foundation

// Align the supplied text against frame probabilities. No original timestamps
// participate in the search, even when retiming an already-synced recording.
enum KaraokeAlignment {
  enum Failure: Error { case unsupported, tooLong, uncertain }
  struct Result {
    let lyrics: Reply.Lyrics
    let strength: Double
    let weak: Double
    let words: Int
    // Conservative rejection for weak vocal evidence and mismatched text.
    var reliable: Bool { strength >= 0.47 && weak <= 0.22 }
  }
  private struct Word {
    let line: Int
    let first: Int
    let last: Int
    let range: Range<Int>
  }
  private static let alphabet = Array("-|ETAONIHSRDLUMWCFGYPBVK'XJQZ".utf8)
  private static let table = Dictionary(
    uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })
  private static func tokenize(_ lines: [SingingLine]) throws -> ([Word], [Int]) {
    guard lines.count <= 2000, lines.reduce(0, { $0 + $1.text.utf8.count }) < 60000 else {
      throw Failure.tooLong
    }
    var tokens = [Int]()
    var words = [Word]()
    var unsupported = 0
    for (i, line) in lines.enumerated() {
      let text = line.text
      for part in text.split(whereSeparator: \.isWhitespace) {
        let plain = String(part).replacingOccurrences(of: "’", with: "'")
          .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US")).uppercased()
        let labels = plain.utf8.compactMap { table[$0] }.filter { $0 > 1 }
        if !labels.contains(where: { $0 != 24 }) {
          if plain.contains(where: { $0.isLetter || $0.isNumber }) { unsupported += 1 }
          continue
        }
        if !tokens.isEmpty { tokens.append(1) }
        let start = tokens.count
        tokens += labels
        let first = text.utf8.distance(from: text.utf8.startIndex, to: part.startIndex)
        words.append(
          Word(
            line: i, first: first, last: first + part.utf8.count - 1, range: start..<tokens.count))
      }
    }
    guard words.count >= 5, unsupported * 10 <= words.count else { throw Failure.unsupported }
    return (words, tokens)
  }
  static func align(_ original: Reply.Lyrics, _ scores: [Float]) throws -> Result {
    let lines = SingingLine.lines(original)
    let (words, tokens) = try tokenize(lines)
    let frames = scores.count / 29
    let count = tokens.count * 2 + 1
    guard frames > tokens.count, frames <= 30100, count < 22000, frames * count <= 240_000_000
    else { throw Failure.tooLong }
    var states = [Int](repeating: 0, count: count)
    for i in tokens.indices { states[2 * i + 1] = tokens[i] }
    let skips = states.indices.map { $0 > 1 && states[$0] != 0 && states[$0] != states[$0 - 2] }
    // Two bits per cell keep the traceback below 60 MB on long songs.
    let stride = (count + 3) / 4
    var path = [UInt8](repeating: 0, count: frames * stride)
    var a = [Float](repeating: -1e30, count: count)
    var b = a
    a[0] = 0
    for t in 0..<frames {
      if t % 64 == 0 { try Task.checkCancellation() }
      let row = t * 29
      let blank = max(-3, scores[row])
      let limit = min(count, 2 * t + 2)
      var packed: UInt8 = 0
      for s in 0..<limit {
        var best = a[s]
        var delta: UInt8 = 0
        if s > 0 && a[s - 1] > best {
          best = a[s - 1]
          delta = 1
        }
        if skips[s] && a[s - 2] > best {
          best = a[s - 2]
          delta = 2
        }
        let symbol = states[s]
        let value = symbol == 0 ? blank : max(symbol == 1 ? -2 : -10, scores[row + symbol])
        b[s] = best + value
        packed |= delta << ((s & 3) * 2)
        if (s & 3) == 3 || s == limit - 1 {
          path[t * stride + s / 4] = packed
          packed = 0
        }
      }
      swap(&a, &b)
    }
    var state = a[count - 1] > a[count - 2] ? count - 1 : count - 2
    guard a[state] > -1e20 else { throw Failure.uncertain }
    var starts = [Int](repeating: frames, count: tokens.count)
    var ends = [Int](repeating: 0, count: tokens.count)
    var evidence = [Float](repeating: 0, count: tokens.count)
    for t in (0..<frames).reversed() {
      if state % 2 == 1 {
        let k = state / 2
        starts[k] = t
        ends[k] = max(ends[k], t + 1)
        evidence[k] = max(evidence[k], exp(scores[t * 29 + tokens[k]]))
      }
      state -= Int((path[t * stride + state / 4] >> ((state & 3) * 2)) & 3)
    }
    var cues = [[Reply.Cue]](repeating: [], count: lines.count)
    var weights = [Double]()
    for (i, word) in words.enumerated() {
      let start = starts[word.range.lowerBound]
      let last = ends[word.range.upperBound - 1]
      let next = i + 1 < words.count ? starts[words[i + 1].range.lowerBound] : frames
      guard start < last, last <= next else { throw Failure.uncertain }
      let end = min(next, max(start + 5, last + 5))
      cues[word.line].append(
        .init(
          start: Double(start) * 20, end: Double(end) * 20, byteStart: word.first,
          byteEnd: word.last))
      weights.append(Double(evidence[word.range].reduce(0, +)) / Double(word.range.count))
    }
    var output = Reply.Lyrics(
      kind: original.kind, cueLine: [], agents: original.agents, line: [], offset: 0)
    let roles = Dictionary(grouping: original.cueLine ?? [], by: \.index)
    for i in lines.indices {
      let line = lines[i]
      guard let start = cues[i].first?.start, let end = cues[i].last?.end else {
        throw Failure.unsupported
      }
      output.line?.append(.init(value: line.text, start: start, end: end))
      output.cueLine?.append(
        .init(
          index: i, agentId: roles[line.id]?.first?.agentId, value: line.text, start: start,
          end: end, cue: cues[i]))
    }
    return Result(
      lyrics: output, strength: weights.reduce(0, +) / Double(words.count),
      weak: Double(weights.filter { $0 < 0.15 }.count) / Double(words.count), words: words.count)
  }
}
