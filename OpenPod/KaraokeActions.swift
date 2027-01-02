import AVFoundation
import SwiftUI

struct KaraokeAction: Identifiable {
  let id = UUID()
  let song: Record
  let timing: Bool
  let ready: Bool
  let timed: Bool
  var draft = false
  var selected = Set<Int>()
  var confirmedPlan = false

  // The list badge may be stale. Use the actual pair found when the sheet opens.
  func requiredModels(hasPair: Bool, qwen: Bool = false, anchors: Bool = true)
    -> [KaraokeModelAsset]
  {
    var models: [KaraokeModelAsset] = []
    if !hasPair { models.append(.vocals) }
    if draft || (timing && qwen && !anchors) { models.append(.turbo) }
    if timing { models.append(qwen ? .qwen : .timing) }
    return models
  }
}

struct KaraokeActionView: View {
  let request: KaraokeAction
  let server: Server
  var transcriber = KaraokeTranscriber()
  let pause: () -> Void
  let play: () -> Void
  let refresh: () -> Void
  var advance: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scene
  @State private var task: Task<Void, Never>?
  @State private var status: LocalizedStringKey = "Preparing AI model"
  @State private var progress: Double?
  @State private var finished: LocalizedStringKey?
  @State private var preview: KaraokeAlignment.Preview?
  @State private var voice: URL?
  @ObservedObject private var downloads = KaraokeDownloads.shared
  @State private var hasPair: Bool?
  @AppStorage("karaokeTimingPreference") private var timingPreference = "auto"
  @AppStorage("karaokeASRLanguage") private var language = "auto"
  @State private var draft: [KaraokeDraftLine] = []
  @State private var anchors = true
  @State private var replacing = false
  @State private var saveAlert = false
  @State private var needsMultilingual = false
  @State private var saveError = false
  private var qwen: Bool {
    timingPreference == "qwen" || (timingPreference == "auto" && needsMultilingual)
  }
  @State private var heatStopped = false
  private var missing: [KaraokeModelAsset] {
    request.requiredModels(hasPair: hasPair == true, qwen: qwen, anchors: anchors).filter {
      downloads.states[$0] != .ready
    }
  }
  @State private var saving = false
  private var song: Record { request.song }
  private var title: LocalizedStringKey {
    if request.draft { return "Generate lyrics" }
    if request.timing { return request.timed ? "Redo word timing" : "Generate word timing" }
    return (hasPair ?? request.ready) ? "Backing track" : "Remove vocals"
  }
  private var canTime: Bool {
    if #available(iOS 18, *) { return true }
    return false
  }
  private var syncEnabled: Bool { KaraokeFolder.options(server)?.lyrics == true }
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          Image(
            systemName: request.draft
              ? "text.badge.plus" : request.timing ? "clock.fill" : "mic.slash.fill"
          )
          .font(.largeTitle).foregroundStyle(.mint)
          Text(song.label).font(.title2.bold())
          if let finished {
            Text(finished)
          } else if task != nil {
            Text(status)
            if let progress { ProgressView(value: progress) } else { ProgressView() }
          } else if !draft.isEmpty, let voice {
            DraftEditor(rows: $draft, url: voice, pause: pause)
            Text(
              "Review the draft before saving. Line times are approximate. Use the clock for word timing."
            )
            .font(.footnote)
            syncNotice
            if saveError {
              Text("Couldn’t save lyrics. Check the draft and try again.").foregroundStyle(.orange)
            }
            actionButton("Save lyrics") { saveAlert = true }
              .disabled(
                draft.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
              )
              .alert("Save lyrics?", isPresented: $saveAlert) {
                Button("Cancel", role: .cancel) {}
                Button("Save lyrics") { saveDraft() }
              } message: {
                Text(
                  replacing
                    ? "This replaces the karaoke copy and its timings. Navidrome stays unchanged."
                    : "Save this draft for karaoke? Navidrome stays unchanged.")
              }
          } else if let preview, let voice {
            TimingPreview(
              lines: SingingLine.lines(preview.lyrics), url: voice, pause: pause,
              changes: preview.changedLines, offset: preview.lyrics.offset ?? 0)
            Text("Check the highlighted words before saving. Your Navidrome lyrics stay unchanged.")
              .font(.footnote)
            syncNotice
            actionButton("Use these timings") { save(preview) }
          } else if server.isDemo {
            Text("Connect your own server")
          } else if (request.timing || request.draft) && !canTime {
            Text("Lyric generation and word timing require iOS 18 or later.")
          } else if hasPair == nil {
            ProgressView()
          } else if !request.timing && !request.draft && hasPair == true {
            Text("A backing track is already available.")
            actionButton("Play") {
              dismiss()
              play()
            }
          } else if (song.duration ?? 0) > 600 {
            Text("Choose a song up to ten minutes long.")
          } else {
            if request.timing {
              if !request.selected.isEmpty { Text("Changes apply only to the selected lines.") }
              KaraokeTimingPicker(selection: $timingPreference)
              if qwen {
                Text(
                  "Qwen matches your existing words to isolated vocals. Check the result before saving."
                )
                if !anchors {
                  Text("Whisper will first estimate line positions. Your original words are kept.")
                  KaraokeLanguagePicker(language: $language)
                }
                if hasPair == false {
                  Text("A backing track and isolated vocals will be created first.")
                }
              } else if hasPair == true {
                Text(
                  "Use the existing vocal track to time the English lyrics. The backing track will stay unchanged."
                )
              } else {
                Text(
                  "Word timing needs isolated vocals. Create a backing track and isolated vocals first, then time the English lyrics?"
                )
              }
            }
            if request.draft {
              KaraokeLanguagePicker(language: $language)
              Text(
                hasPair == true
                  ? "Use the existing isolated vocals to draft lyrics on this iPhone?"
                  : "Create a backing track and isolated vocals first, then draft lyrics on this iPhone?"
              )
              Text("First use may take a minute. Keep this screen open.").font(.footnote)
              if replacing {
                Text(
                  "This song already has lyrics. Review the draft before replacing your karaoke copy."
                ).font(.footnote).foregroundStyle(.orange)
              }
            }
            if !missing.isEmpty {
              MissingKaraokeModel(assets: missing)
              NavigationLink {
                KaraokeModelSettings()
              } label: {
                Label("AI models", systemImage: "arrow.down.circle")
              }.buttonStyle(.bordered)
            } else {
              if request.timing {
                syncNotice
              } else if !request.draft {
                Text("Remove vocals from this song?")
              }
              if hasPair == false {
                VocalRemovalNotice().font(.footnote).foregroundStyle(.secondary)
              }
              actionButton(
                request.draft && hasPair == false
                  ? "Remove vocals and draft lyrics"
                  : request.timing && hasPair == false ? "Remove vocals and time lyrics" : title
              ) { start(createPair: hasPair == false) }
            }
          }
        }.multilineTextAlignment(.center).padding(24)
      }
      .navigationTitle(title).keepNavigationBarVisible()
      .toolbar {
        ToolbarItem(placement: finished == nil ? .cancellationAction : .confirmationAction) {
          Button(finished == nil ? "Cancel" : "Done") {
            task?.cancel()
            dismiss()
          }.disabled(saving).accessibilityIdentifier("CloseKaraokeAction")
        }
      }
    }
    .task {
      guard !server.isDemo, !(request.timing || request.draft) || canTime else { return }
      let found = await existingPair() != nil
      if request.draft || request.timing {
        let saved = await KaraokeFolder.shared.opened(song, server: server)
        var current = saved
        if current == nil { current = await KaraokeFiles.lyrics(song, server: server) }
        replacing = KaraokeFiles.Availability(current) != .missing
        if #available(iOS 18, *), request.timing, let current {
          anchors = QwenTiming.hasAnchors(current)
          needsMultilingual = (try? KaraokeTiming.validate(current)) == nil
        }
      }
      for asset in request.requiredModels(hasPair: found, qwen: qwen, anchors: anchors) {
        await downloads.check(asset)
      }
      if !Task.isCancelled {
        hasPair = found
        if request.confirmedPlan && ((song.duration ?? 0) <= 600) && missing.isEmpty
          && (!request.ready || found) && !(request.draft && replacing)
        {
          if !request.timing && !request.draft && found {
            advance?()
          } else {
            start(createPair: !found)
          }
        }
      }
    }
    .task(id: qwen) {
      guard hasPair != nil, request.timing, canTime, !server.isDemo else { return }
      await downloads.check(qwen ? .qwen : .timing)
      if qwen && !anchors { await downloads.check(.turbo) }
    }
    .onReceive(
      NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
    ) { _ in
      if KaraokeDraft.hot && !saving && task != nil {
        heatStopped = true
        task?.cancel()
        Task { await transcriber.release() }
      }
    }
    .interactiveDismissDisabled(task != nil || !draft.isEmpty)
    .onDisappear { task?.cancel() }
    .onChange(of: scene) { _, phase in
      if phase == .background && !saving { task?.cancel() }
    }
  }
  private var syncNotice: some View {
    Text(
      syncEnabled
        ? (request.draft
          ? "Saved lyrics sync to your selected folder."
          : "Accepted timings sync to your selected folder.")
        : "Saved on this iPhone. To sync, enable Lyrics & timestamps in Settings → Karaoke → Save folder & sync."
    )
    .font(.footnote).foregroundStyle(.secondary)
  }
  private func actionButton(_ label: LocalizedStringKey, action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      Text(label).fontWeight(.semibold).frame(maxWidth: .infinity).foregroundStyle(.black)
    }
    .buttonStyle(.borderedProminent).tint(.mint).controlSize(.large).accessibilityIdentifier(
      "ConfirmKaraokeAction")
  }
  private func saveDraft() {
    saveError = false
    do {
      let lyrics = try KaraokeDraft.lyrics(draft)
      save(.init(lyrics: lyrics, changedLines: []))
    } catch { saveError = true }
  }
  private func save(_ result: KaraokeAlignment.Preview) {
    saving = true
    progress = nil
    status = "Saving"
    task = Task {
      defer {
        task = nil
        saving = false
      }
      do {
        switch try await KaraokeFolder.shared.accept(result.lyrics, song: song, server: server) {
        case .local:
          finished =
            request.draft ? "Lyrics saved on this iPhone." : "Word timing saved on this iPhone."
        case .synced:
          finished =
            request.draft
            ? "Lyrics saved on this iPhone and in your folder."
            : "Word timing saved on this iPhone and in your folder."
        case .pending:
          finished = "Saved on this iPhone. Check folder access and use Sync now to retry."
        }
        refresh()
        if !UserDefaults.standard.bool(forKey: KaraokeFolder.failureKey(server)) { advance?() }
      } catch {
        if request.draft { saveError = true } else { finished = "Couldn’t save word timing." }
      }
    }
  }
  private func existingPair() async -> (KaraokeFiles.Pack, URL)? {
    if let hit = KaraokeAI.cached(song, server: server) { return hit }
    return await KaraokeFolder.shared.restore(song, server: server)
  }
  private func start(createPair: Bool) {
    heatStopped = false
    progress = nil
    if request.draft || request.timing { pause() }
    task = Task {
      defer { task = nil }
      do {
        var lyrics: Reply.Lyrics?
        var timingModel: URL?
        try KaraokeDraft.check()
        if request.timing {
          guard #available(iOS 18, *) else { return }
          let raw = await KaraokeFiles.lyrics(song, server: server)
          let saved = await KaraokeFolder.shared.opened(song, server: server)
          // Match the version the singer actually sees, including earlier accepted corrections.
          guard let text = saved ?? raw else { throw KaraokeAlignment.Failure.unsupported }
          if qwen {
            if QwenTiming.hasAnchors(text) != anchors {
              anchors.toggle()
              if !anchors { await downloads.check(.turbo) }
              return
            }
            timingModel = try await KaraokeModelAsset.qwen.local()
          } else {
            try KaraokeTiming.validate(text)
            timingModel = try await KaraokeModelAsset.timing.local()
          }
          lyrics = text
        }
        try Task.checkCancellation()
        var pair = await existingPair()
        if pair == nil {
          // A missing shared file never implies consent to separate audio.
          guard createPair else {
            // The cache disappeared after the user chose timing only. Ask again.
            await downloads.check(.vocals)
            hasPair = false
            return
          }
          await transcriber.release()
          pair = try await KaraokeAI.prepare(song, server: server) { step in
            Task { @MainActor in
              switch step {
              case .source: status = "Loading song"
              case .rendering(let v):
                status = "Removing vocals"
                progress = v
              default: break
              }
            }
          }
          refresh()
          await KaraokeFolder.shared.saveAudio(song, server: server)
        }
        try Task.checkCancellation()
        var landmarks: [KaraokeDraftLine]?
        if request.draft || (request.timing && qwen && !anchors) {
          guard let pair else { throw KaraokeDraft.Failure.noVocals }
          let url = pair.1.appendingPathComponent("voice.m4a")
          status = "Loading Whisper"
          progress = nil
          let rows = try await transcriber.generate(
            url, duration: pair.0.duration, language: language
          ) {
            Task { @MainActor in status = "Generating lyrics" }
          }
          try Task.checkCancellation()
          if request.draft {
            voice = url
            draft = rows
            return
          }
          landmarks = rows
        }
        guard let lyrics, let model = timingModel, let pair, #available(iOS 18, *) else {
          if KaraokeFolder.options(server)?.audio == true
            && UserDefaults.standard.bool(forKey: KaraokeFolder.failureKey(server))
          {
            finished = "Saved on this iPhone. Check folder access and use Sync now to retry."
          } else {
            finished = "Backing track ready."
            advance?()
          }
          return
        }
        progress = nil
        try Task.checkCancellation()
        let url = pair.1.appendingPathComponent("voice.m4a")
        status = "Matching words to vocals"
        let report: @Sendable (Double) -> Void = { fraction in
          Task { @MainActor in progress = fraction }
        }
        let result: KaraokeAlignment.Preview
        if qwen {
          await transcriber.release()
          result = try await QwenTiming.run(
            lyrics, voice: url, model: model, draft: landmarks, progress: report)
        } else {
          result = try await KaraokeTiming.run(lyrics, voice: url, model: model, progress: report)
        }
        try Task.checkCancellation()
        voice = url
        preview = try KaraokeRevision.restrict(result, to: request.selected, original: lyrics)
      } catch {
        if heatStopped || (error as? KaraokeDraft.Failure) == .hot {
          finished = "Your iPhone is warm. Let it cool, then try again."
        } else if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
          finished = "Free up storage and try again."
        } else if Task.isCancelled {
          finished = "Cancelled"
        } else {
          switch error {
          case KaraokeDraft.Failure.noVocals:
            finished = "No usable lyrics were detected. Try choosing the song’s language."
          case KaraokeDraft.Failure.length:
            finished = "These lyrics are too long for this recording."
          case let asset as KaraokeModelAsset:
            await downloads.check(asset)
          case KaraokeAlignment.Failure.unsupported:
            finished =
              "Check that lyrics are available. For other languages, choose Multilingual · Qwen3."
          case KaraokeAlignment.Failure.uncertain:
            finished =
              "The words didn’t match the vocals closely enough. Your timings are unchanged."
          case KaraokeAlignment.Failure.tooLong:
            finished = "These lyrics are too long for this recording."
          default:
            finished =
              "Couldn’t finish processing. Check your connection and free space, then try again."
          }
        }
      }
    }
  }
}

