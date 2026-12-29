import Foundation

struct Issue: LocalizedError, Equatable {
    let text: String
    var attention: Bool
    init(_ text: String, attention: Bool = true) {
        self.text = text
        self.attention = attention
    }
    var errorDescription: String? { text }
    static let offline = Issue("等待原 iPhone 重新连接", attention: false)
    static let conflict = Issue("设备上的应用已变化，请重新核对版本和来源。")
    static let changed = Issue("本地项目已变化，请重新检查后再确认。")
    static let unverified = Issue("安装结果待核实，请连接原 iPhone 后重新检查。")
    static func safe(_ error: Error) -> Issue {
        if let issue = error as? Issue { return issue }
        // System error descriptions and userInfo can contain paths, account names and device IDs.
        if let error = error as? CocoaError {
            switch error.code {
            case .fileReadNoPermission: return Issue("没有读取权限，请检查工程和快照目录的访问权限。")
            case .fileWriteNoPermission, .fileWriteVolumeReadOnly: return Issue("无法写入文件，请检查目标目录是否可写。")
            case .fileWriteOutOfSpace: return Issue("磁盘空间不足，请释放空间后重试。")
            case .fileNoSuchFile, .fileReadNoSuchFile: return Issue("找不到所需文件，请重新检查项目。")
            case .propertyListReadCorrupt, .propertyListReadUnknownVersion: return Issue("无法解析数据，请检查文件格式。")
            default: break
            }
        }
        return Issue("操作失败（错误码 \((error as NSError).code)），请重新检查后再试。")
    }
}

struct Release: Codable, Equatable {
    let version: String
    let build: String
    var label: String { "\(version) (\(build))" }
    func older(than other: Release) -> Bool {
        if version == other.version { return build.compare(other.build, options: .numeric) == .orderedAscending }
        return version.compare(other.version, options: .numeric) == .orderedAscending
    }
}

struct BundleTarget: Codable, Equatable {
    let name: String
    let bundle: String
    let release: Release
}

struct Source: Codable, Equatable, Identifiable {
    var id: String { path }
    var path: String
    let name: String
    var scheme: String
    private(set) var team: String
    let bundle: String
    let release: Release
    var schemes: [String]
    var scripts: Bool
    // Older snapshots only contain the main application.
    var embeddedExtensions: [BundleTarget]? = nil
    var extensions: [BundleTarget] { embeddedExtensions ?? [] }
    var appTarget: BundleTarget { BundleTarget(name: name, bundle: bundle, release: release) }
    // Absent in older records and in projects that declare their own team.
    private(set) var teamChosenLocally: Bool?
    // Keep the Xcode target name separate from the user-facing application name.
    var presentation: AppPresentation?
    var displayName: String { presentation?.name ?? name }
    var selectedTeam: String? { teamChosenLocally == true ? team : nil }
    var url: URL { URL(fileURLWithPath: path) }
    var directory: URL { url.deletingLastPathComponent() }

    func selectingTeam(_ input: String) -> Self? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard team.isEmpty, trimmed.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let id = trimmed.uppercased()
        guard DevelopmentTeams.isValid(id) else { return nil }
        var choice = self
        choice.team = id
        choice.teamChosenLocally = true
        return choice
    }

    func reread(at copy: URL? = nil) throws -> Self {
        try Discovery.read(copy ?? url, scheme: scheme, selectedTeam: selectedTeam)
    }
}

struct Phone: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let transport: String
    var available: Bool
    var developer: Bool
    var link: String { transport == "localNetwork" ? "无线" : "USB" }
}

struct Installed: Codable, Equatable {
    let release: Release
    let location: String
    let developer: Bool
}

enum Action: String, Codable, CaseIterable {
    case install = "安装应用", renew = "一键续签", update = "更新应用"
    var title: String {
        switch self { case .install: "安装"; case .renew: "续签"; case .update: "更新" }
    }
}

struct Snapshot: Codable, Equatable {
    let source: Source
    let digest: String
    let toolchain: String
}

struct Confirmation: Codable, Equatable {
    let snapshot: Snapshot
    let phoneID: String
    let installed: Installed
    let expires: Date
    let date: Date
}

struct Entry: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    let action: Action
    var automatic: Bool
    let release: Release
    let digest: String
    var expires: Date?
    var status: Status
    var message: String
    enum Status: String, Codable {
        case failed = "失败", pending = "待核实", success = "成功", stopped = "未确认"
    }
}

