import SwiftUI
import AVFoundation

@MainActor enum SoundControl {
    static var speed:Float { Float(Options.number("speedPercent",100))/100 }
    static var gains:[Int] {
        let v = Options.store.array(forKey:"bands")?.compactMap { Int(String(describing:$0)) }
        return v?.count == 10 ? v! : Array(repeating:0,count:10)
    }
    static func apply(_ item:AVPlayerItem, meterOnly:Bool = false) async {
        guard let track = try? await item.asset.loadTracks(withMediaType:.audio).first,!Task.isCancelled else { return }
        let bands = !meterOnly && Options.enabled("equalizer") ? gains : Array(repeating:0,count:10)
        PodApplyEQ(item,track,bands.map { NSNumber(value:$0) })
    }
}

struct SoundSettings:View {
    @ObservedObject var player:Player
    @AppStorage("equalizer") var enabled = false
    @AppStorage("speedPercent") var speed = 100
    @AppStorage("fadeTime") var fade = 0
    @AppStorage("miniSkip") var mini = false
    @State private var bands = SoundControl.gains
    let labels = ["32","64","125","250","500","1k","2k","4k","8k","16k"]
    func update() {
        Options.store.set(bands,forKey:"bands")
        if !player.radio,let item = player.audio.currentItem { Task { await SoundControl.apply(item) } }
        player.prepareNext()
    }
    var body:some View {
        List {
            Section {
                Picker("Playback speed",selection:$speed) {
                    ForEach([50,75,90,100,110,125,150,175,200],id:\.self) { value in Text("\(value)%").tag(value) }
                }.onChange(of:speed) { _,_ in player.applySpeed() }
                Stepper("Crossfade: \(fade) s",value:$fade,in:0...10).onChange(of:fade) { _,_ in player.prepareNext() }
                Toggle("15-second remote skips",isOn:$mini).onChange(of:mini) { _,_ in player.updateLockScreen() }
            } footer: { Text("Crossfade takes priority over gapless playback. Speed and EQ apply to music, not live radio. Remote skips replace next and previous where supported.") }
            Section {
                Toggle("10-band equalizer",isOn:$enabled).onChange(of:enabled) { _,_ in update() }
                if enabled {
                    HStack {
                        Button("Bass") { bands = [5,4,3,1,0,0,0,0,0,0]; update() }
                        Spacer()
                        Button("Voice") { bands = [-3,-2,-1,0,2,3,4,2,0,-1]; update() }
                        Spacer()
                        Button("Reset") { bands = Array(repeating:0,count:10); update() }
                    }.buttonStyle(.borderless)
                    ForEach(labels.indices,id:\.self) { i in
                        HStack {
                            Text(labels[i]).frame(width:36,alignment:.leading)
                            Slider(value:Binding(get:{Double(bands[i])},set:{bands[i] = Int($0)}),in:-12...12,step:1,onEditingChanged:{ if !$0 { update() } }).accessibilityLabel(labels[i]+" Hz")
                            Text("\(bands[i]) dB").font(.caption.monospacedDigit()).frame(width:48)
                        }
                    }
                }
            } footer: { Text("Boosting a band reduces the overall gain to leave headroom.") }
        }.navigationTitle("Sound & transitions").keepNavigationBarVisible()
    }
}
