import CoreML
import SwiftUI

enum KaraokeModelAsset: String, CaseIterable, Identifiable, Error {
  typealias Release = KaraokeModelCatalog.Release
  case vocals, timing, turbo, qwen
  var multipart: Bool { self == .turbo || self == .qwen }
  var id: String { rawValue }
  var name: String {
    switch self {
    case .vocals: "UVR-MDX-Net Inst HQ 3"
    case .timing: "wav2vec 2.0 Base 960h"
    case .turbo: "Whisper Large v3 Turbo (compressed)"
    case .qwen: "Qwen3 ForcedAligner 0.6B · INT8"
    }
  }

  private var receipt: URL {
    URL.applicationSupportDirectory.appendingPathComponent("OpenPod-model-\(rawValue).json")
  }
  var current: Release? {
    guard let initial = KaraokeModelCatalog.bundled?.models[id] else { return nil }
    guard let data = try? Data(contentsOf: receipt),
      let saved = try? JSONDecoder().decode(Release.self, from: data),
      saved.compatible(with: initial)
    else { return initial }
    return saved
  }
  private func location(_ version: Int) -> URL {
    if multipart {
      return URL.applicationSupportDirectory.appendingPathComponent(
        "OpenPod-\(id)-v\(version)", isDirectory: true)
    }
    return URL.applicationSupportDirectory.appendingPathComponent(
      self == .vocals ? "OpenPodMDX-v\(version).mlpackage" : "OpenPod-WordTime-v\(version).mlmodelc"
    )
  }
  var root: URL { location(current?.version ?? 1) }

  func github(_ version: Int) -> URL {
    let name =
      switch self {
      case .vocals: "vocal-removal"
      case .timing: "word-timing"
      case .turbo: "whisper-turbo"
      case .qwen: "qwen-alignment"
      }
    return URL(
      string:
        "https://github.com/gruenwelt/open-pod/releases/download/karaoke-models-v\(version).0/\(name)-v\(version).zip"
    )!
  }
  func upstream(_ revision: String, path: String) -> String {
    switch self {
    case .turbo:
      if ["tokenizer.json", "tokenizer_config.json", "special_tokens_map.json"].contains(path) {
        return
          "https://huggingface.co/openai/whisper-large-v3-turbo/resolve/41f01f3fe87f28c78e2fbf8b568835947dd65ed9/"
      }
      return
        "https://huggingface.co/argmaxinc/whisperkit-coreml/resolve/\(revision)/openai_whisper-large-v3-v20240930_626MB/"
    case .qwen:
      return
        "https://huggingface.co/aufklarer/Qwen3-ForcedAligner-0.6B-CoreML-INT8/resolve/\(revision)/"
    case .vocals:
      return
        "https://huggingface.co/gyoom/UVR-MDX-CoreML/resolve/\(revision)/UVR-MDX-NET-Inst_HQ_3.mlpackage/"
    case .timing:
      return
        "https://huggingface.co/ssmall256/wav2vec2-base-960h-ctc-coreml/resolve/\(revision)/Wav2Vec2CTC.mlmodelc/"
    }
  }

  // Song actions can only read verified local copies, including pre-catalog v1 installs.
  func local() async throws -> URL {
    guard let release = current else { throw self }
    let path = location(release.version)
    do { try release.verify(path) } catch {
      try Task.checkCancellation()
      throw self
    }
    return path
  }

  private func fetch(_ url: URL, from session: URLSession) async throws -> URL {
    try Task.checkCancellation()
    var request = URLRequest(url: url)
    request.allowsCellularAccess = Options.number("wifiOnly", 1) == 0
    let (temp, response) = try await session.download(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      try? FileManager.default.removeItem(at: temp)
      throw URLError(.badServerResponse)
    }
    return temp
  }

