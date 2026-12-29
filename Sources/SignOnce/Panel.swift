import SwiftUI
import ServiceManagement

extension AppModel {
    var panelMessage: String? {
        guard !isBusy else { return nil }
        if let message = error ?? feedback { return message }
        if case .confirm = page { return nil }
        return report.issue?.attention == true ? report.issue?.text : nil
    }

    var panelHeight: CGFloat {
        if page != .home { return 516 }
        let extra: CGFloat = panelMessage == nil ? 0 : 46
        guard !projects.isEmpty else { return 408 + extra }
        let notes = projects.prefix(2).filter { decision($0).problem != nil }.count
        return min(590, 146 + 151 * CGFloat(projects.count) + CGFloat(notes) * 42 + extra)
    }
}

extension Date {
    var shortTime: String { formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))) }
    var clock: String { formatted(.dateTime.hour().minute().locale(Locale(identifier: "zh_CN"))) }
}

extension Color {
    static let ink = Color(nsColor: .controlBackgroundColor)
    static let edge = Color(nsColor: .separatorColor)
    static let brand = Color(red: 0.19, green: 0.35, blue: 0.89)
}

struct IconButton: View {
    let title: String
    let icon: String
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .background(.primary.opacity(hovering ? 0.09 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title).accessibilityLabel(title)
    }
}

struct PrimaryAction: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(large ? .body.weight(.semibold) : .callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 16 : 12)
            .frame(minHeight: large ? 32 : 24)
            .background((contrast == .increased ? Color.indigo : Color.brand).gradient, in: Capsule())
            .overlay(Capsule().fill(.black.opacity(configuration.isPressed ? 0.16 : 0)))
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.55)
    }
}

struct Panel: View {
    let model: AppModel
    @Environment(\.colorScheme) private var appearance
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(model: model)
            if let message = model.panelMessage {
                let success = model.feedback != nil && model.error == nil
                Label(message, systemImage: success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background((success ? Color.green : .orange).opacity(0.13), in: .rect(cornerRadius: 10))
                    .padding(.horizontal, 14).padding(.bottom, 6)
            }
            switch model.page {
            case .home:
                DeviceBar(model: model)
                if model.projects.isEmpty {
                    Welcome(model: model)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(model.projects) { project in
                                ProjectCard(model: model, project: project, state: model.decision(project))
                            }
                        }.padding(.horizontal, 14).padding(.vertical, 10)
                    }
                }
            case .settings: Preferences(model: model)
            case .discovery, .selection: FoundProjects(model: model).id(model.page == .discovery)
            case .history(let id): History(model: model, id: id)
            case .confirm(let view): Review(model: model, view: view)
            case .remove(let id): Removal(model: model, id: id, pending: false)
            case .abandon(let id): Removal(model: model, id: id, pending: true)
            }
            PanelFooter(model: model)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .top) {
            LinearGradient(colors: [Color.blue.opacity(appearance == .dark ? 0.10 : 0.055), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 182)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.82))
        .onExitCommand {
            if model.page == .home { NSApp.keyWindow?.performClose(nil) }
            else { model.navigate(.home) }
        }
    }
}

