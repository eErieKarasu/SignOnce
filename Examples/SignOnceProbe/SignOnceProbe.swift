import SwiftUI

@main
struct SignOnceProbe: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

struct ProbeView: View {
    @AppStorage("count") private var count = 0
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.seal").font(.largeTitle).foregroundStyle(.blue)
            Text("SignOnce Probe").font(.title.bold())
            Text("保存的计数  \(count)").monospacedDigit()
            Button("加一") { count += 1 }.buttonStyle(.borderedProminent)
            Text("更新或续签后重新打开，检查计数是否保留。")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding()
    }
}
