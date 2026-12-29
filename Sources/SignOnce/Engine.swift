import Foundation
import Darwin

final class Repository {
    let root: URL
    let snapshots: Snapshots
    let file: URL
    private let lock: Int32
    private let fm = FileManager.default

    init(root: URL) throws {
        self.root = root
        self.file = root.appendingPathComponent("library.json")
        self.snapshots = Snapshots(root: root.appendingPathComponent("Snapshots"))
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(root.appendingPathComponent("job.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Issue("无法写入 SignOnce 数据目录。") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw Issue("另一个 SignOnce 正在运行。") }
        lock = fd
        // The exclusive lock excludes a second worker. Discard interrupted, untrusted build trees only.
        let work = root.appendingPathComponent("Work")
        if let folders = try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil) {
            for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
                try? fm.removeItem(at: folder)
            }
        }
    }
    deinit { close(lock) }
    func load() throws -> Library {
        guard fm.fileExists(atPath: file.path) else { return Library() }
        do { return try JSONDecoder().decode(Library.self, from: Data(contentsOf: file)) }
        catch { throw Issue("无法读取项目记录，已停止写入。请检查 SignOnce 数据目录。") }
    }
    func save(_ library: Library) throws {
        try JSONEncoder().encode(library).write(to: file, options: .atomic)
    }
    func temporaryDirectory() throws -> URL {
        let url = root.appendingPathComponent("Work").appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum Command {
    case check, scheduled, add(Source), remove(UUID), toggle(UUID), clearPending(UUID)
    case select(Phone), xcode(String), notifications(Bool), run(Request)
}

struct Engine {
    let repo: Repository
    let tools: Tools
    let work: URL
    var progress: @Sendable (String) -> Void = { _ in }

    func inspect(_ project: Project, phone: Phone?) -> ObservationState {
        var state = ObservationState()
        if let phone {
            do {
                let app = try tools.installed(phone: phone, bundle: project.source.bundle)
                state.device = app.map(DeviceApp.present) ?? .absent
            } catch { state.issue = Issue.safe(error) }
        }
        if let current = project.current {
            let snapshot = current.snapshot
            let folder = repo.snapshots.folder(project.id, snapshot.digest)
            state.snapshotOK = (try? repo.snapshots.digest(folder)) == snapshot.digest
            if state.snapshotOK, snapshot.source.presentation == nil {
                // Older records predate app metadata. Read the verified copy, even if the working tree was renamed.
                let file = folder.appendingPathComponent(snapshot.source.url.lastPathComponent)
                state.legacyPresentation = try? snapshot.source.reread(at: file).presentation
            }
        }
        do {
            let source = try project.source.reread()
            guard source.team == project.source.team, source.bundle == project.source.bundle else {
                throw Issue("团队或应用标识已改变，请检查本地工程。")
            }
            state.local = source
            state.digest = try repo.snapshots.digest(source.directory)
        } catch {
            state.localIssue = (error as? Issue)?.text ?? "本地工程不可读，可从完整快照续签。"
        }
        return state
    }

    private func device(_ id: String) throws -> Phone {
        guard let phone = try tools.phones().first(where: { $0.id == id }), phone.available else { throw Issue.offline }
        guard phone.developer else { throw Issue("请在 iPhone 上启用开发者模式。") }
        return phone
    }

    static func reconcile(_ project: inout Project, phone: Phone, seen: DeviceApp, immediate: Bool = false) -> Bool {
        guard let pending = project.pending, pending.phoneID == phone.id, pending.receipt,
              let installed = seen.installed, installed.developer, installed.release == pending.snapshot.source.release,
              let index = project.history.firstIndex(where: { $0.id == pending.entryID }) else { return false }
        if let location = pending.receiptLocation {
            guard URL(string: location)?.standardizedFileURL.path == URL(string: installed.location)?.standardizedFileURL.path,
                  URL(string: location)?.isFileURL == true else { return false }
        } else if !immediate || installed == pending.before { return false }
        let date = immediate ? Date() : project.history[index].date
        project.history[index].date = date
        project.current = Confirmation(snapshot: pending.snapshot, phoneID: phone.id, installed: installed,
                                       expires: pending.expires, date: date)
        project.source = pending.snapshot.source
        project.history[index].status = .success
        let operation = project.history[index].action
        project.history[index].message = operation.title + "成功，已核对回执和设备版本。"
        if operation == .renew { project.renewed = date }
        project.warning = nil
        project.pending = nil
        return true
    }

    func perform(_ request: Request, report: inout Report, index: Int) throws {
        let project = report.library.projects[index]
        guard let display = report.observations[project.id], let phone = report.active,
              phone.id == request.phoneID, project.id == request.projectID, display.device == request.observed,
              request.observed != .unknown, project.pending == nil else { throw Issue.conflict }
        let decision = Decision(project: project, seen: display, phoneID: phone.id)
        let adopting = request.acknowledgeExternal && decision.external && decision.mayUpdate && request.action == .update
        guard decision.actions.contains(request.action) || adopting else { throw Issue.conflict }
        if request.automatic && (request.action != .renew || !decision.shouldRenew(now: Date())) { throw Issue.conflict }
        let source: Source
        let previous = decision.confirmed
        if request.action == .renew {
            guard let previous, request.digest == previous.snapshot.digest else { throw Issue.conflict }
            source = previous.snapshot.source
        } else {
            guard let local = display.local, request.digest == display.digest else { throw Issue.changed }
            source = local
        }

        var entry = Entry(action: request.action, automatic: request.automatic, release: source.release,
                          digest: request.digest, status: .failed, message: "")
        do {
            progress("正在核对 \(source.displayName) 的快照")
            let snapshot = Snapshot(source: source, digest: request.digest, toolchain: report.toolchain)
            let folder: URL
            if request.action == .renew {
                folder = repo.snapshots.folder(project.id, request.digest)
            } else {
                folder = try repo.snapshots.capture(project, digest: request.digest, source: source)
            }
            let copy = work.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: copy) }
            guard try repo.snapshots.digest(folder, copyTo: copy) == request.digest else { throw Issue.changed }
            let projectURL = copy.appendingPathComponent(source.url.lastPathComponent)
            let copied = try source.reread(at: projectURL)
            guard copied.appTarget == source.appTarget, copied.team == source.team, copied.extensions == source.extensions else {
                throw Issue.changed
            }
            progress("正在构建并验证 \(source.displayName)")
            let result = try tools.build(project: projectURL, source: source, phone: phone)
            entry.expires = result.expires
            guard result.expires > Date() else { throw Issue("签名已失效，已停止安装。") }
            if let previous, request.action == .renew, result.expires <= previous.expires {
                throw Issue("Xcode 未延长有效期，保留原版本，稍后重试。", attention: false)
            }
            if let previous, request.action == .update, result.expires < previous.expires {
                throw Issue("更新包的到期时间更早，已停止安装。")
            }
            // A build cannot switch the managed device or replace a different installation.
            let live = try device(phone.id)
            let before = try tools.installed(phone: live, bundle: source.bundle)
            guard before == request.observed.installed else { throw Issue.conflict }
            progress("正在\(request.action.title) \(source.displayName)")
            entry.date = Date()
            entry.status = .pending
            entry.message = Issue.unverified.text
            report.library.projects[index].pending = Pending(entryID: entry.id, phoneID: phone.id, snapshot: snapshot,
                                                            expires: result.expires, before: before)
            report.library.projects[index].history.insert(entry, at: 0)
            try repo.save(report.library)
            let receipt = try tools.install(result.app, phone: live, bundle: source.bundle)
            report.library.projects[index].pending?.receipt = true
            report.library.projects[index].pending?.receiptLocation = receipt.location
            try repo.save(report.library)
            progress("正在回读 \(source.displayName) 的版本")
            let after = try tools.installed(phone: live, bundle: source.bundle)
            let seen = after.map(DeviceApp.present) ?? .absent
            report.observations[project.id]?.device = seen
            guard Self.reconcile(&report.library.projects[index], phone: phone, seen: seen, immediate: true)
            else { throw Issue.unverified }
            report.observations[project.id]?.snapshotOK = true
        } catch {
            let issue = Issue.safe(error)
            if report.library.projects[index].pending == nil {
                entry.message = issue.text
                report.library.projects[index].history.insert(entry, at: 0)
            } else {
                report.library.projects[index].history[0].message = Issue.unverified.text + " " + issue.text
            }
            report.library.projects[index].warning = issue.text
            if issue == .conflict || issue == .offline { report.observations[project.id]?.device = .unknown }
            try repo.save(report.library)
            throw report.library.projects[index].pending != nil ? Issue.unverified : issue
        }
        try repo.save(report.library)
    }


