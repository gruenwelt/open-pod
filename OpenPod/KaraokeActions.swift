import AVFoundation
import SwiftUI

struct KaraokeAction: Identifiable {
  let id = UUID()
  let song: Record
  let timing: Bool
  let ready: Bool
  let timed: Bool
}

struct KaraokeActionView: View {
  let request: KaraokeAction
  let server: Server
  let pause: () -> Void
  let play: () -> Void
  let refresh: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scene
  @State private var task: Task<Void, Never>?
  @State private var status: LocalizedStringKey = "Preparing AI model"
  @State private var progress: Double?
  @State private var finished: LocalizedStringKey?
  @State private var preview: KaraokeAlignment.Result?
  @State private var voice: URL?
  @State private var saving = false
  private var song: Record { request.song }
  private var title: LocalizedStringKey {
    if request.timing { return request.timed ? "Redo word timing" : "Generate word timing" }
    return request.ready ? "Backing track" : "Remove vocals"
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
          Image(systemName: request.timing ? "clock.fill" : "mic.slash.fill")
            .font(.largeTitle).foregroundStyle(.mint)
          Text(song.label).font(.title2.bold())
          if let finished {
            Text(finished)
          } else if task != nil {
            Text(status)
            if let progress { ProgressView(value: progress) } else { ProgressView() }
          } else if let preview, let voice {
            TimingPreview(lines: SingingLine.lines(preview.lyrics), url: voice, pause: pause)
            Text("Check the highlighted words before saving. Your Navidrome lyrics stay unchanged.")
              .font(.footnote)
            syncNotice
            actionButton("Use these timings") { save(preview) }
          } else if server.isDemo {
            Text("Connect your own server")
          } else if request.timing && !canTime {
            Text("Word timing requires iOS 18 or later.")
          } else if !request.timing && request.ready {
            Text("A backing track is already available.")
            actionButton("Play") {
              dismiss()
              play()
            }
          } else if (song.duration ?? 0) > 600 {
            Text("Choose a song up to ten minutes long.")
          } else {
            if request.timing {
              Text(
                "Align existing English lyrics to the vocals on this iPhone. The first use downloads wav2vec 2.0 (189 MB). Review the result before saving."
              )
              if !request.ready { Text("This also creates a backing track and isolated vocals.") }
              syncNotice
            } else {
              Text("Remove vocals from this song?")
            }
            if !request.ready { VocalRemovalNotice().font(.footnote).foregroundStyle(.secondary) }
            actionButton(request.timing && !request.ready ? "Remove vocals and time lyrics" : title)
            { start() }
          }
        }.multilineTextAlignment(.center).padding(24)
      }
      .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(finished == nil ? "Cancel" : "Done") {
            task?.cancel()
            dismiss()
          }.disabled(saving).accessibilityIdentifier("CloseKaraokeAction")
        }
      }
    }
    .interactiveDismissDisabled(task != nil)
    .onDisappear { task?.cancel() }
    .onChange(of: scene) { _, phase in
      if phase == .background && !saving { task?.cancel() }
    }
  }
  private var syncNotice: some View {
    Text(
      syncEnabled
        ? "Accepted timings sync to your selected folder."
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
  private func save(_ result: KaraokeAlignment.Result) {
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
        case .local: finished = "Word timing saved on this iPhone."
        case .synced: finished = "Word timing saved on this iPhone and in your folder."
        case .pending:
          finished = "Saved on this iPhone. Check folder access and use Sync now to retry."
        }
        refresh()
      } catch { finished = "Couldn’t save word timing." }
    }
  }
  private func start() {
    task = Task {
      defer { task = nil }
      do {
        var lyrics: Reply.Lyrics?
        if request.timing {
          guard #available(iOS 18, *) else { return }
          let raw = await KaraokeFiles.lyrics(song, server: server)
          let saved = await KaraokeFolder.shared.opened(song, server: server)
          guard let text = raw ?? saved else { throw KaraokeAlignment.Failure.unsupported }
          try KaraokeTiming.validate(text)
          lyrics = text
        }
        try Task.checkCancellation()
        var pair = KaraokeAI.cached(song, server: server)
        if pair == nil { pair = await KaraokeFolder.shared.restore(song, server: server) }
        if pair == nil {
          // A missing shared file never implies consent to separate audio.
          guard !request.ready else {
            finished = "Check folder access and retry. Local copies are still available."
            return
          }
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
        guard let lyrics, let pair, #available(iOS 18, *) else {
          if KaraokeFolder.options(server)?.audio == true
            && UserDefaults.standard.bool(forKey: KaraokeFolder.failureKey(server))
          {
            finished = "Saved on this iPhone. Check folder access and use Sync now to retry."
          } else {
            finished = "Backing track ready."
          }
          return
        }
        progress = nil
        status = "Preparing timing model"
        let model = try await KaraokeTiming.model()
        try Task.checkCancellation()
        let url = pair.1.appendingPathComponent("voice.m4a")
        status = "Matching words to vocals"
        let result = try await KaraokeTiming.run(lyrics, voice: url, model: model) { fraction in
          Task { @MainActor in progress = fraction }
        }
        try Task.checkCancellation()
        voice = url
        preview = result
      } catch {
        if Task.isCancelled {
          finished = "Cancelled"
        } else {
          switch error {
          case KaraokeAlignment.Failure.unsupported:
            finished = "This preview needs existing English lyrics."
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
  @State private var audio: AVAudioPlayer?
  @State private var position = 0.0
  @State private var playing = false
  @Environment(\.scenePhase) private var scene
  private var line: Text {
    guard let i = SingingLine.current(lines, at: position * 1000) else {
      return Text(lines.first?.text ?? "")
    }
    let current = lines[i]
    var value = AttributedString(current.text)
    if let word = current.highlight(at: position * 1000), let range = Range(word, in: value) {
      value[range].backgroundColor = Color.mint
      value[range].foregroundColor = Color.black
    }
    return Text(value)
  }
  var body: some View {
    VStack(spacing: 12) {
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
      position = max(0, (lines.first?.start ?? 0) / 1000 - 0.7)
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
