import AVFoundation
import SwiftUI

enum KaraokeRevision {
  static func edited(
    _ source: Reply.Lyrics, lines: [SingingLine], texts: [String], times: [Double?],
    duration: Double
  ) throws -> Reply.Lyrics {
    guard lines.count == texts.count, lines.count == times.count, !lines.isEmpty,
      texts.reduce(0, { $0 + $1.utf8.count }) < 60000
    else { throw KaraokeAlignment.Failure.tooLong }
    var output = source
    var prev = -Double.infinity
    let offset = source.offset ?? 0
    for i in lines.indices {
      let item = lines[i]
      let text = texts[i].trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty, output.line?.indices.contains(item.id) == true else {
        throw KaraokeAlignment.Failure.uncertain
      }
      if let time = times[i] {
        guard time.isFinite, time >= prev, time - offset >= -1500,
          duration <= 0 || time - offset < duration * 1000
        else { throw KaraokeAlignment.Failure.uncertain }
        prev = time
      }
      guard text != item.text || times[i] != item.start else { continue }
      output.line?[item.id] = .init(value: text, start: times[i])
      if let k = output.cueLine?.firstIndex(where: { $0.index == item.id }) {
        let agent = output.cueLine?[k].agentId
        output.cueLine?[k] = .init(
          index: item.id, agentId: agent, value: text, start: times[i], cue: [])
      }
    }
    return output
  }
  static func restrict(
    _ result: KaraokeAlignment.Preview, to selection: Set<Int>, original: Reply.Lyrics
  ) throws -> KaraokeAlignment.Preview {
    if selection.isEmpty { return result }
    let before = SingingLine.lines(original)
    let after = SingingLine.lines(result.lyrics)
    guard before.map(\.text) == after.map(\.text) else { throw KaraokeAlignment.Failure.uncertain }
    var output = original
    var cues = original.cueLine ?? []
    var changed = [Int]()
    for i in selection.sorted() where before.indices.contains(i) {
      guard result.changedLines.isEmpty || result.changedLines.contains(i),
        let rawTime = after[i].start,
        let line = result.lyrics.line?[after[i].id],
        let cue = result.lyrics.cueLine?.first(where: { $0.index == after[i].id }),
        cue.cue?.isEmpty == false
      else { continue }
      let diff = (original.offset ?? 0) - (result.lyrics.offset ?? 0)
      let time = rawTime + diff
      let prior = before[..<i].last(where: { $0.start != nil })?.start ?? -.infinity
      let next = before[(i + 1)...].first(where: { $0.start != nil })?.start ?? .infinity
      guard time > prior, time < next else { continue }
      let id = before[i].id
      output.line?[id] = Reply.Line(value: line.value, start: time, end: line.end.map { $0 + diff })
      cues.removeAll { $0.index == id }
      var replacement = cue
      replacement.index = id
      replacement.start = time
      replacement.end = cue.end.map { $0 + diff }
      replacement.cue = cue.cue?.map { part in
        var c = part
        c.start = part.start.map { $0 + diff }
        c.end = part.end.map { $0 + diff }
        return c
      }
      cues.append(replacement)
      changed.append(i)
    }
    guard !changed.isEmpty else { throw KaraokeAlignment.Failure.uncertain }
    output.cueLine = cues.sorted { $0.index < $1.index }
    return .init(lyrics: output, changedLines: changed)
  }
}

struct KaraokeEditor: View {
  let song: Record
  let server: Server
  let pause: () -> Void
  let refresh: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var source: Reply.Lyrics?
  @State private var previous: Reply.Lyrics?
  @State private var lines = [SingingLine]()
  @State private var texts = [String]()
  @State private var times = [Double?]()
  @State private var selection = Set<Int>()
  @State private var action: KaraokeAction?
  @State private var audio = AVPlayer()
  @State private var playing = false
  @State private var loading: Task<Void, Never>?
  @State private var cursor = 0
  @State private var position = 0.0
  @State private var awaiting: Reply.Lyrics?
  @State private var notice: LocalizedStringKey?
  @State private var busy = false
  private var modified: Bool { texts != lines.map(\.text) || times != lines.map(\.start) }
  private func load() async {
    var lyrics = await KaraokeFolder.shared.opened(song, server: server)
    if lyrics == nil { lyrics = await KaraokeFiles.lyrics(song, server: server) }
    guard let lyrics else {
      notice = "Cannot load lyrics."
      return
    }
    source = lyrics
    lines = SingingLine.lines(lyrics)
    texts = lines.map(\.text)
    times = lines.map(\.start)
    previous = await KaraokeFolder.shared.previous(song, server)
    selection = []
  }
  private func stop() {
    loading?.cancel()
    loading = nil
    audio.pause()
    playing = false
  }
  private func play() {
    if playing {
      stop()
      return
    }
    pause()
    guard loading == nil else {
      stop()
      return
    }
    loading = Task {
      do {
        if audio.currentItem == nil {
          let item = try await Media.shared.playbackItem(server, song)
          try Task.checkCancellation()
          audio.replaceCurrentItem(with: item)
          await audio.seek(to: CMTime(seconds: position, preferredTimescale: 1000))
        }
        try Task.checkCancellation()
        audio.play()
        playing = true
        loading = nil
      } catch {
        if !Task.isCancelled {
          loading = nil
          notice = "Couldn’t play this track."
        }
      }
    }
  }
  private func saveRequest() {
    guard let source else { return }
    do {
      awaiting = try KaraokeRevision.edited(
        source, lines: lines, texts: texts, times: times, duration: song.duration ?? 0)
    } catch { notice = "Check the line order and times." }
  }
  private func save(_ lyrics: Reply.Lyrics) {
    stop()
    busy = true
    Task {
      defer { busy = false }
      do {
        let outcome = try await KaraokeFolder.shared.accept(lyrics, song: song, server: server)
        refresh()
        await load()
        if case .pending = outcome {
          notice = "Saved on this iPhone. Check folder access and use Sync now to retry."
        } else {
          notice = "Lyrics saved on this iPhone."
        }
      } catch { notice = "Couldn’t save lyrics. Check the draft and try again." }
    }
  }