private struct PanelHeader: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 7) {
            if model.page == .home {
                SignOnceMark().frame(width: 27, height: 27)
            } else {
                IconButton(title: "返回项目列表", icon: "chevron.left") { model.navigate(.home) }
            }
            Text(model.page.heading).font(.system(.title2, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if model.page == .home {
                if !model.projects.isEmpty {
                    Button(action: model.showDiscovery) {
                        HStack(spacing: 4) {
                            Label("自动发现项目", systemImage: "magnifyingglass")
                            if !model.candidates.isEmpty {
                                Text("\(model.candidates.count)").font(.caption.bold()).monospacedDigit()
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(.tint.opacity(0.13), in: Capsule())
                            }
                        }
                    }.buttonStyle(.link).keyboardShortcut("f")
                    IconButton(title: "添加项目", icon: "plus") { model.choose() }
                        .keyboardShortcut("o").disabled(model.isBusy)
                }
                IconButton(title: "设置", icon: "gearshape") { model.navigate(.settings) }.keyboardShortcut(",")
            } else if model.page == .discovery {
                Button("选择项目…", systemImage: "folder") { model.choose() }
                    .disabled(model.isBusy).keyboardShortcut("o")
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }
}

private struct DeviceBar: View {
    let model: AppModel
    var body: some View {
        let active = model.phone
        let ready = active?.developer == true && !model.report.observations.values.contains { $0.device == .unknown }
        let name = active?.name ?? model.report.library.phone?.name ?? "iPhone"
        Button { model.navigate(.settings) } label: {
            HStack(spacing: 8) {
                Image(systemName: "iphone").font(.title3)
                Text(name).lineLimit(1).fontWeight(.medium)
                Spacer()
                Circle().fill(ready ? .green : .secondary).frame(width: 7, height: 7)
                Text(ready ? (active?.link ?? "") + "已连接" : (model.isBusy ? "检查中" : (active == nil ? "等待连接" : "待检查")))
                    .foregroundStyle(.secondary).font(.callout)
                Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 12)).contentShape(.rect)
        }.buttonStyle(.plain).padding(.horizontal, 14).help("设备与连接设置")
    }
}

private struct Welcome: View {
    let model: AppModel
    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var content: some View {
        let count = model.candidates.count
        let unavailable = model.search.result.unavailable.count
        return VStack(spacing: 0) {
            WelcomeArt().frame(width: 216, height: 104).padding(.bottom, 10)
            Group {
                if count > 0 { Text("发现 \(count) 个可添加的项目") }
                else if unavailable > 0 { Text("发现 \(unavailable) 个 iOS 工程") }
                else { Text("添加第一个项目") }
            }.font(.title2.bold())
            Text(count == 0 && unavailable > 0
                 ? "这些工程暂时无法添加。\n打开「自动发现项目」查看原因和工程位置。"
                 : "自动查找这台 Mac 上的 Xcode 工程。\n首次安装后，SignOnce 会在到期前自动续签。")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            HStack(spacing: 14) {
                Button(action: model.showDiscovery) {
                    Label("自动发现项目", systemImage: "magnifyingglass")
                }.buttonStyle(PrimaryAction(large: true)).keyboardShortcut("f")
                Button("选择项目…") { model.choose() }
                    .buttonStyle(.link).keyboardShortcut("o").disabled(model.isBusy)
            }.padding(.top, 18)
        }.padding(.vertical, 12)
    }
}

private struct WelcomeArt: View {
    var body: some View {
        ZStack {
            Canvas { ctx, size in
                for x in stride(from: 8, through: Int(size.width) - 6, by: 12) {
                    for y in stride(from: 11, through: Int(size.height) - 6, by: 12) {
                        let distance = hypot((Double(x) - 108) / 110, (Double(y) - 52) / 65)
                        let dot = Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2))
                        ctx.fill(dot, with: .color(.blue.opacity(max(0, 0.5 - distance * 0.39))))
                    }
                }
            }
            RoundedRectangle(cornerRadius: 13).fill(.blue.opacity(0.21))
                .frame(width: 70, height: 78).rotationEffect(.degrees(-15)).offset(x: -14, y: 1)
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(LinearGradient(colors: [Color(red: 0.29, green: 0.75, blue: 1), .brand],
                                                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.45), lineWidth: 1).padding(5)
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.white)
            }.frame(width: 71, height: 80).rotationEffect(.degrees(8)).shadow(color: .blue.opacity(0.22), radius: 9, y: 5)
            SignOnceMark().frame(width: 34, height: 34)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.12), radius: 3, y: 2).offset(x: 34, y: 27)
        }.accessibilityHidden(true)
    }
}

private struct PanelFooter: View {
    let model: AppModel
    var body: some View {
        Divider()
        HStack(spacing: 7) {
            if model.page == .discovery {
                if model.search.task != nil {
                    ProgressView().controlSize(.small)
                    Text("正在搜索这台 Mac…")
                } else {
                    Button("重新搜索", systemImage: "arrow.clockwise") { model.search.refresh(excluding: model.root) }
                        .keyboardShortcut("r")
                }
                if let busy = model.busy {
                    Text(busy).lineLimit(1).truncationMode(.middle)
                } else if model.search.task == nil {
                    Text("这台 Mac · Spotlight")
                }
            } else if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).lineLimit(1).truncationMode(.middle)
            } else {
                IconButton(title: "检查设备和全部项目", icon: "arrow.clockwise") { model.submit(.check) }
                    .keyboardShortcut("r")
                Text(model.report.library.lastCheck.map { "上次检查 " + $0.clock } ?? "尚未检查")
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            if model.page == .home && !model.projects.isEmpty {
                Text("\(model.projects.count) 个项目").padding(.trailing, 4)
            }
            IconButton(title: "退出 SignOnce", icon: "power") { NSApp.terminate(nil) }
                .disabled(model.isBusy).keyboardShortcut("q")
        }
        .foregroundStyle(.secondary).font(.callout).padding(.horizontal, 12).frame(height: 42)
    }
}
