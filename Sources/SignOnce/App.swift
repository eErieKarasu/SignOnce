import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications
import UniformTypeIdentifiers

enum Page: Equatable {
    case home, settings, discovery, selection, history(UUID), confirm(RequestView), remove(UUID), abandon(UUID)
    var heading: String {
        switch self {
        case .home: "SignOnce"
        case .settings: "设置"
        case .discovery: "自动发现项目"
        case .selection: "选择项目"
        case .history: "版本历史"
        case .confirm(let view): view.request.action.rawValue
        case .remove: "移出管理"
        case .abandon: "结束核实"
        }
    }
}

struct RequestView: Equatable {
    let id = UUID()
    let request: Request
    let source: Source
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

@MainActor
private final class ProjectPicker: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        if url.pathExtension.lowercased() == "xcodeproj" { return true }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }
}

@MainActor @Observable
final class AppModel {
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SignOnce")
    @ObservationIgnored private lazy var coordinator = Coordinator(root: root)
    var report = Report()
    let search = ProjectSearch()
    var selection = Discovery()
    var candidates: [Source] { search.result.sources.filter { !report.library.manages($0) } }
    var page: Page = .home
    var busy: String?
    var feedback: String?
    var error: String?
    var login = SMAppService.mainApp.status
    var picking = false
    @ObservationIgnored var show: (() -> Void)?
    @ObservationIgnored var statusChanged: ((Bool) -> Void)?
    @ObservationIgnored var pageChanged: (() -> Void)?
    private var scheduledCheck = Date.distantPast
    private var lastNotice: String?
    private var hasLoaded = false
    var projects: [Project] { report.library.projects }
    var phone: Phone? { report.active }
    var isBusy: Bool { busy != nil }
    var canSelect: Bool { !projects.contains { $0.current != nil || $0.pending != nil } }

    func navigate(_ destination: Page) {
        feedback = nil
        error = nil
        login = SMAppService.mainApp.status
        page = destination
        pageChanged?()
    }
    func decision(_ project: Project) -> Decision {
        Decision(project: project, seen: report.observations[project.id] ?? ObservationState(), phoneID: phone?.id)
    }

    func tick(wake: Bool = false) {
        search.refresh(excluding: root, ifOlderThan: 3600)
        guard busy == nil, !picking else { return }
        let now = Date()
        if !hasLoaded || now >= scheduledCheck {
            scheduledCheck = now.addingTimeInterval(3600)
            submit(.scheduled)
        } else if wake && !projects.isEmpty {
            submit(.check)
        }
    }
    func opened() {
        search.refresh(excluding: root, ifOlderThan: 60)
        if busy == nil && page == .home && Date().timeIntervalSince(report.library.lastCheck ?? .distantPast) > 60 {
            submit(.check)
        }
    }
    func showDiscovery() {
        navigate(.discovery)
        search.refresh(excluding: root, ifOlderThan: 60)
    }
    func submit(_ command: Command) {
        guard busy == nil else { return }
        error = nil
        feedback = nil
        busy = "正在检查"
        Task { [self] in
            defer { busy = nil; pageChanged?() }
            do {
                let output = try await coordinator.execute(command) { [weak self] line in
                    Task { @MainActor [weak self] in
                        if self?.busy != nil { self?.busy = line }
                    }
                }
                report = output
                if !hasLoaded && projects.isEmpty && login != .enabled { show?() }
                hasLoaded = true
                if case .run(let request) = command {
                    if let issue = output.issue { error = issue.text }
                    else { feedback = request.action.title + "成功，已核实设备版本。" }
                }
                if case .add(let source) = command {
                    if (page == .selection && selection.sources.count == 1) || (page == .discovery && candidates.isEmpty) {
                        navigate(.home)
                    } else { feedback = "已添加 " + source.displayName }
                }
                if case .scheduled = command {
                    let retry = phone == nil || output.observations.values.contains { $0.device == .unknown }
                    scheduledCheck = Date().addingTimeInterval(retry && !projects.isEmpty ? 300 : 3600)
                }
                notifyIfNeeded()
            } catch {
                self.error = Issue.safe(error).text
                statusChanged?(true)
            }
        }
    }
    func start(_ action: Action, project: Project, external: Bool = false) {
        let decision = decision(project)
        guard let phone else { return }
        let snapshot = decision.confirmed?.snapshot
        let digest = action == .renew ? snapshot?.digest : decision.seen.digest
        guard let digest else { error = "请重新检查项目。"; return }
        let request = Request(projectID: project.id, action: action, observed: decision.seen.device, digest: digest,
                              phoneID: phone.id, acknowledgeExternal: external)
        if action == .renew { submit(.run(request)) }
        else if let local = decision.seen.local { navigate(.confirm(RequestView(request: request, source: local))) }
    }

