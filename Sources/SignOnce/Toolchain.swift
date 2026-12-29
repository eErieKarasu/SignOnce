import Foundation
import Darwin

struct Runner {
    let developer: String
    let work: URL

    static func locate(_ preferred: String?) throws -> String {
        let standard = "/Applications/Xcode.app/Contents/Developer"
        let detected = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications"))?
            .filter { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }.sorted()
            .map { "/Applications/" + $0 + "/Contents/Developer" } ?? []
        let paths = preferred.map { [$0] } ?? ([standard] + detected)
        for path in paths where FileManager.default.isExecutableFile(atPath: path + "/usr/bin/xcodebuild") {
            return path
        }
        throw Issue("请选择包含 iOS SDK 的完整 Xcode。")
    }

    @discardableResult
    func run(_ tool: String, _ args: [String], timeout: TimeInterval = 45, task: String) throws -> Data {
        let fm = FileManager.default
        let log = work.appendingPathComponent(UUID().uuidString)
        let err = work.appendingPathComponent(UUID().uuidString)
        guard fm.createFile(atPath: log.path, contents: nil), fm.createFile(atPath: err.path, contents: nil) else {
            throw Issue("无法创建临时工作文件。")
        }
        defer { try? fm.removeItem(at: log); try? fm.removeItem(at: err) }
        let stdout = try FileHandle(forWritingTo: log)
        let stderr = try FileHandle(forWritingTo: err)
        defer { try? stdout.close(); try? stderr.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        process.currentDirectoryURL = work
        process.arguments = args
        process.environment = [
            "DEVELOPER_DIR": developer, "LANG": "en_US.UTF-8",
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(),
            "USER": NSUserName(), "LOGNAME": NSUserName()
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { throw Issue("无法启动 \(tool)，请检查 Xcode。") }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 3) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 2)
            }
            throw Issue(task + "超时，稍后重试。", attention: false)
        }
        guard process.terminationStatus == 0 else {
            // Keep command output (account names, device identifiers and paths) out of persisted diagnostics.
            let detail = [log, err].compactMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
                .map { String(decoding: $0.suffix(48_000), as: UTF8.self).lowercased() }.joined()
            if detail.contains("locked") || detail.contains("passcode") { throw Issue("请解锁 iPhone 后重新检查。") }
            if ["authentication", "log in", "no account", "login", "session has expired"].contains(where: detail.contains) {
                throw Issue("请在 Xcode 的 Apple 账户设置中重新登录并检查团队。")
            }
            if ["not connected", "disconnected", "not found in the list of devices", "unreachable", "not available"].contains(where: detail.contains),
               tool == "xcrun" { throw Issue.offline }
            if detail.contains("provisioning profile") || detail.contains("signing certificate") {
                throw Issue("请在 Xcode 检查自动签名、开发证书与设备资格。")
            }
            if detail.contains("package.resolved") { throw Issue("请在 Xcode 重新锁定项目依赖。") }
            throw Issue("\(task)失败（\(process.terminationStatus)），请在 Xcode 检查工程与设备。", attention: tool != "xcrun")
        }
        return try Data(contentsOf: log)
    }
}

struct Build {
    let app: URL
    let expires: Date
}
struct Receipt {
    let location: String?
}

protocol Tools {
    func version() throws -> String
    func phones() throws -> [Phone]
    func installed(phone: Phone, bundle: String) throws -> Installed?
    func build(project: URL, source: Source, phone: Phone) throws -> Build
    func install(_ app: URL, phone: Phone, bundle: String) throws -> Receipt
}

struct Xcode: Tools {
    let runner: Runner

    func version() throws -> String {
        let data = try runner.run("xcodebuild", ["-version"], task: "读取 Xcode 版本")
        return String(decoding: data, as: UTF8.self).split(separator: "\n").joined(separator: " · ")
    }
    func device(_ args: [String], timeout: Int = 25) throws -> Plist {
        let url = runner.work.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try runner.run("xcrun", ["devicectl"] + args + ["--timeout", String(timeout), "--json-output", url.path],
                       timeout: Double(timeout + 12), task: args.contains("install") ? "安装" : "查询设备")
        guard let result = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Plist,
              (result["info"] as? Plist)?["outcome"] as? String == "success",
              let value = result["result"] as? Plist else { throw Issue("无法确认设备查询结果。") }
        return value
    }
    func phones() throws -> [Phone] {
        try Self.decodePhones(device(["list", "devices"]))
    }
    static func decodePhones(_ data: Plist) throws -> [Phone] {
        guard let items = data["devices"] as? [Plist] else { throw Issue("无法解析设备列表。") }
        return items.compactMap { object in
            let properties = object["properties"] as? Plist
            let hardware = object["hardwareProperties"] as? Plist ?? properties?["hardware"] as? Plist
            let device = object["deviceProperties"] as? Plist ?? properties?["state"] as? Plist
            let connection = object["connectionProperties"] as? Plist ?? properties?["connection"] as? Plist
            guard hardware?["deviceType"] as? String == "iPhone", let id = hardware?["udid"] as? String,
                  !id.isEmpty, connection?["pairingState"] as? String == "paired",
                  let transport = connection?["transportType"] as? String, transport != "sameMachine",
                  hardware?["reality"] as? String != "simulated" else { return nil }
            let mode = device?["developerModeStatus"]
            return Phone(id: id, name: device?["name"] as? String ?? "iPhone", transport: transport,
                         available: ["localNetwork", "wired", "usb"].contains(transport),
                         developer: mode as? String == "enabled" || (mode as? Plist)?["enabled"] != nil)
        }
    }

