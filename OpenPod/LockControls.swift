import UIKit
import MediaPlayer
import AVFoundation

@MainActor final class LockControls {
    private lazy var radioNote: UIImage = {
        let bounds = CGRect(x:0,y:0,width:400,height:400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(bounds:bounds,format:format).image { context in
            UIColor(red:0.09,green:0.12,blue:0.22,alpha:1).setFill()
            context.fill(bounds)
            let note = UIImage(systemName:"music.note",withConfiguration:UIImage.SymbolConfiguration(pointSize:145,weight:.medium))?.withTintColor(UIColor(red:0.82,green:0.87,blue:1,alpha:1),renderingMode:.alwaysOriginal)
            if let note { note.draw(at:CGPoint(x:200-note.size.width/2,y:200-note.size.height/2)) }
        }
    }()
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
        let shuffle = commands.changeShuffleModeCommand
        let shuffleToken = shuffle.addTarget { [weak player] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent, player?.radio != true else { return .commandFailed }
            Task { @MainActor in
                player?.setShuffle(event.shuffleType != .off)
                player?.updateLockScreen()
            }
            return .success
        }
        handlers.append((shuffle,shuffleToken))
        let repeatMode = commands.changeRepeatModeCommand
        let repeatToken = repeatMode.addTarget { [weak player] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent, player?.radio != true else { return .commandFailed }
            Task { @MainActor in
                player?.repeatOne = event.repeatType == .one
                player?.repeatQueue = event.repeatType == .all
                player?.prepareNext()
                player?.updateLockScreen()
            }
            return .success
        }
        handlers.append((repeatMode,repeatToken))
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
        commands.nextTrackCommand.isEnabled = !mini && (player.queue.count > 1 || player.canStepStation)
        commands.previousTrackCommand.isEnabled = !mini && (!player.queue.isEmpty || player.canStepStation)
        commands.changePlaybackPositionCommand.isEnabled = !player.radio && player.duration > 0
        commands.changeShuffleModeCommand.isEnabled = available && !player.radio
        commands.changeShuffleModeCommand.currentShuffleType = player.shuffle ? .items : .off
        commands.changeRepeatModeCommand.isEnabled = available && !player.radio
        commands.changeRepeatModeCommand.currentRepeatType = player.repeatOne ? .one : player.repeatQueue ? .all : .off
        guard let song = player.track else { center.nowPlayingInfo = nil; return }
        let title = player.radio ? (player.radioNowPlaying ?? song.label) : song.label
        let artist = player.radio ? (title == song.label ? NSLocalizedString("Live radio",comment:"") : song.label) : (song.artist ?? "Open Pod")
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
        if let image = player.radio ? radioNote : player.artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize:image.size) { _ in image }
        }
        center.nowPlayingInfo = info
    }

    deinit { for (command,token) in handlers { command.removeTarget(token) } }
}
