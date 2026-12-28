import SwiftUI
import AVFoundation

struct PlaybackMeter: View {
    @ObservedObject var player:Player
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let moving = player.playing && !reduced && phase == .active
        TimelineView(.animation(minimumInterval:1.0/24,paused:!moving)) { time in
            let current = player.audio.currentItem
            let active = moving && player.audio.timeControlStatus == .playing
            let levels = active ? current.map { PodReadLevels($0) ?? [] } ?? [] : []
            let t = active ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:6)*Double.pi/3 : 0
            Canvas { context,size in
                let width = min(size.width*0.8,size.height*1.95)
                let pitch = width/10
                for i in 0..<10 {
                    let x = Double(i)
                    let sample = levels.count == 10 ? levels[i].doubleValue : nil
                    let fallback = 0.43 + 0.23*sin(5*t-x*0.8) + 0.14*cos(9*t+x*1.4)
                    let amplitude = sample.map { min(1,log1p(60*$0)/3.3) } ?? fallback
                    let height = max(3,size.height*0.81*amplitude)
                    let bar = CGRect(x:size.width/2+(x-4.5)*pitch-pitch*0.30,y:(size.height-height)/2,width:pitch*0.60,height:height)
                    context.fill(Path(roundedRect:bar,cornerRadius:pitch*0.30),with:.foreground)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).accessibilityHidden(true)
    }
}
