import SwiftUI

@main
struct WidgetProbe: App {
    @AppStorage("count") private var count = 0

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Text("Widget Probe").font(.title.bold())
                Text("主应用构建号 \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")")
                Button("计数 +1（当前 \(count)）") { count += 1 }.buttonStyle(.borderedProminent)
                Text("在主屏幕添加 Widget Probe 小组件，核对扩展构建号。")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding()
        }
    }
}
