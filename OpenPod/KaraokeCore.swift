import Foundation

enum Singer: String, CaseIterable {
    case a = "A", b = "B", both = "A+B"
}

struct SingingLine: Identifiable {
    let id: Int
    let text: String
    let start: Double?
    let end: Double?
    let part: Singer
    let cues: [Reply.Cue]

    // OpenSubsonic v2 offsets are inclusive UTF-8 bytes, not character indices.
    func highlight(at ms: Double) -> Range<String.Index>? {
        guard let cue = cues.last(where: { ($0.start ?? .infinity) <= ms }),
              ms < (cue.end ?? end ?? .infinity),
              let first = cue.byteStart, let last = cue.byteEnd,
              first >= 0, last >= first, last < text.utf8.count else { return nil }
        let bytes = text.utf8
        guard let a = String.Index(bytes.index(bytes.startIndex,offsetBy:first),within:text),
              let b = String.Index(bytes.index(bytes.startIndex,offsetBy:last+1),within:text) else { return nil }
        return a..<b
    }

    static func lines(_ lyrics: Reply.Lyrics) -> [Self] {
        let cues = lyrics.cueLine ?? []
        let byIndex = Dictionary(grouping:cues,by:\.index)
        var ids = [String]()
        for agent in (lyrics.agents ?? []) where agent.role == "main" { ids.append(agent.id) }
        for id in cues.compactMap(\.agentId) where !ids.contains(id) { ids.append(id) }
        var result = [Self]()
        for (index,line) in (lyrics.line ?? []).enumerated() {
            let cue = byIndex[index]?.first
            let text = cue?.value ?? line.value
            guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { continue }
            let part: Singer
            if ids.count > 1, let id = cue?.agentId, let position = ids.firstIndex(of:id) {
                part = position == 0 ? .a : position == 1 ? .b : .both
            } else {
                part = result.count.isMultiple(of:2) ? .a : .b
            }
            result.append(Self(id:index,text:text,start:cue?.start ?? line.start,
                               end:cue?.end ?? line.end,part:part,cues:cue?.cue ?? []))
        }
        return result
    }

    static func current(_ lines:[Self], at ms:Double) -> Int? {
        lines.lastIndex { ($0.start ?? .infinity) <= ms }
    }
}

struct VocalReading {
    var level = 0.0
    var frequency = 0.0
    var note: String {
        guard frequency > 0 else { return "–" }
        let n = Int((69 + 12 * log2(frequency / 440)).rounded())
        return ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"][n % 12] + String(n / 12 - 1)
    }

    // Downsample a short window, then use a normalized difference to find the
    // first reliable period. Reject quiet frames and unpitched consonants.
    static func measure(_ values:[Float], rate:Double) -> Self {
        guard rate >= 8000, values.count > 32 else { return Self() }
        var power: Float = 0
        for v in values { power += v * v }
        let rms = sqrt(Double(power) / Double(values.count))
        guard rms.isFinite else { return Self() }
        var reading = Self(level:max(0,min(1,(20 * log10(max(1e-6,rms)) + 55) / 55)))
        guard rms > 0.006 else { return reading }
        let step = max(1,Int(rate/11025))
        var signal = [Float]()
        for i in stride(from:0,through:values.count-step,by:step) {
            var sum:Float = 0
            for j in i..<(i+step) { sum += values[j] }
            signal.append(sum/Float(step))
        }
        let hz = rate / Double(step)
        let limit = min(Int(hz / 70),signal.count/2)
        let first = Int(hz/1000)
        guard first+2 < limit else { return reading }
        var total:Float = 0, previous: Float = 1
        for lag in 1...limit {
            var diff:Float = 0
            for i in 0..<limit {
                let v = signal[i] - signal[i+lag]
                diff += v*v
            }
            total += diff
            let normalized = total > 0 ? diff * Float(lag) / total : 1
            if lag > first, previous < 0.16, normalized > previous {
                reading.frequency = hz/Double(lag-1)
                break
            }
            previous = normalized
        }
        return reading
    }
}

struct SingingScore {
    private(set) var totals = [0.0,0.0]
    private(set) var samples = [0,0]
    private var lastBin = -1
    private(set) var hits = [0,0]
    private(set) var streak = [0,0]
    private(set) var best = [0,0]
    func accuracy(_ channel:Int)->Int? {
        guard percent(channel) != nil else {return nil}
        return Int((100 * Double(hits[channel]) / Double(samples[channel])).rounded())
    }
    mutating func record(bin:Int, target:Double, voices:[VocalReading], part:Singer, split:Bool) {
        guard bin >= 0, bin != lastBin, target.isFinite, (65...1100).contains(target),
              voices.count >= (split ? 2 : 1) else { return }
        if bin != lastBin+1 { streak = [0,0] }
        lastBin = bin
        for channel in 0..<(split ? 2 : 1) {
            if split && ((channel == 0 && part == .b) || (channel == 1 && part == .a)) { continue }
            samples[channel] += 1
            let hz = voices[channel].frequency
            guard hz.isFinite, hz > 0 else { streak[channel] = 0; continue }
            let octaves = log2(hz / target)
            let cents = abs(octaves-octaves.rounded()) * 1200
            if cents <= 50 {
                hits[channel] += 1
                streak[channel] += 1
                best[channel] = max(best[channel],streak[channel])
            } else { streak[channel] = 0 }
            totals[channel] += max(0,min(100,125-cents))
        }
    }
    func summary(split:Bool) -> String {
        if split {
            guard percent(0) != nil || percent(1) != nil else { return "" }
            return [0,1].map { i in
                (i == 0 ? "A  " : "B  ") + (percent(i).map { "\($0)%" } ?? "–")
            }.joined(separator:"    ")
        }
        return percent(0).map { "\($0)%" } ?? ""
    }
    func percent(_ channel:Int) -> Int? {
        guard samples.indices.contains(channel),samples[channel] >= 5 else { return nil }
        return Int((totals[channel]/Double(samples[channel])).rounded())
    }
}

extension Reply.LyricsList {
    var singingVersion:Reply.Lyrics? {
        let main = (structuredLyrics ?? []).filter { $0.kind == nil || $0.kind == "main" }
        let enhanced = main.filter { $0.cueLine?.isEmpty == false }
        return Reply.LyricsList(structuredLyrics:enhanced).preferred ??
            Reply.LyricsList(structuredLyrics:main).preferred
    }
}