  var body: some View {
    NavigationStack {
      VStack {
        if source != nil {
          transport
          ScrollViewReader { proxy in
            List {
              ForEach(lines.indices, id: \.self) { i in
                HStack {
                  Button {
                    if !selection.insert(i).inserted { selection.remove(i) }
                  } label: {
                    Image(systemName: selection.contains(i) ? "checkmark.circle.fill" : "circle")
                      .frame(width: 36, height: 44)
                  }
                  .accessibilityLabel("Select lines").accessibilityValue(Text(texts[i]))
                  .accessibilityAddTraits(selection.contains(i) ? .isSelected : [])
                  Button {
                    cursor = i
                    if let start = times[i] {
                      position = max(0, (start - (source?.offset ?? 0)) / 1000)
                      if audio.currentItem != nil {
                        audio.seek(to: CMTime(seconds: position, preferredTimescale: 1000))
                      }
                    }
                  } label: {
                    Text(
                      verbatim: times[i].map {
                        String(format: "%.1f", ($0 - (source?.offset ?? 0)) / 1000)
                      } ?? "–"
                    ).monospacedDigit().font(.caption).frame(width: 48, height: 44)
                  }
                  if texts.indices.contains(i) {
                    TextField("Lyric line", text: $texts[i], axis: .vertical)
                      .accessibilityIdentifier("EditLine")
                  }
                }.buttonStyle(.borderless).id(i).listRowBackground(
                  cursor == i ? Color.mint.opacity(0.15) : Color.clear)
              }
            }.listStyle(.plain).scrollDismissesKeyboard(.immediately)
              .onChange(of: cursor) { _, i in
                if i < lines.count { proxy.scrollTo(i, anchor: .center) }
              }
          }
          if !selection.isEmpty {
            if modified { Text("Please save your edits first.").font(.caption) }
            Button("Retry selected lines") {
              stop()
              action = KaraokeAction(
                song: song, timing: true, ready: false, timed: true, selected: selection)
            }.buttonStyle(.bordered).disabled(modified)
          }
        } else if notice == nil {
          ProgressView()
        }
        if let notice { Text(notice).font(.footnote).padding(.horizontal) }
      }.disabled(busy).navigationTitle("Edit lyrics").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Done") { dismiss() }.disabled(busy)
          }
          ToolbarItem(placement: .primaryAction) {
            Menu {
              Button("Undo last edit") { awaiting = previous }.disabled(previous == nil)
                .accessibilityIdentifier("UndoEdit")
              Button("Restore from Navidrome") {
                busy = true
                Task {
                  defer { busy = false }
                  if !Options.enabled("localPlayback"),
                    let original = try? await KaraokeFiles.onlineLyrics(song, server: server),
                    KaraokeFiles.Availability(original) != .missing
                  {
                    awaiting = original
                  } else {
                    notice = "Cannot load lyrics."
                  }
                }
              }.disabled(Options.enabled("localPlayback"))
            } label: {
              Image(systemName: "ellipsis.circle")
            }.disabled(busy).accessibilityLabel("More options").accessibilityIdentifier(
              "EditorOptions")
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") { saveRequest() }.disabled(!modified || busy).accessibilityIdentifier(
              "SaveEdit")
          }
        }
    }.task { await load() }
      .onReceive(Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()) { _ in
        if playing {
          if audio.currentItem?.status == .failed {
            stop()
            notice = "Couldn’t play this track."
          } else if audio.currentTime().seconds.isFinite {
            position = audio.currentTime().seconds
          }
          if audio.timeControlStatus == .paused { playing = false }
        }
      }
      .onDisappear {
        stop()
        audio.replaceCurrentItem(with: nil)
      }
      .onChange(of: phase) { _, v in if v != .active { stop() } }
      .interactiveDismissDisabled(busy || modified)
      .alert(
        "Save changes?",
        isPresented: Binding(get: { awaiting != nil }, set: { if !$0 { awaiting = nil } }),
        presenting: awaiting
      ) { value in
        Button("Save") { save(value) }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("Your changes will replace the karaoke copy.")
      }
      .sheet(item: $action, onDismiss: { Task { await load() } }) { request in
        KaraokeActionView(
          request: request, server: server, pause: pause, play: {}, refresh: refresh)
      }
  }
  private var transport: some View {
    VStack {
      Text("Tap as each line begins.").font(.caption)
      HStack {
        Button(action: play) {
          Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
        }.accessibilityLabel(playing ? "Pause" : "Play")
        Text(verbatim: String(format: "%.1f", position)).monospacedDigit()
        Button("Tap to sync") {
          let value = audio.currentTime().seconds
          if value.isFinite && times.indices.contains(cursor) {
            times[cursor] = value * 1000 + (source?.offset ?? 0)
            cursor += 1
          }
        }.buttonStyle(.borderedProminent).disabled(!playing || cursor >= times.count)
        Button {
          cursor = 0
          position = 0
          audio.seek(to: .zero)
        } label: {
          Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
        }.accessibilityLabel("Start over")
      }
    }
  }
}