  private func mirror(_ release: Release, into stage: URL, from session: URLSession) async throws {
    for part in release.files {
      let temp: URL
      do {
        temp = try await fetch(
          URL(string: upstream(release.upstream, path: part.path) + part.path)!, from: session)
      } catch {
        try Task.checkCancellation()
        temp = try await fetch(
          URL(string: upstream("main", path: part.path) + part.path)!, from: session)
      }
      defer { try? FileManager.default.removeItem(at: temp) }
      try Release.verify(temp, size: part.size, hash: part.sha256)
      let path = stage.appendingPathComponent(part.path)
      try FileManager.default.createDirectory(
        at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.moveItem(at: temp, to: path)
    }
  }

  // Future releases must accept the same tensor shapes as the two processors.
  // Run a short zero-input prediction before replacing any working version.
  private func validateUpdate(_ url: URL) throws {
    let config = MLModelConfiguration()
    config.computeUnits = .cpuOnly
    let model = try MLModel(contentsOf: url, configuration: config)
    let shape: [NSNumber] = self == .vocals ? [1, 4, 3072, 256] : [1, 208000]
    let sample = try MLMultiArray(shape: shape, dataType: .float16)
    sample.dataPointer.initializeMemory(as: UInt16.self, repeating: 0, count: sample.count)
    let features = try MLDictionaryFeatureProvider(dictionary: [
      (self == .vocals ? "input" : "audio"): MLFeatureValue(multiArray: sample)
    ])
    let prediction = try model.prediction(from: features)
    guard
      let output = prediction.featureValue(for: self == .vocals ? "output" : "log_probs")?
        .multiArrayValue,
      output.dataType == .float16
    else { throw self }
    if self == .vocals {
      guard output.shape == shape else { throw self }
    } else {
      guard output.shape.count == 3, output.shape[0] == 1, output.shape[1].intValue >= 648,
        output.shape[2] == 29
      else { throw self }
    }
  }

  static func fits(_ size: Int, available: Int64?) -> Bool {
    guard let available else { return true }
    return size > 0 && available > 64_000_000 && Int64(size) <= (available - 64_000_000) / 2
  }
  fileprivate func uninstall() throws {
    let fm = FileManager.default
    let path = root
    if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
    if self == .vocals {
      try? fm.removeItem(
        at: URL.cachesDirectory.appendingPathComponent(
          path.deletingPathExtension().lastPathComponent + ".mlmodelc"))
    }
    try? fm.removeItem(at: receipt)
  }
  fileprivate func install(_ release: Release) async throws {
    guard !Options.enabled("localPlayback") else { throw URLError(.notConnectedToInternet) }
    guard let active = current, release == active || release.compatible(with: active) else {
      throw self
    }
    let fm = FileManager.default
    let destination = location(release.version)
    var stage = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
      .appendingPathExtension(destination.pathExtension)
    try fm.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: stage) }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try stage.setResourceValues(values)
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let capacity = try? stage.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]
    ).volumeAvailableCapacityForImportantUsage
    guard Self.fits(release.size, available: capacity) else {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    do {
      do {
        let archive = try await fetch(github(release.version), from: session)
        defer { try? fm.removeItem(at: archive) }
        try release.unpack(archive, to: stage)
        try release.verify(stage)
      } catch {
        try Task.checkCancellation()
        // Never mix a partial GitHub archive with mirror files.
        try fm.removeItem(at: stage)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try stage.setResourceValues(values)
        try await mirror(release, into: stage, from: session)
      }
    }
    if release.version > active.version {
      // Check Core ML compatibility before switching away from a working version.
      if multipart {
        guard #available(iOS 18, *) else { throw self }
        if self == .qwen {
          let network = try QwenNetwork(stage)
          _ = try network.tokens("test")
        } else {
          try await KaraokeTranscriber.validate(stage)
        }
      } else if self == .vocals {
        let compiled = try await MLModel.compileModel(at: stage)
        defer { try? fm.removeItem(at: compiled) }
        try validateUpdate(compiled)
      } else {
        try validateUpdate(stage)
      }
    }
    try Task.checkCancellation()
    if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
    try fm.moveItem(at: stage, to: destination)
    if release.version > active.version {
      try JSONEncoder().encode(release).write(to: receipt, options: .atomic)
      try? fm.removeItem(at: location(active.version))
    }
  }
}

