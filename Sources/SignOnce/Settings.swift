import SwiftUI
import ServiceManagement

struct Preferences: View {
    let model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: Binding(get: { model.login == .enabled }, set: model.toggleLogin)) {
                            Text("登录时启动 SignOnce").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if model.login == .requiresApproval {
                            Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
                        }
                        Divider()
                        Toggle(isOn: Binding(get: { model.report.library.notifications }, set: model.toggleNotifications)) {
                            Text("需要处理时通知我").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text("运行期间每小时检查一次，到期前 72 小时开始续签。退出应用会停止后台检查。").font(.callout).foregroundStyle(.secondary)
                    }.toggleStyle(.switch).controlSize(.small).padding(6)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("目标设备", systemImage: "iphone").font(.headline)
                            Spacer()
                            Button("检查连接") { model.submit(.check) }
                        }
                        if model.report.phones.isEmpty { Text("请先通过 Xcode 配对 iPhone 并开启开发者模式。") }
                        ForEach(model.report.phones) { phone in
                            HStack {
                                Text(phone.name).lineLimit(1)
                                Text("···" + phone.id.suffix(4)).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if phone.id == model.report.library.phone?.id {
                                    Label("已选择", systemImage: "checkmark.circle").font(.callout)
                                } else {
                                    Button("选择") { model.submit(.select(phone)) }.disabled(!model.canSelect)
                                }
                            }
                        }
                        if !model.canSelect {
                            Text("已有应用绑定此 iPhone，切换设备前请先移出管理。").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(6)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Xcode", systemImage: "hammer").font(.headline)
                            Spacer()
                            Button("选择…") { model.choose(xcode: true) }
                        }
                        Text(model.report.toolchain.isEmpty ? "未识别完整 Xcode" : model.report.toolchain)
                        Text("账户登录与双重认证均在 Xcode 中完成。").font(.callout).foregroundStyle(.secondary)
                    }.padding(6)
                }
                HStack {
                    Button("打开数据目录") { NSWorkspace.shared.open(model.root) }
                    Spacer()
                    Text("SignOnce 0.1").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).padding(.vertical, 6).disabled(model.isBusy)
        }
    }
}

struct History: View {
    let model: AppModel
    let id: UUID
    var body: some View {
        if let project = model.projects.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.decision(project).displaySource.displayName).font(.title3.bold())
                    Text(project.source.bundle).font(.callout).textSelection(.enabled)
                    Text(project.source.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    LabeledContent("上次检查", value: project.checked?.shortTime ?? "尚未检查")
                    LabeledContent("构建方案", value: project.source.scheme)
                    LabeledContent(project.source.selectedTeam == nil ? "开发团队" : "开发团队（SignOnce）", value: project.source.team)
                    ExtensionDetails(targets: project.source.extensions)
                    if let current = project.current {
                        LabeledContent("上次确认的快照", value: String(current.snapshot.digest.prefix(12)))
                        Text(current.snapshot.toolchain).font(.caption).foregroundStyle(.secondary)
                    }
                    if let problem = model.decision(project).problem {
                        Label(problem, systemImage: "info.circle").font(.callout)
                    }
                    Divider()
                    if project.history.isEmpty { Text("还没有安装、更新或续签记录。").foregroundStyle(.secondary) }
                    ForEach(project.history) { entry in
                        HistoryItem(entry: entry)
                    }
                }.labeledContentStyle(DetailStyle()).padding(.horizontal, 18).padding(.vertical, 8)
            }
        }
    }
}

private struct HistoryItem: View {
    let entry: Entry
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label((entry.automatic ? "自动" : "") + entry.action.title + " · " + entry.status.rawValue,
                      systemImage: entry.status == .success ? "checkmark.circle" : "exclamationmark.circle").font(.headline)
                Spacer()
                Text(entry.date.shortTime).font(.caption)
            }
            Text(entry.release.label + " · " + String(entry.digest.prefix(12))).font(.system(.caption, design: .monospaced))
            if let date = entry.expires { Text("构建包到期时间  " + date.shortTime).font(.callout) }
            Text(entry.message).foregroundStyle(.secondary).font(.callout).textSelection(.enabled)
            Divider().padding(.top, 5)
        }
    }
}

struct Removal: View {
    let model: AppModel
    let id: UUID
    let pending: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let project = model.projects.first(where: { $0.id == id }) {
                Text(model.decision(project).displaySource.displayName).font(.title2.bold())
                Text(pending ? "无法取得可信回执时，可以结束核实。自动续签将暂停，现有记录将保留。下次更新时需要重新确认源码。"
                     : "将从列表移除项目和操作记录，并停止自动续签。手机上的应用和开发目录不受影响。已保存的源码快照仍在本机数据目录中。")
                HStack {
                    Button("取消") { model.navigate(.home) }
                    Spacer()
                    Button(pending ? "结束核实" : "移出管理", role: .destructive) {
                        model.navigate(.home)
                        model.submit(pending ? .clearPending(id) : .remove(id))
                    }.disabled(model.isBusy)
                }
            }
        }.padding(22).frame(maxHeight: .infinity)
    }
}
