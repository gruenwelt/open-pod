import SwiftUI

struct KaraokePlan: Identifiable {
  let id = UUID()
  let songs: [Record]
  var chooseList = false
  struct Step: Identifiable {
    let song: Record
    let status: KaraokeFiles.Availability
    let audio: Bool
    var id: String { song.id }
    var ready: Bool { status == .words && audio }
    var needsDraft: Bool { status == .missing }
    var needsTiming: Bool { status != .words }
    var action: KaraokeAction {
      KaraokeAction(
        song: song, timing: needsTiming && !needsDraft, ready: audio, timed: status.timedLyrics,
        draft: needsDraft, confirmedPlan: true)
    }
  }
}

struct KaraokePreparationView: View {
  let plan: KaraokePlan
  let server: Server
  let transcriber: KaraokeTranscriber
  let pause: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var choices = [Record]()
  @State private var steps = [KaraokePlan.Step]()
  @State private var selected = Set<String>()
  @State private var queue = [KaraokePlan.Step]()
  @State private var current: KaraokeAction?
  @State private var completed = Set<String>()
  @State private var failed = false
  @State private var active = false
  @State private var busy = false
  @State private var accepted = false
  @State private var stopped = false
  @State private var playlist: Record?
  @State private var offline = Options.enabled("localPlayback")
  private func scan(_ raw: [Record]) async {
    busy = true
    defer { busy = false }
    failed = false
    var seen = Set<String>()
    let songs = raw.filter {
      seen.insert($0.id).inserted
        && !(Options.enabled("hideExplicit") && $0.explicitStatus == "explicit")
    }
    var statuses = await KaraokeFiles.cachedStatuses(songs, server: server, offline: offline)
    let saved = await KaraokeFolder.shared.lyricStatuses(songs, server: server)
    let pairs = await KaraokeFolder.shared.available(songs, server: server)
    var list = [KaraokePlan.Step]()
    for song in songs {
      if Task.isCancelled { return }
      if statuses[song.id] == nil && saved[song.id] == nil && !offline {
        do {
          statuses[song.id] = KaraokeFiles.Availability(
            try await KaraokeFiles.onlineLyrics(song, server: server))
        } catch {
          failed = true
          continue
        }
      }
      let audio = pairs.contains(song.id) || KaraokeAI.cached(song, server: server) != nil
      let status = saved[song.id] ?? statuses[song.id] ?? .missing
      list.append(.init(song: song, status: status, audio: audio))
    }
    steps = list
    completed = []
    selected = Set(list.filter { !$0.ready && ($0.song.duration ?? 0) <= 600 }.map(\.id))
  }
  private func next() {
    guard !queue.isEmpty else {
      active = false
      return
    }
    accepted = false
    current = queue[0].action
  }
  private func finishedStep() {
    guard active, !queue.isEmpty else { return }
    guard accepted else {
      active = false
      stopped = true
      return
    }
    let step = queue.removeFirst()
    if step.needsDraft {
      queue.insert(.init(song: step.song, status: .timed, audio: true), at: 0)
    } else {
      completed.insert(step.id)
      selected.remove(step.id)
    }
    next()
  }
  var body: some View {
    NavigationStack {
      List {
        if plan.chooseList && !offline && !active {
          Menu {
            Button("Selected songs") { playlist = nil }
            ForEach(choices) { list in Button(list.label) { playlist = list } }
          } label: {
            Label(
              playlist?.label ?? String(localized: "Choose a playlist"),
              systemImage: "music.note.list")
          }
          .accessibilityIdentifier("ChoosePlaylist")
        }
        if busy { HStack { Spacer(); ProgressView(); Spacer() } }
        if !busy && steps.isEmpty && !failed {
          ContentUnavailableView("No songs found.", systemImage: "music.note.list")
            .listRowBackground(Color.clear)
        }
        if failed { Text("Check your connection and try again.") }
        if !busy && !steps.isEmpty {
          if !completed.isEmpty {
            LabeledContent("Completed", value: "\(completed.count) / \(steps.count)")
          }
          if plan.chooseList {
            Button(selected.isEmpty ? "Select all" : "Clear selection") {
              if selected.isEmpty {
                selected = Set(
                  steps.filter {
                    !$0.ready && !completed.contains($0.id) && ($0.song.duration ?? 0) <= 600
                  }.map(\.id))
              } else {
                selected = []
              }
            }
          }
          ForEach(steps) { step in
            Button {
              if !selected.insert(step.id).inserted { selected.remove(step.id) }
            } label: {
              HStack {
                Image(systemName: selected.contains(step.id) ? "checkmark.circle.fill" : "circle")
                VStack(alignment: .leading, spacing: 4) {
                  Text(step.song.label).font(.body.weight(.medium)).foregroundStyle(.primary)
                  if let artist = step.song.artist, !artist.isEmpty {
                    Text(artist).font(.caption).foregroundStyle(.secondary)
                  }
                  if (step.song.duration ?? 0) > 600 {
                    Text("Choose a song up to ten minutes long.")
                  } else if step.ready {
                    Label("Karaoke ready", systemImage: "star.fill")
                  } else if completed.contains(step.id) {
                    Label("Completed", systemImage: "checkmark")
                  } else {
                    if !step.audio { Label("Remove vocals", systemImage: "mic.slash") }
                    if step.needsDraft { Label("Generate lyrics", systemImage: "text.badge.plus") }
                    if step.needsTiming { Label("Generate word timing", systemImage: "clock") }
                  }
                }.font(.subheadline)
              }
            }.disabled(step.ready || completed.contains(step.id) || (step.song.duration ?? 0) > 600)
          }
        }
      }
      .safeAreaInset(edge: .bottom) {
        if !busy && !steps.isEmpty && (!selected.isEmpty || steps.allSatisfy({ $0.ready || completed.contains($0.id) })) {
          VStack {
            if !selected.isEmpty {
              Text("Keep this screen open.").font(.caption)
              Button(stopped ? "Continue" : "Start preparation") {
                queue = steps.filter { selected.contains($0.id) }
                active = true
                stopped = false
                pause()
                next()
              }.buttonStyle(.borderedProminent).controlSize(.large).disabled(active).accessibilityIdentifier(
                "StartPreparation")
            } else if steps.allSatisfy({ $0.ready || completed.contains($0.id) }) {
              Text("Preparation complete")
            }
          }.frame(maxWidth: .infinity).padding().background(.bar)
        }
      }
      .navigationTitle(plan.chooseList ? "Prepare playlist" : "Prepare for karaoke")
      .navigationBarTitleDisplayMode(.inline)
      .podDone { dismiss() }
    }
    .task {
      if plan.chooseList && !offline {
        do { choices = try await server.get("getPlaylists").playlists?.playlist ?? [] } catch {
          failed = true
        }
      }
    }
    .task(id: playlist?.id) {
      if let playlist {
        do {
          busy = true
          let tracks =
            try await server.get("getPlaylist", ["id": playlist.id]).playlist?.entry ?? []
          try Task.checkCancellation()
          await scan(tracks)
        } catch {
          if !Task.isCancelled {
            failed = true
            steps = []
            busy = false
          }
        }
      } else {
        await scan(plan.songs)
      }
    }
    .sheet(item: $current, onDismiss: finishedStep) { req in
      KaraokeActionView(
        request: req, server: server, transcriber: transcriber, pause: pause, play: {}, refresh: {},
        advance: {
          accepted = true
          current = nil
        })
    }
  }
}