@MainActor final class KaraokeDownloads: ObservableObject {
  static let shared = KaraokeDownloads()
  enum State { case checking, missing, downloading, ready, failed, noSpace }
  @Published private(set) var states: [KaraokeModelAsset: State] = [:]
  @Published private(set) var updates: [KaraokeModelAsset: KaraokeModelAsset.Release] = [:]
  @Published private(set) var failedUpdates = Set<KaraokeModelAsset>()
  private var tasks: [KaraokeModelAsset: Task<Void, Never>] = [:]

  func refresh() async {
    guard let catalog = try? await KaraokeModelCatalog.published(), !Task.isCancelled else {
      return
    }
    for asset in KaraokeModelAsset.allCases {
      guard let release = catalog.models[asset.id], let current = asset.current else { continue }
      updates[asset] = release.compatible(with: current) ? release : nil
    }
  }
  func check(_ asset: KaraokeModelAsset) async {
    guard tasks[asset] == nil else { return }
    let ready = (try? await asset.local()) != nil
    guard !Task.isCancelled, tasks[asset] == nil else { return }
    if ready {
      states[asset] = .ready
    } else if states[asset] != .failed && states[asset] != .noSpace {
      states[asset] = .missing
    }
  }
  fileprivate func download(_ asset: KaraokeModelAsset) {
    guard tasks[asset] == nil, let release = updates[asset] ?? asset.current else { return }
    let updating = states[asset] == .ready
    guard !updating || updates[asset] != nil else { return }
    failedUpdates.remove(asset)
    states[asset] = .downloading
    tasks[asset] = Task {
      defer { tasks[asset] = nil }
      do {
        try await asset.install(release)
        if updates[asset] == release { updates[asset] = nil }
        states[asset] = .ready
      } catch {
        if updating {
          states[asset] = .ready
          if !Task.isCancelled { failedUpdates.insert(asset) }
        } else {
          states[asset] =
            Task.isCancelled
            ? .missing : ((error as? CocoaError)?.code == .fileWriteOutOfSpace ? .noSpace : .failed)
        }
      }
    }
  }
  func remove(_ asset: KaraokeModelAsset) throws {
    guard tasks[asset] == nil else { throw CocoaError(.fileWriteUnknown) }
    try asset.uninstall()
    states[asset] = .missing
    failedUpdates.remove(asset)
    NotificationCenter.default.post(name: .karaokeModelRemoved, object: nil)
  }
  fileprivate func cancel(_ asset: KaraokeModelAsset) { tasks[asset]?.cancel() }
}
extension Notification.Name {
  static let karaokeModelRemoved = Notification.Name("OpenPod.model.removed")
}
struct KaraokeModelSettings: View {
  @State private var remove: KaraokeModelAsset?
  @State private var failedRemoval = false
  @ObservedObject private var downloads = KaraokeDownloads.shared
  @AppStorage("localPlayback") private var offline = false
  @AppStorage("karaokeTimingPreference") private var timingPreference = "auto"
  @AppStorage("karaokeASRLanguage") private var language = "auto"
  var body: some View {
    List {
      if #available(iOS 18, *) {
        Section {
          KaraokeLanguagePicker(language: $language)
          KaraokeTimingPicker(selection: $timingPreference)
        } footer: {
          Text(
            "Automatic timing uses wav2vec for English and Qwen3 for other languages. Models load after confirmation. Older iPhones may take longer."
          )
        }
      }
      ForEach(KaraokeModelAsset.allCases) { asset in
        Section {
          VStack(alignment: .leading, spacing: 10) {
            Group {
              switch asset {
              case .vocals: Label("Remove vocals", systemImage: "mic.slash.fill")
              case .timing: Label("English word timing", systemImage: "clock.fill")
              case .turbo: Label("Generate lyrics", systemImage: "text.badge.plus")
              case .qwen: Label("Multilingual word timing", systemImage: "clock.fill")
              }
            }.font(.headline)
            if asset == .turbo {
              Text(
                "Creates editable lyric drafts from isolated vocals. First use may take a minute."
              ).font(.footnote)
            } else if asset == .qwen {
              Text(
                "Matches existing words to vocals, including English, German, Russian and Chinese."
              ).font(.footnote)
            }
            if let active = asset.current {
              let shown =
                downloads.states[asset] == .ready ? active : (downloads.updates[asset] ?? active)
              Text(
                verbatim:
                  "\(asset.name) · v\(shown.version).0 · \(Int((Double(shown.size)/1e6).rounded())) MB"
              )
              .font(.subheadline).foregroundStyle(.secondary)
            }
            if asset == .vocals {
              controls(asset)
            } else if #available(iOS 18, *) {
              controls(asset)
            } else {
              Text("Lyric generation and word timing require iOS 18 or later.")
            }
          }.padding(.vertical, 6)
        }.task { await downloads.check(asset) }
      }
      Section {
        Text(
          "Downloads use GitHub with Hugging Face as a backup. Audio and lyrics stay on your iPhone during processing."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
    }
    .confirmationDialog(
      "Delete model?",
      isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
      presenting: remove
    ) { asset in
      Button("Delete", role: .destructive) {
        do { try downloads.remove(asset) } catch { failedRemoval = true }
      }
    } message: { asset in
      Text(verbatim: asset.name)
    }
    .alert("Couldn’t delete file.", isPresented: $failedRemoval) { Button("OK") {} }
    .navigationTitle("AI models").navigationBarTitleDisplayMode(.inline)
    .task(id: offline) { if !offline { await downloads.refresh() } }
    .refreshable { await downloads.refresh() }
  }
  @ViewBuilder private func controls(_ asset: KaraokeModelAsset) -> some View {
    switch downloads.states[asset] ?? .checking {
    case .checking: ProgressView()
    case .ready:
      Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        .accessibilityIdentifier("Installed." + asset.rawValue)
      Button("Delete model", role: .destructive) { remove = asset }.buttonStyle(.bordered)
        .accessibilityIdentifier("Delete." + asset.rawValue)
      if let update = downloads.updates[asset] {
        if downloads.failedUpdates.contains(asset) {
          Text("Download failed. Check your connection or try again later.").font(.footnote)
        }
        Button {
          downloads.download(asset)
        } label: {
          HStack {
            Label("Update", systemImage: "arrow.down.circle")
            Text(verbatim: "v\(update.version).0 · \(Int((Double(update.size)/1e6).rounded())) MB")
          }
        }.buttonStyle(.bordered).disabled(offline).accessibilityIdentifier(
          "Update." + asset.rawValue)
      }
    case .downloading:
      HStack {
        ProgressView()
        Button("Cancel") { downloads.cancel(asset) }.buttonStyle(.bordered).accessibilityIdentifier(
          "Cancel." + asset.rawValue)
      }
    case .failed, .missing, .noSpace:
      if downloads.states[asset] == .noSpace { Text("Free up storage and try again.") }
      let failed = downloads.states[asset] == .failed
      if offline {
        Text("Offline mode is on.").font(.footnote)
      } else if failed {
        Text("Download failed. Check your connection or try again later.").font(.footnote)
      }
      Button {
        downloads.download(asset)
      } label: {
        Label(failed ? "Retry" : "Download", systemImage: "arrow.down.circle")
      }.buttonStyle(.bordered).disabled(offline).accessibilityIdentifier(
        "Download." + asset.rawValue)
    }
  }
}

struct MissingKaraokeModel: View {
  let assets: [KaraokeModelAsset]
  var body: some View {
    VStack(spacing: 8) {
      Text("Download the required models first in Settings → Karaoke → AI models.")
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      ForEach(assets) { asset in
        Text(verbatim: asset.name).font(.headline).accessibilityIdentifier(
          "Missing." + asset.rawValue)
      }
    }
  }
}
