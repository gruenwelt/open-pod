import WidgetKit
import SwiftUI
import AppIntents

struct Entry:TimelineEntry { let date = Date() }
struct Provider:TimelineProvider {
    func placeholder(in context:Context) -> Entry { Entry() }
    func getSnapshot(in context:Context,completion:@escaping (Entry)->Void) { completion(Entry()) }
    func getTimeline(in context:Context,completion:@escaping (Timeline<Entry>)->Void) {
        completion(Timeline(entries:[Entry()],policy:.never))
    }
}
struct Controls:View {
    @Environment(\.widgetFamily) var family
    func control(_ action:PodAction,_ icon:String,_ label:String) -> some View {
        Button(intent:PodControl(action)) {
            Image(systemName:icon).font(.headline).frame(maxWidth:.infinity,minHeight:44)
                .background(.white.opacity(0.16),in:Capsule())
        }.buttonStyle(.plain).accessibilityLabel(Text(label))
    }
    var body:some View {
        VStack(spacing:6) {
            HStack {
                Label("Open Pod",systemImage:"waveform").font(.headline).minimumScaleFactor(0.75).lineLimit(1)
                Spacer(minLength:0)
            }
            HStack(spacing:4) {
                control(.previous,"backward.fill","Previous")
                control(.toggle,"playpause.fill","Play or pause")
                control(.next,"forward.fill","Next")
            }
            HStack(spacing:4) {
                control(.shuffle,"shuffle","Shuffle library")
                control(.downloads,"arrow.down.circle.fill","Downloads")
                if family == .systemMedium { control(.favorites,"heart.fill","Favorites") }
            }
        }.foregroundStyle(.white).containerBackground(for:.widget) {
            LinearGradient(colors:[Color(red:0.44,green:0.23,blue:0.83),Color(red:0.16,green:0.09,blue:0.35)],startPoint:.topLeading,endPoint:.bottomTrailing)
        }
    }
}
@main struct PodWidget:Widget {
    var body:some WidgetConfiguration {
        StaticConfiguration(kind:"PodControls",provider:Provider()) { _ in Controls() }
            .configurationDisplayName("Open Pod controls")
            .description("Control playback or start a mix from your library.")
            .supportedFamilies([.systemSmall,.systemMedium])
    }
}
