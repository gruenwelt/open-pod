import AppIntents
import Foundation

enum PodAction:String,AppEnum {
    case toggle, next, previous, shuffle, favorites, downloads
    static let typeDisplayRepresentation:TypeDisplayRepresentation = "Playback action"
    static let caseDisplayRepresentations:[Self:DisplayRepresentation] = [
        .toggle:"Play or pause",.next:"Next song",.previous:"Previous song",
        .shuffle:"Shuffle library",.favorites:"Play favorites",.downloads:"Play downloads"
    ]
}

struct PodControl:AudioPlaybackIntent {
    static var title:LocalizedStringResource = "Control playback"
    @Parameter(title:"Action") var action:PodAction
    init() {}
    init(_ value:PodAction) { action = value }

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET
        try await Player.shared.runAction(action)
        #endif
        return .result()
    }
}

#if !WIDGET
struct PodShortcuts:AppShortcutsProvider {
    static var appShortcuts:[AppShortcut] {
        AppShortcut(intent:PodControl(.shuffle), phrases:["Shuffle music in \(.applicationName)","Shuffle my library in \(.applicationName)"],shortTitle:"Shuffle library",systemImageName:"shuffle")
        AppShortcut(intent:PodControl(.favorites), phrases:["Play favorites in \(.applicationName)"],shortTitle:"Play favorites",systemImageName:"heart.fill")
        AppShortcut(intent:PodControl(.downloads), phrases:["Play downloads in \(.applicationName)"],shortTitle:"Play downloads",systemImageName:"arrow.down.circle.fill")
        AppShortcut(intent:PodControl(.toggle), phrases:["Toggle playback in \(.applicationName)"],shortTitle:"Play or pause",systemImageName:"playpause.fill")
        AppShortcut(intent:PodControl(.next), phrases:["Next song in \(.applicationName)"],shortTitle:"Next song",systemImageName:"forward.fill")
        AppShortcut(intent:PodControl(.previous), phrases:["Previous song in \(.applicationName)"],shortTitle:"Previous song",systemImageName:"backward.fill")
    }
}

enum PlaybackProblem:LocalizedError {
    case unavailable,empty,offline
    var errorDescription:String? {
        switch self {
        case .unavailable: return "Open the app and connect to a server first."
        case .empty: return "No playable songs found."
        case .offline: return "Go online to load favorites."
        }
    }
}

extension Player {
    @MainActor func runAction(_ action:PodAction) async throws {
        switch action {
        case .toggle where track != nil: toggle(); return
        case .next,.previous:
            guard radio ? canStepStation : !queue.isEmpty else { throw PlaybackProblem.empty }
            skip(action == .next ? 1 : -1)
            return
        default: break
        }
        guard let source = librarySource ?? Vault.read() else { throw PlaybackProblem.unavailable }
        let offline = Options.enabled("localPlayback")
        let token = generation
        let songs:[Record]
        if action == .favorites {
            guard !offline else { throw PlaybackProblem.offline }
            songs = try await source.get("getStarred2").starred2?.song ?? []
        } else if action == .downloads || offline {
            songs = Media.shared.offlineSongs(source).filter { action != .downloads || Media.shared.saved(source,$0) }
        } else if action == .toggle, let data = Options.store.data(forKey:"resume."+source.scope),
                  let mark = try? JSONDecoder().decode(ResumePoint.self,from:data) {
            pendingSeek = mark.seconds
            songs = [mark.song]
        } else {
            songs = try await source.get("getRandomSongs",["size":"50"]).randomSongs?.song ?? []
        }
        try Task.checkCancellation()
        guard token == generation, Vault.read()?.scope == source.scope, offline == Options.enabled("localPlayback") else { throw CancellationError() }
        guard !songs.isEmpty else { throw PlaybackProblem.empty }
        start(action == .shuffle ? songs.shuffled() : songs,0,source)
    }
}
#endif