    func check(library: Library, command: Command) throws -> Report {
        var report = Report(library: library)
        progress("正在检查设备与项目")
        do {
            report.toolchain = try tools.version()
            report.phones = try tools.phones()
            if report.library.phone == nil && report.phones.count == 1 {
                report.library.phone = report.phones.first
            }
            if let bound = report.library.phone {
                report.active = report.phones.first(where: { $0.id == bound.id && $0.available })
                if report.active == nil { report.issue = .offline }
                else if report.active?.developer == false { report.issue = Issue("请在 iPhone 上启用开发者模式。") }
                else { report.library.phone = report.active }
            } else if report.phones.count > 1 {
                report.issue = Issue("请在设置中选择目标 iPhone。")
            }
        } catch { report.issue = Issue.safe(error) }
        report.library.lastCheck = Date()
        for index in report.library.projects.indices {
            let project = report.library.projects[index]
            let state = inspect(project, phone: report.active)
            report.observations[project.id] = state
            report.library.projects[index].checked = Date()
            if let phone = report.active, project.pending != nil {
                _ = Self.reconcile(&report.library.projects[index], phone: phone, seen: state.device)
                if let current = report.library.projects[index].current {
                    let digest = current.snapshot.digest
                    report.observations[project.id]?.snapshotOK = (try? repo.snapshots.digest(repo.snapshots.folder(project.id, digest))) == digest
                }
            }
        }
        try repo.save(report.library)
        switch command {
        case .run(let request):
            guard let index = report.library.projects.firstIndex(where: { $0.id == request.projectID }) else { throw Issue.conflict }
            if let issue = report.observations[request.projectID]?.issue ?? report.issue {
                report.issue = issue
                break
            }
            do { try perform(request, report: &report, index: index) }
            catch { report.issue = Issue.safe(error) }
        case .scheduled:
            guard let phone = report.active else { break }
            report.library.lastSchedule = Date()
            try repo.save(report.library)
            for index in report.library.projects.indices {
                let p = report.library.projects[index]
                guard let state = report.observations[p.id], let current = p.current,
                      Decision(project: p, seen: state, phoneID: phone.id).shouldRenew(now: Date()) else { continue }
                let request = Request(projectID: p.id, action: .renew, observed: state.device,
                                      digest: current.snapshot.digest, phoneID: phone.id, automatic: true)
                do { try perform(request, report: &report, index: index) }
                catch { report.issue = Issue.safe(error) }
            }
        default: break
        }
        return report
    }
}