    func installed(phone: Phone, bundle: String) throws -> Installed? {
        guard phone.available else { throw Issue.offline }
        guard phone.developer else { throw Issue("请在 iPhone 上启用开发者模式。") }
        let data = try device(["device", "info", "apps", "--device", phone.id, "--include-all-apps", "--bundle-id", bundle], timeout: 35)
        return try Self.decodeApps(data, bundle: bundle)
    }
    static func decodeApps(_ data: Plist, bundle: String) throws -> Installed? {
        guard let apps = data["apps"] as? [Plist], apps.count <= 1,
              (data["matchingBundleIdentifier"] as? String ?? bundle) == bundle else { throw Issue.conflict }
        guard let item = apps.first else { return nil }
        guard item["bundleIdentifier"] as? String == bundle, let version = item["version"] as? String,
              let build = item["bundleVersion"] as? String, let location = item["url"] as? String, !location.isEmpty
        else { throw Issue("无法核实设备上的版本或安装位置。") }
        return Installed(release: Release(version: version, build: build), location: location,
                         developer: item["builtByDeveloper"] as? Bool == true)
    }

    func build(project: URL, source: Source, phone: Phone) throws -> Build {
        // Several apps can be due in one pass. Each has its own Build/Products.
        let derived = runner.work.appendingPathComponent("DerivedData-" + UUID().uuidString)
        try runner.run("xcodebuild", [
            "-quiet", "-project", project.path, "-scheme", source.scheme, "-configuration", "Release",
            "-derivedDataPath", derived.path, "-destination", "platform=iOS,id=" + phone.id, "-destination-timeout", "35",
            "-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile",
            "-allowProvisioningUpdates", "CODE_SIGN_STYLE=Automatic", "DEVELOPMENT_TEAM=" + source.team, "build"
        ], timeout: 600, task: "构建 Release")
        let products = derived.appendingPathComponent("Build/Products/Release-iphoneos")
        let apps = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first, app.resolvingSymlinksInPath().deletingLastPathComponent().path == products.resolvingSymlinksInPath().path else {
            throw Issue("未找到唯一的 iOS 应用产物。")
        }
        try runner.run("codesign", ["--verify", "--strict", "--deep", app.path], task: "验证代码签名")
        let info = try plist(Data(contentsOf: app.appendingPathComponent("Info.plist")))
        let rights = try plist(runner.run("codesign", ["-d", "--entitlements", "-", app.path], task: "读取签名权限"))
        let profile = try plist(runner.run("security", ["cms", "-D", "-i", app.appendingPathComponent("embedded.mobileprovision").path], task: "读取描述文件"))
        let expires = try Self.validate(info: info, rights: rights, profile: profile, source: source, phone: phone.id)
        return Build(app: app, expires: expires)
    }

    static func validate(info: Plist, rights: Plist, profile: Plist, source: Source, phone: String) throws -> Date {
        guard info["CFBundleIdentifier"] as? String == source.bundle,
              info["CFBundleShortVersionString"] as? String == source.release.version,
              info["CFBundleVersion"] as? String == source.release.build else { throw Issue("构建结果的标识或版本不符。") }
        let identifier = source.team + "." + source.bundle
        guard let entitlements = profile["Entitlements"] as? Plist,
              (profile["TeamIdentifier"] as? [String]) == [source.team],
              (profile["ProvisionedDevices"] as? [String])?.contains(phone) == true,
              entitlements["application-identifier"] as? String == identifier,
              entitlements["get-task-allow"] as? Bool == true,
              rights["application-identifier"] as? String == identifier,
              rights["com.apple.developer.team-identifier"] as? String == source.team,
              rights["get-task-allow"] as? Bool == true,
              let expiry = profile["ExpirationDate"] as? Date, expiry > Date() else {
            throw Issue("签名、有效期、团队或设备不匹配，已阻止安装。")
        }
        return expiry
    }

    func install(_ app: URL, phone: Phone, bundle: String) throws -> Receipt {
        let data = try device(["device", "install", "app", "--device", phone.id, app.path], timeout: 120)
        return try Self.decodeReceipt(data, bundle: bundle)
    }
    static func decodeReceipt(_ data: Plist, bundle: String) throws -> Receipt {
        guard let records = data["installedApplications"] as? [Plist],
              let match = records.first(where: { ($0["bundleID"] as? String ?? $0["bundleIdentifier"] as? String) == bundle })
        else { throw Issue.unverified }
        return Receipt(location: match["installationURL"] as? String ?? match["url"] as? String)
    }
}
