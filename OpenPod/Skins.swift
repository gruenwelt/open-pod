import SwiftUI

enum Finish {
    static let palette = [0x93caff,0x88e4cf,0xffbbd0,0xffae88,0xffdc79,
                          0xc3acff,0xd4e985,0x92dfea,0xe68ca4,0xaab4cc,0xe52639,0x303036]
    static let names = ["Sky","Mint","Blush","Peach","Honey","Iris","Lime","Lagoon","Rose","Slate","Red","Black"]
    static let prints = ["Confetti","Orbit","Paint","Spectrum","Ribbon","Arcade","Prism","Marigold",
                         "Carbon","Lines","Hive","Mesa","Forest","Tide","Bloom","Lilac","Reef","Citrus","Clay","Stars"]
    static func color(_ i:Int, dark:Bool) -> Color {
        let v = palette[i]
        func c(_ shift:Int) -> Double {
            let channel = Double((v >> shift) & 255)/255
            return dark ? channel * 0.43 + 0.055 : channel
        }
        return Color(red:c(16),green:c(8),blue:c(0))
    }
    static func tint(_ index:Int, dark:Bool) -> Color {
        (1...12).contains(index) ? color(index-1,dark:dark) : .white
    }
}

struct PlayerFinish: View {
    let index:Int
    @Environment(\.colorScheme) var scheme
    var body: some View {
        let dark = scheme == .dark
        if (1...20).contains(index) || index == 41 || index == 42 {
            Image("Print\(index)").resizable(resizingMode:.tile)
                .saturation(dark ? 0.55 : 1).colorMultiply(Color(white:dark ? 0.46 : 1))
        } else if (21...40).contains(index) {
            let color = Finish.color((index-21)%10,dark:dark)
            color.overlay {
                if index > 30 {
                    GeometryReader { proxy in RadialGradient(colors:[.white.opacity(dark ? 0.21 : 0.74),.clear,.black.opacity(0.19)],
                                   center:UnitPoint(x:0.35,y:0.3),startRadius:0,endRadius:max(proxy.size.width,proxy.size.height)*0.82) }
                }
            }
        } else {
            LinearGradient(colors:dark ? [Color(white:0.18),Color(white:0.05)] : [.white,Color(white:0.89)],startPoint:.top,endPoint:.bottom)
        }
    }
}

struct SkinPicker: View {
    @AppStorage("playerFinish") var skin = 0
    @AppStorage("wheelTint") var wheel = 0
    @Environment(\.colorScheme) var scheme
    @Environment(\.verticalSizeClass) var vertical
    private var dark:Bool { scheme == .dark }
    private var preview:some View {
        PlayerFinish(index:skin).frame(height:vertical == .compact ? 90 : 148)
            .overlay {
                WheelFace()
                    .overlay { Circle().fill(Color(white:0.94)).scaleEffect(0.28).shadow(radius:1) }
                    .aspectRatio(1,contentMode:.fit)
                    .colorInvertIfDark(dark && wheel == 0).colorMultiply(Finish.tint(wheel,dark:dark)).padding(8)
            }.clipShape(RoundedRectangle(cornerRadius:20)).accessibilityHidden(true)
    }
    private static func label(_ i:Int, _ wheelMode:Bool) -> String {
        if wheelMode { return Finish.names[i-1] }
        if i == 41 { return "Zebra" }
        if i == 42 { return "Leopard" }
        return i <= 20 ? Finish.prints[i-1] : Finish.names[(i-1)%10]
    }
    private func choices(_ title:LocalizedStringKey,_ start:Int,_ count:Int, wheelMode:Bool = false) -> some View {
        VStack(alignment:.leading) {
            Text(title).font(.headline)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:46),spacing:9)],spacing:10) {
                ForEach(Array(start..<(start+count)) + (wheelMode ? [] : start == 0 ? [41,42] : []),id:\.self) { i in
                    let selected = (wheelMode ? wheel : skin) == i
                    Button {
                        if wheelMode { wheel = i } else { skin = i }
                    } label: {
                        ZStack {
                            if wheelMode {
                                WheelFace().colorInvertIfDark(dark && i == 0)
                                    .colorMultiply(Finish.tint(i,dark:dark))
                            } else {
                                PlayerFinish(index:i).clipShape(RoundedRectangle(cornerRadius:10))
                            }
                            if selected {
                                Image(systemName:"checkmark.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white,.indigo).font(.title2).shadow(radius:2)
                            }
                        }.frame(height:48).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim:i == 0 ? NSLocalizedString("Original",comment:"") :
                        Self.label(i,wheelMode)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
    var body: some View {
        VStack {
            preview
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    choices("Wheel color",0,13,wheelMode:true)
                    choices("Patterns",0,21)
                    choices("Flat",21,10)
                    choices("Glow",31,10)
                    Button("Reset appearance") { skin = 0; wheel = 0 }.buttonStyle(.bordered)
                }.padding(.vertical)
            }
        }.padding(.horizontal).navigationTitle("Skins").navigationBarTitleDisplayMode(.inline).keepNavigationBarVisible()
    }
}
