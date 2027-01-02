import AVFoundation
import SwiftUI

struct KaraokeLanguagePicker: View {
  @Binding var language: String
  var body: some View {
    Picker("Song language", selection: $language) {
      Text("Automatic").tag("auto")
      ForEach(
        ["en", "de", "ru", "zh", "yue", "es", "fr", "it", "pt", "ja", "ko", "nl"], id: \.self
      ) { code in
        Text(verbatim: Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code)
      }
    }.pickerStyle(.menu).accessibilityIdentifier("SongLanguage")
  }
}

struct KaraokeTimingPicker: View {
  @Binding var selection: String
  var body: some View {
    Picker("Timing model", selection: $selection) {
      Text("Automatic").tag("auto")
      Text("English · wav2vec").tag("english")
      Text("Multilingual · Qwen3").tag("qwen")
    }.pickerStyle(.menu).accessibilityIdentifier("TimingModel")
  }
}

struct DraftEditor: View {
  @Binding var rows: [KaraokeDraftLine]
  let url: URL
  let pause: () -> Void
  @State private var player: AVAudioPlayer?
  @State private var position: UUID?
  @Environment(\.scenePhase) private var scene

  var body: some View {
    let flagged = KaraokeDraft.repeats(rows)
    VStack(alignment: .leading, spacing: 10) {
      Text("Review lyrics").font(.headline).accessibilityIdentifier("ReviewDraft")
      if !flagged.isEmpty {
        Label(
          "Check long or repeated phrases marked in orange.",
          systemImage: "exclamationmark.triangle"
        )
        .font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("RepetitionWarning")
      }
      Text("Tap a time to listen. Edit each line or clear it to remove it.").font(.footnote)
        .foregroundStyle(.secondary)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach($rows) { $row in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              Button {
                if player?.isPlaying == true && position == row.id {
                  player?.pause()
                  position = nil
                } else {
                  pause()
                  player?.currentTime = row.start / 1000
                  if player?.play() == true { position = row.id }
                }
              } label: {
                let t = Int(row.start / 1000)
                Label(
                  String(format: "%d:%02d", t / 60, t % 60),
                  systemImage: position == row.id ? "pause.fill" : "play.fill"
                )
                .font(.caption.monospacedDigit())
              }.buttonStyle(.plain).foregroundStyle(.mint).frame(minWidth: 62, minHeight: 44)
              TextField("Lyric line", text: $row.text, axis: .vertical)
                .textFieldStyle(.plain).multilineTextAlignment(.leading)
                .foregroundStyle(flagged.contains(row.id) ? Color.orange : Color.primary)
                .accessibilityIdentifier("DraftLine")
            }
            Divider()
          }
        }
      }.frame(height: 260).scrollDismissesKeyboard(.immediately)
    }
    .onAppear { player = try? AVAudioPlayer(contentsOf: url) }
    .onDisappear { player?.stop() }
    .onChange(of: scene) { _, phase in
      if phase != .active {
        player?.pause()
        position = nil
      }
    }
  }
}