private struct TimingPreview: View {
  let lines: [SingingLine]
  let url: URL
  let pause: () -> Void
  let changes: [Int]
  let offset: Double
  @State private var change = 0
  @State private var audio: AVAudioPlayer?
  @State private var position = 0.0
  @State private var playing = false
  @Environment(\.scenePhase) private var scene
  private var lyricTime: Double { position * 1000 + offset }
  private func review(_ index: Int) {
    guard changes.indices.contains(index), let start = lines[changes[index]].start else { return }
    change = index
    position = max(0, (start - offset) / 1000)
    audio?.currentTime = position
  }
  private var line: Text {
    guard let i = SingingLine.current(lines, at: lyricTime) else {
      return Text(lines.first?.text ?? "")
    }
    let current = lines[i]
    var value = AttributedString(current.text)
    if let word = current.highlight(at: lyricTime), let range = Range(word, in: value) {
      value[range].backgroundColor = Color.mint
      value[range].foregroundColor = Color.black
    }
    return Text(value)
  }
  var body: some View {
    VStack(spacing: 12) {
      if !changes.isEmpty {
        VStack(spacing: 6) {
          Text("Partial word timing").font(.headline).foregroundStyle(.mint)
            .accessibilityIdentifier("PartialTiming")
          LabeledContent("Lines to review", value: String(changes.count))
            .accessibilityIdentifier("ChangedLineCount")
          LabeledContent("Unchanged lines", value: String(lines.count - changes.count))
            .accessibilityIdentifier("KeptLineCount")
        }.font(.subheadline)
        HStack {
          Button {
            review(change - 1)
          } label: {
            Image(systemName: "chevron.backward").frame(width: 44, height: 44)
          }.disabled(change == 0).accessibilityLabel("Previous").accessibilityIdentifier(
            "PreviousChange")
          Spacer()
          let seconds = Int(max(0, (lines[changes[change]].start ?? 0) - offset) / 1000)
          Button {
            review(change)
          } label: {
            Text(
              verbatim: "\(change+1) / \(changes.count)  ·  "
                + String(format: "%d:%02d", seconds / 60, seconds % 60)
            )
            .monospacedDigit().frame(minHeight: 44)
          }.accessibilityIdentifier("ReviewChange")
          Spacer()
          Button {
            review(change + 1)
          } label: {
            Image(systemName: "chevron.forward").frame(width: 44, height: 44)
          }.disabled(change + 1 == changes.count).accessibilityLabel("Next")
            .accessibilityIdentifier("NextChange")
        }.foregroundStyle(.mint).buttonStyle(.plain)
      }
      line.font(.title3.bold()).frame(minHeight: 70)
      if let audio {
        Slider(
          value: Binding(
            get: { position },
            set: {
              position = $0
              audio.currentTime = $0
            }), in: 0...max(1, audio.duration)
        )
        .accessibilityLabel("Playback position")
        Button {
          if playing {
            audio.pause()
            playing = false
          } else {
            pause()
            audio.currentTime = position
            playing = audio.play()
          }
        } label: {
          Label(
            playing ? "Pause" : "Preview vocals", systemImage: playing ? "pause.fill" : "play.fill")
        }.buttonStyle(.bordered)
      } else {
        Text("Preview unavailable").font(.footnote)
      }
    }
    .onAppear {
      audio = try? AVAudioPlayer(contentsOf: url)
      if changes.isEmpty {
        position = max(0, ((lines.first?.start ?? 0) - offset) / 1000 - 0.7)
      } else {
        review(0)
      }
    }
    .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
      if playing, let audio {
        position = audio.currentTime
        playing = audio.isPlaying
      }
    }
    .onChange(of: scene) { _, phase in
      if phase != .active {
        audio?.pause()
        playing = false
      }
    }
    .onDisappear {
      audio?.stop()
      playing = false
    }
  }
}
