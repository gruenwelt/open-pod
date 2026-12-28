import MediaPlayer
import AVFoundation

@MainActor final class LockControls {
    private let commands = MPRemoteCommandCenter.shared()
    private var handlers = [(MPRemoteCommand,Any)]()
    private weak var player:Player?

    init(player:Player) {
        self.player = player
        bind(commands.playCommand) { if !$0.playing { $0.toggle() } }
        bind(commands.pauseCommand) { if $0.playing { $0.toggle() } }
        bind(commands.togglePlayPauseCommand) { $0.toggle() }
        bind(commands.nextTrackCommand) { $0.skip(1) }
        bind(commands.previousTrackCommand) { $0.skip(-1) }
        commands.skipForwardCommand.preferredIntervals = [15]
        commands.skipBackwardCommand.preferredIntervals = [15]
        bind(commands.skipForwardCommand) { $0.seek($0.seconds+15) }
        bind(commands.skipBackwardCommand) { $0.seek($0.seconds-15) }
        let seek = commands.changePlaybackPositionCommand
        let token = seek.addTarget { [weak player] event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in player?.seek(seconds) }
            return .success
        }
        handlers.append((seek,token))
    }

    private func bind(_ command:MPRemoteCommand,_ action:@escaping @MainActor (Player)->Void) {
        let token = command.addTarget { [weak player] _ in
            Task { @MainActor in if let player { action(player) } }
            return .success
        }
        handlers.append((command,token))
    }

    func update(_ player:Player) {
        let center = MPNowPlayingInfoCenter.default()
        let available = player.track != nil
        commands.playCommand.isEnabled = available
        commands.pauseCommand.isEnabled = available
        commands.togglePlayPauseCommand.isEnabled = available
        let mini = Options.enabled("miniSkip") && !player.radio && available
        commands.skipForwardCommand.isEnabled = mini
        commands.skipBackwardCommand.isEnabled = mini
        commands.nextTrackCommand.isEnabled = !mini && player.queue.count > 1
        commands.previousTrackCommand.isEnabled = !mini && !player.queue.isEmpty
        commands.changePlaybackPositionCommand.isEnabled = !player.radio && player.duration > 0
        guard let song = player.track else { center.nowPlayingInfo = nil; return }
        let title = player.radio ? (player.radioNowPlaying ?? song.label) : song.label
        let artist = player.radio ? song.label : (song.artist ?? "Open Pod")
        var info:[String:Any] = [
            MPMediaItemPropertyTitle:title,
            MPMediaItemPropertyArtist:artist,
            MPMediaItemPropertyAlbumTitle:song.album ?? "",
            MPNowPlayingInfoPropertyIsLiveStream:player.radio,
            MPNowPlayingInfoPropertyPlaybackRate:player.playing ? (player.radio ? 1.0 : Double(SoundControl.speed)) : 0.0
        ]
        if !player.radio {
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.seconds
        }
        center.nowPlayingInfo = info
    }

    deinit { for (command,token) in handlers { command.removeTarget(token) } }
}
