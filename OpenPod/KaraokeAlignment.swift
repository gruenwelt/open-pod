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
    let strongLines: Set<Int>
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
    // A weak word disqualifies its line from a partial replacement.
    let grouped = Dictionary(grouping: words.indices, by: { words[$0].line })
    let strongLines = Set(
      grouped.compactMap { line, indices -> Int? in
        let values = indices.map { weights[$0] }
        guard values.count >= 2, values.allSatisfy({ $0 >= 0.15 }),
          values.reduce(0, +) / Double(values.count) >= 0.47
        else { return nil }
        return line
      })
    return Result(
      lyrics: output, strength: weights.reduce(0, +) / Double(words.count),
      weak: Double(weights.filter { $0 < 0.15 }.count) / Double(words.count), words: words.count,
      strongLines: strongLines)
  }
}

// Keep full alignment independent of supplied timestamps. Only a rejected
// whole-song match may use existing line times as a fallback.
extension KaraokeAlignment {
  struct Preview {
    let lyrics: Reply.Lyrics
    let changedLines: [Int]  // Visible line indices. Empty for a complete match.
  }
  static func preview(_ original: Reply.Lyrics, _ scores: [Float]) throws -> Preview {
    let whole = try align(original, scores)
    if whole.reliable { return Preview(lyrics: whole.lyrics, changedLines: []) }
    let source = SingingLine.lines(original)
    let offset = original.offset ?? 0
    let frames = scores.count / 29
    let starts = source.compactMap { $0.start.map { $0 - offset } }
    guard starts.count == source.count, starts.contains(where: { $0 > 0 }),
      starts.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < Double(frames) * 20 }),
      zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 })
    else { throw Failure.uncertain }

    let reference = SingingLine.lines(whole.lyrics)
    var lines = original.line ?? []
    var cueLines = original.cueLine ?? []
    let positions = Dictionary(grouping: cueLines.indices, by: { cueLines[$0].index })
    var changed = [Int]()
    var previousEnd = -Double.infinity
    // Reuse the same 20 ms frames, with a little context at each boundary.
    for i in stride(from: 0, to: source.count, by: 4) {
      try Task.checkCancellation()
      let end = min(i + 4, source.count)
      let from = max(0, Int(starts[i] / 20) - 30)
      let to = min(
        frames, end == source.count ? Int(starts[end - 1] / 20) + 600 : Int(starts[end] / 20) + 15)
      let slice = Reply.Lyrics(line: source[i..<end].map { .init(value: $0.text) })
      let section: Result
      do { section = try align(slice, Array(scores[from * 29..<to * 29])) } catch is Failure {
        continue
      }
      guard section.reliable else { continue }
      let candidates = SingingLine.lines(section.lyrics)
      for j in i..<end where section.strongLines.contains(j - i) && whole.strongLines.contains(j) {
        let line = source[j]
        let places = positions[line.id] ?? []
        guard places.count <= 1, let start = line.start else { continue }
        let before = j == 0 ? -Double.infinity : (source[j - 1].end ?? source[j - 1].start ?? 0)
        let after = j + 1 < source.count ? starts[j + 1] + offset : Double(frames) * 20 + offset
        guard
          let replacement = correctedLine(
            line, candidates[j - i], reference[j],
            shift: Double(from) * 20 + offset, offset: offset, lower: max(before, previousEnd),
            upper: after),
          let first = replacement.first?.start, let last = replacement.last?.end,
          abs(first - start) <= 500
        else { continue }
        var updated =
          places.first.map { cueLines[$0] } ?? Reply.CueLine(index: line.id, value: line.text)
        updated.start = first
        updated.end = last
        updated.cue = replacement
        lines[line.id].start = first
        lines[line.id].end = last
        if let position = places.first {
          cueLines[position] = updated
        } else {
          cueLines.append(updated)
        }
        previousEnd = last
        changed.append(j)
      }
    }
    try Task.checkCancellation()
    guard !changed.isEmpty else { throw Failure.uncertain }
    var result = original
    result.line = lines
    result.cueLine = cueLines
    return Preview(lyrics: result, changedLines: changed)
  }

  private static func correctedLine(
    _ original: SingingLine, _ section: SingingLine, _ whole: SingingLine,
    shift: Double, offset: Double, lower: Double, upper: Double
  ) -> [Reply.Cue]? {
    // Don't guess how to merge syllables, overlapping voices, or differing word boundaries.
    let words = original.cues
    guard section.cues.count == whole.cues.count, words.isEmpty || words.count == section.cues.count
    else { return nil }
    var proposed = [Reply.Cue]()
    var meaningful = words.isEmpty
    for (i, candidate) in section.cues.enumerated() {
      guard let start = candidate.start, let end = candidate.end, let global = whole.cues[i].start,
        abs(start + shift - global - offset) <= 200
      else { return nil }
      var cue = candidate
      if !words.isEmpty {
        cue = words[i]
        guard cue.byteStart == candidate.byteStart, cue.byteEnd == candidate.byteEnd,
          let old = cue.start, abs(start + shift - old) <= 500
        else { return nil }
        if abs(start + shift - old) >= 80 { meaningful = true }
      }
      cue.start = start + shift
      cue.end = end + shift
      proposed.append(cue)
    }
    guard meaningful, let first = proposed.first?.start, first >= lower else { return nil }
    for i in proposed.indices {
      guard let start = proposed[i].start, let end = proposed[i].end else { return nil }
      let limit = i + 1 < proposed.count ? proposed[i + 1].start ?? upper : upper
      // Preserve the tail of sustained words without overlapping a later cue.
      let finish = !words.isEmpty ? (words[i].end ?? end) : end
      let stop = min(limit, max(end, finish))
      guard stop > start else { return nil }
      proposed[i].end = stop
    }
    return proposed
  }
}
