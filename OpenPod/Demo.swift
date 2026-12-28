import SwiftUI


enum DuoLayout {
    // Use full display proportions so neither safe areas nor the keyboard
    // change the distinction between an iPhone and the squarer Duo cover.
    static func isRegularPhone(_ size: CGSize) -> Bool {
        let short = min(size.width,size.height)
        return short > 0 && short < 490 && max(size.width,size.height) > short * 1.64
    }

    static func phoneLandscape(_ size: CGSize) -> Bool {
        size.width > size.height && isRegularPhone(size)
    }

    // Rotating the cover changes its orientation, not its display role.
    static func showsLibrary(_ size: CGSize) -> Bool {
        min(size.width, size.height) >= 490
    }
}

/// An isolated practice wheel. Never changes the live queue, volume or server.
struct DemoTour: View {
    let phone: Bool
    let finish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double?
    @State private var index = 0
    @State private var selected = false
    @State private var playing = false
    @State private var level = 5
    @State private var hint = "Turn the wheel to browse. Press the center to select."
    @State private var pulse = false
    private let songs = ["Golden Hour","City Lights","Sea Glass"]

    private func move(_ step:Int) {
        if selected {
            level = min(10,max(0,level+step))
            hint = "Volume"
        } else {
            index = min(songs.count-1,max(0,index+step))
            hint = "Press the center to select."
        }
    }

    private func skip(_ delta:Int) {
        index = (index + delta + songs.count) % songs.count
        selected = true
        hint = "Hold Previous or Next to seek."
    }

    private var display:some View {
        VStack(spacing:9) {
            Text("Your music. One wheel.").font(.title3.bold())
            VStack(spacing:0) {
                if selected {
                    Label(songs[index],systemImage:playing ? "play.fill":"pause.fill").font(.headline)
                    Label("Volume",systemImage:"speaker.wave.2.fill").font(.caption).padding(.top,10)
                    ProgressView(value:Double(level),total:10).padding(.horizontal,24)
                } else {
                    ForEach(songs.indices,id:\.self) { i in
                        Text(songs[i]).font(.subheadline.bold()).padding(.horizontal,10)
                            .frame(maxWidth:.infinity,minHeight:30,alignment:.leading)
                            .foregroundStyle(index == i ? Color.white : Color.indigo)
                            .background(index == i ? Color.indigo : Color.clear)
                    }
                }
            }.frame(maxWidth:.infinity,minHeight:98).foregroundStyle(.indigo)
                .background(Color(red:0.84,green:0.88,blue:1),in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.gray,lineWidth:2))
            Text(LocalizedStringKey(hint)).font(.subheadline).multilineTextAlignment(.center)
                .frame(minHeight:42).accessibilityIdentifier("WheelHint")
        }.frame(maxWidth:330)
    }

    private var dial:some View {
        ZStack {
            WheelFace()
            Circle().trim(from:0.04,to:0.27).stroke(.indigo,lineWidth:4)
                .frame(width:190,height:190).rotationEffect(.degrees(pulse ? 165 : -35))
                .opacity(angle == nil ? 0.75 : 0)
                .allowsHitTesting(false)
                .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration:2).repeatForever(autoreverses:true)) { pulse = true } } }
            Button { selected = false; hint = "Turn the wheel to browse. Press the center to select." } label: { WheelMark(kind:.menu) }
                .offset(y:-121).accessibilityLabel("Menu")
            Button { skip(-1) } label: { WheelMark(kind:.previous) }.offset(x:-121).accessibilityLabel("Previous")
            Button { skip(1) } label: { WheelMark(kind:.next) }.offset(x:121).accessibilityLabel("Next")
            Button { selected = true; playing.toggle(); hint = "Play or pause" } label: { WheelMark(kind:.playPause) }
                .offset(y:121).accessibilityLabel("Play or pause")
            Button {
                selected = true
                playing = true
                hint = "Turn for volume. Press Menu to go back."
            } label: {
                Circle().fill(.linearGradient(colors:[.white,Color(white:0.82)],startPoint:.top,endPoint:.bottom))
                    .overlay(Circle().stroke(.gray.opacity(0.7))).frame(width:72,height:72)
            }.accessibilityLabel("Select").accessibilityIdentifier("PracticeSelect")
        }.frame(width:272,height:272).buttonStyle(.plain)
        .simultaneousGesture(DragGesture(minimumDistance:6).onChanged { v in
            let x = v.location.x-136, y = v.location.y-136
            guard hypot(x,y)>55 else { angle = nil; return }
            let a = Double(atan2(y,x))
            guard let last = angle else { angle = a; return }
            let change = atan2(sin(a-last),cos(a-last))
            if abs(change)>0.26 { move(change > 0 ? 1 : -1); angle = a }
        }.onEnded { _ in angle = nil })
        .accessibilityElement(children:.contain)
        .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing:14)) : AnyLayout(VStackLayout(spacing:12))
            let side = min(272,max(150,wide ? min(geo.size.width*0.43,geo.size.height-82) : geo.size.height-295))
            ScrollView {
                VStack(spacing:10) {
                    HStack {
                        Image("WheelLogo").resizable().scaledToFit().frame(width:22,height:27)
                        Text("Open Pod").bold()
                        Spacer()
                        Button("Done",action:finish).buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            .frame(minHeight:44).accessibilityIdentifier("FinishGuide")
                    }
                    layout {
                        display
                        dial.scaleEffect(side/272).frame(width:side,height:side)
                    }
                    Text("Demo privacy notice").font(.caption2).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).frame(maxWidth:540)
                }.padding(.horizontal,16).padding(.vertical,8).frame(maxWidth:.infinity,minHeight:geo.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}
