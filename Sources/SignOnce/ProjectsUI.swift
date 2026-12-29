import SwiftUI

struct ProjectGlyph: View {
    let source: Source
    var iconRoot: URL?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @State private var thumbnail: CGImage?

    private struct Request: Equatable {
        let icon: AppIcon
        let root: URL
        let dark: Bool
        let pixels: Int
    }

    var body: some View {
        let request = source.presentation?.icon.map {
            Request(icon: $0, root: iconRoot ?? source.directory, dark: scheme == .dark, pixels: Int(36 * scale))
        }
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: scale).resizable().scaledToFill()
            } else {
                let palette: [Color] = [.indigo, .blue, .teal, .purple, .pink, .orange]
                let index = source.bundle.utf8.reduce(0) { ($0 + Int($1)) % palette.count }
                Text(String(source.displayName.prefix(1)).uppercased())
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .foregroundStyle(.white).frame(width: 36, height: 36)
                    .background(palette[index].gradient)
            }
        }
        .frame(width: 36, height: 36).clipShape(.rect(cornerRadius: 10))
        .accessibilityHidden(true)
        .task(id: request) {
            thumbnail = nil
            guard let request else { return }
            let image = await Task.detached(priority: .userInitiated) {
                request.icon.thumbnail(in: request.root, darkMode: request.dark, pixels: request.pixels)
            }.value
            if !Task.isCancelled { thumbnail = image }
        }
    }
}

struct ProjectCard: View {
    let model: AppModel
    let project: Project
    let state: Decision

    var body: some View {
        let current = state.displayedConfirmation
        let source = state.displaySource
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ProjectGlyph(source: source, iconRoot: state.iconRoot(in: model.root))
                    .id(current?.snapshot.digest ?? state.seen.digest)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.displayName).lineLimit(1).font(.headline).help(source.displayName)
                    Text(version(current)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let current { Lifetime(current: current) }
                Menu {
                    Button("版本历史与诊断", systemImage: "clock.arrow.circlepath") { model.navigate(.history(project.id)) }
                    Button(project.automatic ? "暂停自动续签" : "恢复自动续签",
                           systemImage: project.automatic ? "pause.circle" : "play.circle") { model.submit(.toggle(project.id)) }
                    Button("重新检查", systemImage: "arrow.clockwise") { model.submit(.check) }
                    if project.pending != nil {
                        Button("结束待核实状态") { model.navigate(.abandon(project.id)) }
                    }
                    Divider()
                    Button("移出管理…", systemImage: "minus.circle", role: .destructive) { model.navigate(.remove(project.id)) }
                } label: {
                    Image(systemName: "ellipsis").font(.body.bold()).frame(width: 22, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(source.displayName + " 的更多操作").disabled(model.isBusy)
            }
            HStack(spacing: 18) {
                InfoColumn(title: "上次续签", value: project.renewed?.shortTime ?? "尚未续签")
                InfoColumn(title: state.seen.device == .unknown ? "上次确认的到期时间" : "到期时间", value: current?.expires.shortTime ?? "未知")
            }
            if let problem = state.problem {
                Label(problem, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                let paused = !project.automatic || state.external || project.pending != nil
                Label(paused ? "已暂停" : "自动续签", systemImage: paused ? "pause.circle" : "arrow.triangle.2.circlepath")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if state.external && state.mayUpdate {
                    Button("核对更新来源…") { model.start(.update, project: project, external: true) }
                }
                if state.actions.contains(.update) {
                    Button(Action.update.rawValue) { model.start(.update, project: project) }
                }
                if let action = state.actions.first(where: { $0 != .update }) {
                    Button(action.rawValue) { model.start(action, project: project) }.buttonStyle(PrimaryAction())
                }
                if project.pending != nil {
                    Button("重新核实") { model.submit(.check) }
                }
                if state.seen.device == .unknown { Text("等待设备").font(.callout).foregroundStyle(.secondary) }
            }
            .disabled(model.isBusy)
        }
        .padding(14).background(Color.ink.opacity(0.78), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.edge.opacity(0.38), lineWidth: 0.8))
    }
    private func version(_ last: Confirmation?) -> String {
        switch state.seen.device {
        case .absent: return "未安装 · 本地 " + (state.seen.local ?? project.source).release.label
        case .unknown: return last.map { "上次确认 " + $0.installed.release.label } ?? "未核实版本"
        case .present(let app): return app.release.label
        }
    }
}

private struct InfoColumn: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