// Persist the intention before asking CoreDevice to install. Never replay it on launch.
struct Pending: Codable {
    let entryID: UUID
    let phoneID: String
    let snapshot: Snapshot
    let expires: Date
    let before: Installed?
    var receipt: Bool = false
    var receiptLocation: String?
}

struct Project: Codable, Identifiable {
    var id = UUID()
    var source: Source
    var automatic = true
    var current: Confirmation?
    var pending: Pending?
    var renewed: Date?
    var checked: Date?
    var history: [Entry] = []
    var warning: String?
}

struct Library: Codable {
    var phone: Phone?
    var projects: [Project] = []
    var developerDir: String?
    var notifications = false
    var lastCheck: Date?
    var lastSchedule: Date?

    func manages(_ source: Source) -> Bool {
        projects.contains { $0.source.bundle == source.bundle || $0.source.path == source.path }
    }
}

enum DeviceApp: Equatable {
    case unknown, absent, present(Installed)
    var installed: Installed? {
        if case let .present(value) = self { return value }
        return nil
    }
}

struct ObservationState {
    var device: DeviceApp = .unknown
    var local: Source?
    var digest: String?
    var localIssue: String?
    var issue: Issue?
    var snapshotOK = false
    var legacyPresentation: AppPresentation?
}

struct Report {
    var library = Library()
    var phones: [Phone] = []
    var active: Phone?
    var observations: [UUID: ObservationState] = [:]
    var issue: Issue?
    var toolchain = ""
}

struct Decision {
    var project: Project
    var seen: ObservationState
    var phoneID: String?
    var confirmed: Confirmation? {
        guard let value = project.current, value.phoneID == phoneID,
              value.installed.developer, seen.device == .present(value.installed),
              project.pending == nil else { return nil }
        return value
    }
    var displayedConfirmation: Confirmation? {
        confirmed ?? (seen.device == .unknown ? project.current : nil)
    }
    var displaySource: Source {
        guard var saved = displayedConfirmation?.snapshot.source else { return seen.local ?? project.source }
        if saved.presentation == nil { saved.presentation = seen.legacyPresentation }
        // Don't resolve a missing snapshot's icon against a newer working tree.
        if !seen.snapshotOK { saved.presentation = AppPresentation(name: saved.displayName, icon: nil) }
        return saved
    }
    func iconRoot(in library: URL) -> URL? {
        guard let saved = displayedConfirmation?.snapshot, seen.snapshotOK else { return nil }
        return Snapshots(root: library.appendingPathComponent("Snapshots")).folder(project.id, saved.digest)
    }
    var external: Bool { seen.device.installed != nil && confirmed == nil && project.pending == nil }
    var mayUpdate: Bool {
        guard let local = seen.local, seen.digest != nil,
              let app = seen.device.installed, app.developer else { return false }
        return !local.release.older(than: app.release)
    }
    var actions: [Action] {
        guard phoneID != nil, project.pending == nil else { return [] }
        switch seen.device {
        case .unknown: return []
        case .absent: return seen.digest == nil ? [] : [.install]
        case .present:
            guard let confirmed else { return [] }
            var result: [Action] = seen.snapshotOK ? [.renew] : []
            if mayUpdate && (seen.digest != confirmed.snapshot.digest || !seen.snapshotOK) { result.append(.update) }
            return result
        }
    }
    func shouldRenew(now: Date) -> Bool {
        guard project.automatic, actions.contains(.renew), let confirmed else { return false }
        return confirmed.expires.timeIntervalSince(now) <= 72 * 3600
    }
    var problem: String? {
        if let issue = seen.issue { return issue.text }
        if project.pending != nil { return Issue.unverified.text }
        if let app = seen.device.installed, !app.developer { return "设备上的应用并非开发版，已停止覆盖。" }
        if external { return "来源未确认，自动续签已暂停。" }
        if confirmed != nil && !seen.snapshotOK { return "已保存的快照缺失或已改变，无法续签。" }
        if let local = seen.local, let app = seen.device.installed, local.release.older(than: app.release) {
            return "本地版本更旧，已阻止降级。"
        }
        return project.warning ?? seen.localIssue
    }
}

struct Request {
    let projectID: UUID
    let action: Action
    let observed: DeviceApp
    let digest: String
    let phoneID: String
    var automatic = false
    var acknowledgeExternal = false
}
