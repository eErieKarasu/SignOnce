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
            if tool == "codesign" {
                throw Issue("\(task)失败，请在 Xcode 检查 Release 的代码签名。")
            }
            if tool == "security", args.first == "cms" {
                throw Issue("无法解码描述文件，请在 Xcode 检查自动签名。")
            }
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
        let installing = args.contains("install")
        try runner.run("xcrun", ["devicectl"] + args + ["--timeout", String(timeout), "--json-output", url.path],
                       timeout: Double(timeout + 12), task: installing ? "安装" : "查询设备")
        let data = try Data(contentsOf: url)
        guard let result = try? JSONSerialization.jsonObject(with: data) as? Plist,
              (result["info"] as? Plist)?["outcome"] as? String == "success",
              let value = result["result"] as? Plist else {
            throw Issue(installing ? "无法解析安装回执。" : "无法解析设备查询结果，请重新检查连接。")
        }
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
        let expires = try Self.validatePackage(at: app, source: source, phone: phone.id, verify: verifySignature)
        return Build(app: app, expires: expires)
    }

    private func verifySignature(at url: URL) throws -> (rights: Plist, profile: Plist) {
        let profileURL = url.appendingPathComponent("embedded.mobileprovision")
        try Self.requireItem(profileURL, type: .typeRegular)
        let rights = try verifiedEntitlements(at: url)
        let data = try runner.run("security", ["cms", "-D", "-i", profileURL.path], task: "读取描述文件")
        let profile = try plist(data, named: "签名描述文件")
        return (rights, profile)
    }

    func verifiedEntitlements(at url: URL) throws -> Plist {
        try runner.run("codesign", ["--verify", "--strict", "--deep", url.path], task: "验证代码签名")
        // Without --xml, codesign can print a human-readable [Dict] instead of a plist.
        let data = try runner.run("codesign", ["-d", "--xml", "--entitlements", "-", url.path], task: "读取签名权限")
        return try plist(data, named: "签名权限")
    }

    private static func requireItem(_ url: URL, type: FileAttributeType) throws {
        // Do not follow links to metadata or extensions outside the built package.
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == type else {
            throw Issue("构建包中的 \(url.lastPathComponent) 缺失或类型异常。")
        }
    }

    // Validate only the extensions actually shipped inside the .app. A standalone
    // .appex in Build/Products is no evidence that it made it into the install.
    static func validatePackage(at app: URL, source: Source, phone: String,
                                verify: (URL) throws -> (rights: Plist, profile: Plist)) throws -> Date {
        func info(at url: URL) throws -> Plist {
            try requireItem(url, type: .typeDirectory)
            let file = url.appendingPathComponent("Info.plist")
            try requireItem(file, type: .typeRegular)
            return try plist(Data(contentsOf: file), named: url.pathExtension == "appex" ? "扩展的 Info.plist" : "主应用的 Info.plist")
        }
        func expiry(_ url: URL, _ info: Plist, _ target: BundleTarget) throws -> Date {
            let signature = try verify(url)
            return try validate(info: info, rights: signature.rights, profile: signature.profile,
                                target: target, team: source.team, phone: phone)
        }
        var earliest = try expiry(app, info(at: app), source.appTarget)
        var remaining = source.extensions
        let fm = FileManager.default
        if try fm.contentsOfDirectory(atPath: app.path).contains("PlugIns") {
            let plugins = app.appendingPathComponent("PlugIns")
            try requireItem(plugins, type: .typeDirectory)
            for url in try fm.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) {
                guard url.pathExtension == "appex" else { throw Issue("PlugIns 中存在不支持的附加产物。") }
                let metadata = try info(at: url)
                guard let id = metadata["CFBundleIdentifier"] as? String,
                      let index = remaining.firstIndex(where: { $0.bundle == id }) else {
                    throw Issue("构建包中存在未声明或重复的应用扩展，已阻止安装。")
                }
                let target = remaining.remove(at: index)
                guard metadata["CFBundlePackageType"] as? String == "XPC!",
                      let point = (metadata["NSExtension"] as? Plist)?["NSExtensionPointIdentifier"] as? String,
                      !point.isEmpty else { throw Issue("扩展「\(target.name)」的 Info.plist 无效。") }
                do { earliest = min(earliest, try expiry(url, metadata, target)) }
                catch {
                    let issue = Issue.safe(error)
                    throw Issue("扩展「\(target.name)」校验失败。\(issue.text)", attention: issue.attention)
                }
            }
        }
        if let missing = remaining.first { throw Issue("构建包缺少扩展「\(missing.name)」，请检查 Scheme 和嵌入设置。") }
        return earliest
    }

    static func validate(info: Plist, rights: Plist, profile: Plist, target: BundleTarget, team: String, phone: String) throws -> Date {
        guard info["CFBundleIdentifier"] as? String == target.bundle,
              info["CFBundleShortVersionString"] as? String == target.release.version,
              info["CFBundleVersion"] as? String == target.release.build else { throw Issue("构建结果的标识或版本不符。") }
        let identifier = team + "." + target.bundle
        guard let entitlements = profile["Entitlements"] as? Plist, let expiry = profile["ExpirationDate"] as? Date else {
            throw Issue("描述文件缺少权限或有效期，请在 Xcode 检查自动签名。")
        }
        guard expiry > Date() else { throw Issue("描述文件已过期，请在 Xcode 更新签名。") }
        guard (profile["TeamIdentifier"] as? [String]) == [team],
              rights["com.apple.developer.team-identifier"] as? String == team else {
            throw Issue("签名团队与项目不符，请检查 Release 的开发团队。")
        }
        guard (profile["ProvisionedDevices"] as? [String])?.contains(phone) == true else {
            throw Issue("描述文件未包含这部 iPhone，请在 Xcode 检查设备注册。")
        }
        guard entitlements["application-identifier"] as? String == identifier,
              rights["application-identifier"] as? String == identifier else {
            throw Issue("签名中的应用标识与工程不符，请检查 Release 配置。")
        }
        guard entitlements["get-task-allow"] as? Bool == true, rights["get-task-allow"] as? Bool == true else {
            throw Issue("缺少开发调试权限，请在 Xcode 选择开发签名。")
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