private struct Lifetime: View {
    let current: Confirmation
    var body: some View {
        let left = current.expires.timeIntervalSinceNow
        let span = max(1, current.expires.timeIntervalSince(current.date))
        let label = left <= 0 ? "已到期" : (left < 86400 ? "剩 \(Int(ceil(left / 3600))) 小时" : "剩 \(Int(ceil(left / 86400))) 天")
        HStack(spacing: 6) {
            ZStack {
                Circle().stroke(.secondary.opacity(0.18), lineWidth: 3)
                Circle().trim(from: 0, to: min(1, max(0, left / span)))
                    .stroke(left <= 0 ? Color.red : (left <= 259200 ? .orange : .mint), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }.frame(width: 15, height: 15).accessibilityHidden(true)
            Text(label).font(.callout.weight(.medium)).monospacedDigit()
        }.help(current.snapshot.source.extensions.isEmpty
               ? "根据上次确认安装的描述文件计算" : "按上次确认安装的主应用和所有扩展中最早的到期时间计算")
    }
}

struct FoundProjects: View {
    let model: AppModel
    @State private var filter = ""
    @State private var showSkipped = false
    @State private var certificateTeams: [String]?

    var body: some View {
        let global = model.page == .discovery
        let result = global ? model.search.result.matching(filter) : model.selection
        let searching = global ? model.search.task != nil : model.isBusy
        let matches = global ? result.sources.filter { !model.report.library.manages($0) } : result.sources
        let needsTeam = matches.contains { $0.team.isEmpty && !model.report.library.manages($0) }
        let suggestions = Set(certificateTeams ?? []).union(model.projects.map(\.source.team)).sorted()
        let unavailable = result.unavailable
        let skipped = result.skipped
        if global {
            TextField("搜索项目名称、应用标识或路径", text: $filter)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 16).padding(.bottom, 6)
            Text("只显示 SignOnce 能访问的索引结果。若缺少「文稿」等目录中的工程，可用「选择项目」指定文件夹。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 4)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if global, let error = model.search.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                } else if !searching && matches.isEmpty && unavailable.isEmpty {
                    if global && !result.sources.isEmpty {
                        Text("找到的可用工程均已在管理中").font(.headline)
                    } else if !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("没有匹配的项目").font(.headline)
                    } else {
                        Text("没有找到可管理的 iOS 工程").font(.headline)
                    }
                } else if !matches.isEmpty {
                    Text("确认添加后才会纳入管理。添加时不会构建或安装应用。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(matches) { source in
                    FoundItem(model: model, source: source, suggestions: suggestions).disabled(searching)
                }
                if !unavailable.isEmpty {
                    Text("暂不可添加（\(unavailable.count)）").font(.headline).accessibilityAddTraits(.isHeader)
                }
                ForEach(unavailable) { project in
                    UnavailableItem(project: project)
                }
                if !skipped.isEmpty {
                    DisclosureGroup("已跳过 \(skipped.count) 项", isExpanded: $showSkipped) {
                        Text(skipped.joined(separator: "\n\n"))
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onAppear { if matches.isEmpty && unavailable.isEmpty { showSkipped = true } }
                }
                if !global {
                    Button("选择其他工程或目录…") { model.choose() }.disabled(model.isBusy)
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .task(id: needsTeam) {
            guard needsTeam, certificateTeams == nil else { return }
            certificateTeams = await Task.detached(priority: .userInitiated) { DevelopmentTeams.localIDs() }.value
        }
    }
}

private struct UnavailableItem: View {
    let project: UnavailableProject
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(project.name).font(.headline).lineLimit(2)
                Spacer()
                IconButton(title: "在访达中显示 " + project.name, icon: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)])
                }
            }
            if !project.bundle.isEmpty { Text(project.bundle).textSelection(.enabled) }
            if !project.schemes.isEmpty {
                Text("Scheme  \(project.schemes.joined(separator: "、"))").font(.callout)
            }
            Text((project.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Label(project.reason, systemImage: "info.circle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.ink.opacity(0.75), in: .rect(cornerRadius: 12))
    }
}

private struct FoundItem: View {
    let model: AppModel
    let source: Source
    let suggestions: [String]
    @State private var selected: String?
    @State private var teamID = ""
    var body: some View {
        let managed = model.report.library.manages(source)
        let scheme = selected.flatMap { source.schemes.contains($0) ? $0 : nil } ?? source.scheme
        let candidate = source.team.isEmpty ? source.selectingTeam(teamID) : source
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ProjectGlyph(source: source)
                VStack(alignment: .leading) {
                    Text(source.displayName).font(.headline)
                    Text(source.release.label).foregroundStyle(.secondary)
                }
                Spacer()
                Button(managed ? "已添加" : "添加") {
                    guard var choice = candidate else { return }
                    choice.scheme = scheme
                    model.submit(.add(choice))
                }.disabled(managed || model.isBusy || candidate == nil).buttonStyle(PrimaryAction())
                    .accessibilityLabel((managed ? "已添加 " : "添加 ") + source.displayName)
            }
            Text(source.bundle).textSelection(.enabled)
            Text((source.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if source.schemes.count > 1 {
                Picker("Scheme", selection: Binding(get: { scheme }, set: { selected = $0 })) {
                    ForEach(source.schemes, id: \.self) { item in Text(item) }
                }.disabled(managed)
            } else {
                LabeledContent("Scheme", value: scheme).font(.callout)
            }
            if !source.extensions.isEmpty {
                LabeledContent("应用扩展", value: source.extensions.map(\.name).joined(separator: "、")).font(.callout)
            }
            if source.team.isEmpty && !managed {
                Divider()
                TeamSelection(teamID: $teamID, suggestions: suggestions, valid: candidate != nil)
                    .disabled(model.isBusy)
            } else if !source.team.isEmpty {
                LabeledContent("开发团队", value: source.team).font(.callout)
            }
        }.padding(12).background(Color.ink.opacity(0.75), in: .rect(cornerRadius: 12))
    }
}

private struct TeamSelection: View {
    @Binding var teamID: String
    let suggestions: [String]
    let valid: Bool

    var body: some View {
        HStack {
            Text("开发团队").font(.callout)
            TextField("10 位团队 ID", text: $teamID)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                .accessibilityLabel("开发团队 ID")
            if !suggestions.isEmpty {
                Menu("选择…") {
                    ForEach(suggestions, id: \.self) { id in
                        Button(id) { teamID = id }
                    }
                }.fixedSize().accessibilityLabel("选择开发团队")
            }
        }
        if !teamID.isEmpty && !valid {
            Text("团队 ID 应为 10 位英文字母或数字。").font(.caption).foregroundStyle(.red)
        } else {
            Text("Release 未设置开发团队。添加后，团队 ID 仅保存在 SignOnce 中。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ExtensionDetails: View {
    let targets: [BundleTarget]

    var body: some View {
        if !targets.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("应用扩展").font(.headline)
                ForEach(targets, id: \.bundle) { target in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(target.name)
                            Spacer()
                            Text(target.release.label).monospacedDigit()
                        }
                        Text(target.bundle).foregroundStyle(.secondary).textSelection(.enabled)
                    }.accessibilityElement(children: .combine)
                }
                Text("主应用与扩展一起续签，以最早到期的时间为准。").font(.caption).foregroundStyle(.secondary)
            }.font(.callout)
        }
    }
}

