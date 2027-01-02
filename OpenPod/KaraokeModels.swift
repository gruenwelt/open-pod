import CryptoKit
import SwiftUI

enum KaraokeModelAsset: String, CaseIterable, Identifiable, Error {
  case vocals, timing
  var id: String { rawValue }
  var name: String {
    self == .vocals ? "UVR-MDX-Net Inst HQ 3" : "wav2vec 2.0 Base 960h"
  }
  var root: URL {
    URL.applicationSupportDirectory.appendingPathComponent(
      self == .vocals ? "OpenPodMDX-v1.mlpackage" : "OpenPod-WordTime-v1.mlmodelc")
  }

  private var base: String {
    switch self {
    case .vocals:
      "https://huggingface.co/gyoom/UVR-MDX-CoreML/resolve/aa27ab16896fdb298cdb73cceb76c950e7580c00/UVR-MDX-NET-Inst_HQ_3.mlpackage/"
    case .timing:
      "https://huggingface.co/ssmall256/wav2vec2-base-960h-ctc-coreml/resolve/f4ec5a12ab136a151aea44b97de4bb320a899943/Wav2Vec2CTC.mlmodelc/"

    }
  }

  private var files: [(String, Int, String)] {
    switch self {
    case .vocals:
      [
        ("Manifest.json", 617, "6d4940ef8e0f2f1de2bc83ff675548206af160c66ee44f25fcdda19dcd000d38"),
        (
          "Data/com.apple.CoreML/model.mlmodel", 115669,
          "fe4055846ccddb4a04765feb20ec7fe6530624383323782a91d125f760f05ac4"
        ),
        (
          "Data/com.apple.CoreML/weights/weight.bin", 33_377_792,
          "0a687c627a66e8dc3dc6947e31d35526164f234757208624506ff2aaf47bd1a5"
        ),
      ]

    case .timing:
      [
        (
          "analytics/coremldata.bin", 243,
          "1ac2cb502e4ae39062edc13569eccd46ffa4f6926d509009f8dc3bd0e8887888"
        ),
        ("coremldata.bin", 480, "7809bc5d04cd88a718a2887dc733dc27fe8ac05ce44684b499dc182db225e939"),
        ("metadata.json", 2315, "4ba8c6877270f7dbe7efb3cee369715201f8d60f9da94b346d478b6ef30d8368"),
        ("model.mil", 164996, "b5396b962cb00832af470822ae13d5a69ca0b99e591d832c8d621d47c8e20288"),
        (
          "weights/weight.bin", 188_799_802,
          "de51193fe73fb3aad085f9c794f08bfde1b939fc12f92e0834edcd4cb712e642"
        ),
      ]

    }
  }
  var megabytes: Int { Int((Double(files.reduce(0) { $0 + $1.1 }) / 1e6).rounded()) }

  private static func check(_ url: URL, _ size: Int, _ hash: String) throws -> Bool {
    guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size else { return false }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var h = SHA256()
    while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
      try Task.checkCancellation()
      h.update(data: data)
    }
    return h.finalize().map { String(format: "%02x", $0) }.joined() == hash
  }

  // Playback and song actions can only read installed models.
  func local() async throws -> URL {
    for (file, size, hash) in files {
      try Task.checkCancellation()
      guard try Self.check(root.appendingPathComponent(file), size, hash) else { throw self }
    }
    return root
  }

  private func fetch(_ file: String, from session: URLSession) async throws -> URL {
    // A moved revision may still exist on main. Never accept a different file.
    let alternate = base.replacingOccurrences(
      of: "/resolve/[0-9a-f]{40}/", with: "/resolve/main/", options: .regularExpression)
    for prefix in [base, alternate] {
      try Task.checkCancellation()
      var request = URLRequest(url: URL(string: prefix + file)!)
      request.allowsCellularAccess = Options.number("wifiOnly", 1) == 0
      let (url, response) = try await session.download(for: request)
      let code = (response as? HTTPURLResponse)?.statusCode
      if code == 200 { return url }
      try? FileManager.default.removeItem(at: url)
      if code != 404 && code != 410 { break }
    }
    throw URLError(.badServerResponse)
  }

  fileprivate func install() async throws {
    guard !Options.enabled("localPlayback") else { throw URLError(.notConnectedToInternet) }
    let fm = FileManager.default
    var stage = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: stage) }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try stage.setResourceValues(values)
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    for (file, size, hash) in files {
      let temp = try await fetch(file, from: session)
      defer { try? fm.removeItem(at: temp) }
      guard try Self.check(temp, size, hash) else { throw URLError(.cannotDecodeContentData) }
      let target = stage.appendingPathComponent(file)
      try fm.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.moveItem(at: temp, to: target)
    }
    try Task.checkCancellation()
    if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    try fm.moveItem(at: stage, to: root)
  }
}

@MainActor final class KaraokeDownloads: ObservableObject {
  static let shared = KaraokeDownloads()
  enum State { case checking, missing, downloading, ready, failed }
  @Published private(set) var states: [KaraokeModelAsset: State] = [:]
  private var tasks: [KaraokeModelAsset: Task<Void, Never>] = [:]

  func check(_ asset: KaraokeModelAsset) async {
    guard tasks[asset] == nil else { return }
    let ready = (try? await asset.local()) != nil
    guard !Task.isCancelled, tasks[asset] == nil else { return }
    if ready {
      states[asset] = .ready
    } else if states[asset] != .failed {
      states[asset] = .missing
    }
  }
  fileprivate func download(_ asset: KaraokeModelAsset) {
    guard tasks[asset] == nil, states[asset] != .ready else { return }
    states[asset] = .downloading
    tasks[asset] = Task {
      defer { tasks[asset] = nil }
      do {
        try await asset.install()
        states[asset] = .ready
      } catch {
        states[asset] = Task.isCancelled ? .missing : .failed
      }
    }
  }
  fileprivate func cancel(_ asset: KaraokeModelAsset) { tasks[asset]?.cancel() }
}

struct KaraokeModelSettings: View {
  @ObservedObject private var downloads = KaraokeDownloads.shared
  @AppStorage("localPlayback") private var offline = false
  var body: some View {
    List {
      ForEach(KaraokeModelAsset.allCases) { asset in
        Section {
          VStack(alignment: .leading, spacing: 10) {
            Label(
              asset == .vocals ? "Remove vocals" : "Timed lyrics",
              systemImage: asset == .vocals ? "mic.slash.fill" : "clock.fill"
            )
            .font(.headline)
            Text(verbatim: "\(asset.name) · \(asset.megabytes) MB").font(.subheadline)
              .foregroundStyle(.secondary)
            if asset == .vocals {
              controls(asset)
            } else if #available(iOS 18, *) {
              controls(asset)
            } else {
              Text("Word timing requires iOS 18 or later.")
            }
          }.padding(.vertical, 6)
        }.task { await downloads.check(asset) }
      }
      Section {
        Text(
          "Models download from Hugging Face. Audio and lyrics stay on your iPhone during processing."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
    }.navigationTitle("AI models").navigationBarTitleDisplayMode(.inline)
  }
  @ViewBuilder private func controls(_ asset: KaraokeModelAsset) -> some View {
    switch downloads.states[asset] ?? .checking {
    case .checking: ProgressView()
    case .ready:
      Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        .accessibilityIdentifier("Installed." + asset.rawValue)
    case .downloading:
      HStack {
        ProgressView()
        Button("Cancel") { downloads.cancel(asset) }.buttonStyle(.bordered).accessibilityIdentifier(
          "Cancel." + asset.rawValue)
      }
    case .failed, .missing:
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