// All persistent mutations and blocking tool calls use one serial executor, outside the UI.
actor Coordinator {
    private let root: URL
    private var repository: Repository?
    init(root: URL) { self.root = root }

    func execute(_ command: Command, progress: @escaping @Sendable (String) -> Void) throws -> Report {
        if repository == nil { repository = try Repository(root: root) }
        guard let repo = repository else { throw Issue("无法打开数据目录。") }
        var library = try repo.load()
        switch command {
        case .add(let source):
            guard !library.manages(source) else { throw Issue("这个工程或应用标识已在管理中。") }
            guard (try? source.reread()) == source else {
                throw Issue("工程已变化或无法读取，请重新查找后再添加。")
            }
            library.projects.append(Project(source: source))
        case .remove(let id):
            library.projects.removeAll { $0.id == id }
        case .toggle(let id):
            if let index = library.projects.firstIndex(where: { $0.id == id }) { library.projects[index].automatic.toggle() }
        case .clearPending(let id):
            guard let i = library.projects.firstIndex(where: { $0.id == id }), let pending = library.projects[i].pending
            else { throw Issue.conflict }
            if let j = library.projects[i].history.firstIndex(where: { $0.id == pending.entryID }) {
                library.projects[i].history[j].status = .stopped
                library.projects[i].history[j].message = "已手动结束核实，来源需要重新确认。"
            }
            library.projects[i].current = nil
            library.projects[i].automatic = false
            library.projects[i].pending = nil
            library.projects[i].warning = nil
        case .select(let phone):
            guard !library.projects.contains(where: { $0.current != nil || $0.pending != nil })
            else { throw Issue("已有项目绑定了原 iPhone，不能切换设备。") }
            library.phone = phone
        case .notifications(let enabled): library.notifications = enabled
        case .xcode(let path): _ = try Runner.locate(path); library.developerDir = path
        default: break
        }
        try repo.save(library)
        let work = try repo.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        guard let developer = try? Runner.locate(library.developerDir) else {
            return Report(library: library, issue: Issue("请在设置中选择完整的 Xcode。"))
        }
        let client = Xcode(runner: Runner(developer: developer, work: work))
        return try Engine(repo: repo, tools: client, work: work, progress: progress).check(library: library, command: command)
    }
}