struct Review: View {
    let model: AppModel
    let view: RequestView
    var body: some View {
        let source = view.source
        let req = view.request
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ProjectGlyph(source: source)
                    VStack(alignment: .leading) {
                        Text(source.displayName).font(.title3.bold())
                        Text(source.bundle).foregroundStyle(.secondary)
                    }
                }
                if req.acknowledgeExternal {
                    Label("当前安装来源未知。请确认其他服务已停止维护此应用，再覆盖手机上的版本。", systemImage: "exclamationmark.triangle")
                }
                GroupBox {
                    VStack(spacing: 7) {
                        LabeledContent("设备", value: model.phone?.name ?? "等待连接")
                        if let installed = req.observed.installed { LabeledContent("当前版本", value: installed.release.label) }
                        LabeledContent("将安装", value: source.release.label)
                        LabeledContent("团队", value: source.team)
                        LabeledContent("Scheme", value: source.scheme)
                        LabeledContent("快照", value: String(req.digest.prefix(12)))
                    }.labeledContentStyle(DetailStyle()).padding(6)
                }
                ExtensionDetails(targets: source.extensions)
                Text(source.directory.path).font(.callout).textSelection(.enabled)
                Text("将复制此目录的项目文件并通过 Xcode 自动签名。构建可运行项目脚本，请仅信任熟悉的源码。核验成功后，续签会使用这份快照。")
                    .font(.callout).foregroundStyle(.secondary).lineSpacing(2)
                if source.scripts { Label("此工程包含自定义构建脚本", systemImage: "terminal").font(.callout.bold()) }
                HStack {
                    Spacer()
                    Button("取消") { model.navigate(.home) }
                    Button("信任并" + req.action.title) {
                        model.navigate(.home)
                        model.submit(.run(req))
                    }.buttonStyle(PrimaryAction())
                    .disabled(model.isBusy || model.phone?.id != req.phoneID)
                }
            }.padding(.horizontal, 18).padding(.vertical, 8)
        }
    }
}

struct DetailStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.label.foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 6)
            configuration.content.multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