    func choose(xcode: Bool = false) {
        guard busy == nil, !picking else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = !xcode
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        let picker = ProjectPicker()
        if xcode { panel.allowedContentTypes = [.application] }
        else { panel.delegate = picker }
        panel.message = xcode ? "选择完整的 Xcode.app" : "选择一个 .xcodeproj 或存放多个工程的文件夹"
        panel.prompt = xcode ? "选择" : "查找项目"
        if xcode { panel.directoryURL = URL(fileURLWithPath: "/Applications") }
        picking = true
        NSApp.activate(ignoringOtherApps: true)
        let ok = withExtendedLifetime(picker) { panel.runModal() == .OK }
        picking = false
        show?()
        guard ok, let url = panel.url else { return }
        if xcode {
            guard Bundle(url: url)?.bundleIdentifier == "com.apple.dt.Xcode" else {
                error = "请选择 Xcode.app。"
                return
            }
            submit(.xcode(url.appendingPathComponent("Contents/Developer").path))
            return
        }
        scan(url)
    }

    func scan(_ url: URL) {
        navigate(.selection)
        selection = Discovery()
        busy = "正在查找 Xcode 工程"
        Task { [root] in
            selection = await Task.detached(priority: .userInitiated) { Discovery.scan(url, excluding: root) }.value
            busy = nil
        }
    }

    func toggleLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { self.error = "无法更改登录项。请将应用放入「应用程序」后重试。" }
        login = SMAppService.mainApp.status
    }
    func toggleNotifications(_ enabled: Bool) {
        if !enabled { submit(.notifications(false)); return }
        Task {
            let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            if granted == true { submit(.notifications(true)) }
            else { error = "请在系统设置的「通知」中允许 SignOnce 发送提醒。" }
        }
    }
    private func notifyIfNeeded() {
        let blocked = projects.first { p in
            let state = decision(p)
            return p.pending != nil || state.external || state.seen.issue?.attention == true ||
                (state.confirmed != nil && !state.seen.snapshotOK)
        }
        let issue = report.issue?.attention == true ? report.issue?.text : nil
        let alert = blocked.map { decision($0).problem ?? "请确认应用来源。" } ?? issue
        statusChanged?(alert != nil)
        guard report.library.notifications, let alert else { lastNotice = nil; return }
        guard lastNotice != alert else { return }
        lastNotice = alert
        let content = UNMutableNotificationContent()
        content.title = "SignOnce 需要你处理"
        content.body = alert
        let request = UNNotificationRequest(identifier: "local.signonce.attention", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSPopoverDelegate, UNUserNotificationCenterDelegate {
    private let model = AppModel()
    private let popover = NSPopover()
    private var item: NSStatusItem!
    private var timer: Timer?

    static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        setStatus(false)
        model.statusChanged = { [weak self] flag in self?.setStatus(flag) }
        model.show = { [weak self] in self?.open() }
        model.pageChanged = { [weak self] in self?.resize() }
        popover.behavior = .transient
        popover.delegate = self
        let controller = NSHostingController(rootView: Panel(model: model))
        controller.sizingOptions = []
        popover.contentViewController = controller
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        timer = Timer.scheduledTimer(timeInterval: 60, target: self, selector: #selector(pulse), userInfo: nil, repeats: true)
        timer?.tolerance = 8
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        model.tick()
    }
    private func setStatus(_ attention: Bool) {
        let image = SignOnceIcon.menuImage(attention: attention)
        item.button?.image = image
        item.button?.toolTip = image.accessibilityDescription
        item.button?.setAccessibilityLabel(image.accessibilityDescription)
    }
    @objc private func pulse() { model.tick() }
    @objc private func wake() { model.tick(wake: true) }
    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else { open(); model.opened() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        open()
        model.opened()
        return true
    }
    func popoverShouldClose(_ popover: NSPopover) -> Bool { !model.picking }
    private func resize() {
        let available = (item.button?.window?.screen?.visibleFrame.height ?? 720) - 50
        popover.contentSize = NSSize(width: 394, height: min(available, model.panelHeight))
    }
    private func open() {
        guard let button = item.button else { return }
        resize()
        if !popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                             withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in self.model.navigate(.home); self.open() }
        completionHandler()
    }
}
