import SwiftUI
import WidgetKit

struct ProbeEntry: TimelineEntry {
    let date = Date()
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> ProbeEntry { ProbeEntry() }
    func getSnapshot(in context: Context, completion: @escaping (ProbeEntry) -> Void) { completion(ProbeEntry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ProbeEntry>) -> Void) {
        completion(Timeline(entries: [ProbeEntry()], policy: .never))
    }
}

@main
struct ProbeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ProbeWidget", provider: Provider()) { _ in
            VStack(alignment: .leading, spacing: 6) {
                Label("Widget Probe", systemImage: "checkmark.seal").font(.headline)
                Text("扩展构建号 \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")")
            }.containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Widget Probe")
        .description("核对扩展与主应用的构建号。")
        .supportedFamilies([.systemSmall])
    }
}
