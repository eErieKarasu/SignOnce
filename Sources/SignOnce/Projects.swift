import Foundation
import CryptoKit

typealias Plist = [String: Any]
func plist(_ data: Data, named name: String = "属性列表") throws -> Plist {
    guard !data.isEmpty else { throw Issue("\(name)内容为空。") }
    guard let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Plist
    else { throw Issue("无法解析\(name)，数据格式无效。") }
    return value
}

struct UnavailableProject: Identifiable {
    var id: String { path }
    let path: String
    let name: String
    let bundle: String
    let schemes: [String]
    let reason: String
}

struct Discovery {
    var sources: [Source] = []
    var unavailable: [UnavailableProject] = []
    var skipped: [String] = []
    static let ignored: Set<String> = [".git", ".svn", ".hg", ".DS_Store", ".build", "DerivedData",
                                      "xcuserdata", ".swiftpm-cache", ".idea", ".vscode"]
    private static let ignoredDirectories = ignored.union(["node_modules", "Pods", "build", "Build", "Carthage", "SourcePackages"])
    private static let ignoredPackages: Set<String> = ["app", "xcworkspace", "framework", "bundle", "xcarchive", "xcodeproj"]

    static func skipDirectory(_ name: String) -> Bool {
        name.hasPrefix(".") || ignoredDirectories.contains(name)
            || ignoredPackages.contains((name as NSString).pathExtension.lowercased())
    }

    func matching(_ filter: String) -> Discovery {
        let term = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return self }
        func matches(_ name: String, _ bundle: String, _ path: String) -> Bool {
            [name, bundle, path].contains { $0.localizedStandardContains(term) }
        }
        let found = sources.filter { source in
            matches(source.name, source.bundle, source.path) || source.displayName.localizedStandardContains(term) || source.extensions.contains {
                $0.name.localizedStandardContains(term) || $0.bundle.localizedStandardContains(term)
            }
        }
        return Discovery(sources: found, unavailable: unavailable.filter { matches($0.name, $0.bundle, $0.path) },
                         skipped: skipped.filter { $0.localizedStandardContains(term) })
    }

    private mutating func inspect(_ url: URL, label: String) {
        do {
            switch try Self.analyze(url) {
            case .ready(let source): sources.append(source)
            case .unavailable(let project): unavailable.append(project)
            }
        } catch { skipped.append(label + " · " + ((error as? Issue)?.text ?? "无法读取工程")) }
    }

    private mutating func sortResults() {
        sources.sort {
            if $0.displayName == $1.displayName { return $0.path < $1.path }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        unavailable.sort {
            if $0.bundle.isEmpty != $1.bundle.isEmpty { return !$0.bundle.isEmpty }
            if $0.name == $1.name { return $0.path < $1.path }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        skipped.sort()
    }

    static func indexed(_ projects: [URL], excluding dataDirectory: URL) -> Discovery {
        var result = Discovery()
        let excluded = dataDirectory.resolvingSymlinksInPath().path + "/"
        var seen = Set<String>()
        for url in projects {
            // Spotlight gives individual hits, so check every ancestor before opening a project.
            guard url.isFileURL, url.pathExtension.lowercased() == "xcodeproj",
                  !url.lastPathComponent.hasPrefix("."),
                  !url.pathComponents.dropLast().contains(where: skipDirectory),
                  !url.path.contains("/Library/Caches/"), !url.path.contains("/Library/Application Support/"),
                  !url.path.hasPrefix("/System/"), !url.path.hasPrefix(excluded),
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            let project = url.resolvingSymlinksInPath()
            guard !project.path.hasPrefix(excluded), seen.insert(project.path).inserted else { continue }
            result.inspect(project, label: (project.path as NSString).abbreviatingWithTildeInPath)
        }
        result.sortResults()
        return result
    }

    static func scan(_ selection: URL, excluding dataDirectory: URL? = nil) -> Discovery {
        var result = Discovery()
        let fm = FileManager.default
        guard let info = try? selection.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true else {
            result.skipped.append("无法访问所选目录，请检查路径与权限或重新选择。")
            return result
        }
        let folder = selection.resolvingSymlinksInPath()
        let excluded = dataDirectory?.resolvingSymlinksInPath().path
        if let excluded, folder.path == excluded || folder.path.hasPrefix(excluded + "/") {
            result.skipped.append("SignOnce 数据目录中的快照和构建副本不能作为项目来源。")
            return result
        }
        func label(_ url: URL) -> String {
            let relative = url.resolvingSymlinksInPath().pathComponents.dropFirst(folder.pathComponents.count)
            return relative.isEmpty ? url.lastPathComponent : relative.joined(separator: "/")
        }
        if folder.pathExtension.lowercased() == "xcodeproj" {
            result.inspect(folder, label: label(folder))
            return result
        }
        guard let list = fm.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, _ in result.skipped.append(label(url) + " · 无法读取"); return !Task.isCancelled })
        else { result.skipped.append("无法访问所选目录"); return result }
        for case let url as URL in list {
            if (url.lastPathComponent == dataDirectory?.lastPathComponent && url.resolvingSymlinksInPath().path == excluded)
                || (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                list.skipDescendants()
            } else if url.pathExtension.lowercased() == "xcodeproj" {
                list.skipDescendants()
                result.inspect(url.resolvingSymlinksInPath(), label: label(url))
            } else if skipDirectory(url.lastPathComponent) {
                list.skipDescendants()
            }
        }
        result.sortResults()
        return result
    }

    // Only a validated Source can reach the repository or build engine.
    static func read(_ url: URL, scheme: String? = nil, selectedTeam: String? = nil) throws -> Source {
        switch try analyze(url, scheme: scheme) {
        case .ready(let source):
            if !source.team.isEmpty {
                guard selectedTeam == nil || selectedTeam == source.team else {
                    throw Issue("工程中的开发团队与 SignOnce 保存的团队不同，请检查 Release 配置。")
                }
                return source
            }
            guard let selectedTeam, let choice = source.selectingTeam(selectedTeam) else {
                throw Issue("Release 未设置开发团队，请在 SignOnce 中选择或输入团队 ID。")
            }
            return choice
        case .unavailable(let project): throw Issue(project.reason)
        }
    }

    private enum Analysis {
        case ready(Source)
        case unavailable(UnavailableProject)
    }

    // Parse the project as data. No xcodebuild invocation or dependency resolution during discovery.
    private static func analyze(_ url: URL, scheme: String? = nil) throws -> Analysis {
        let invalid = Issue("未找到唯一的应用目标。")
        let path = url.appendingPathComponent("project.pbxproj")
        let info = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey])
        if info.ubiquitousItemDownloadingStatus == .notDownloaded { throw Issue("请先将工程下载到本机。") }
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Issue("请使用普通工程文件。") }
        let file = try plist(Data(contentsOf: path), named: "工程文件 project.pbxproj")
        guard let objects = file["objects"] as? [String: Plist], let root = file["rootObject"] as? String,
              let project = objects[root], let ids = project["targets"] as? [String] else { throw invalid }
        let native = try ids.compactMap { id -> Plist? in
            guard let object = objects[id] else { throw invalid }
            return object["isa"] as? String == "PBXNativeTarget" ? object : nil
        }
        let apps = native.filter { $0["productType"] as? String == "com.apple.product-type.application" }
        guard apps.count == 1, let target = apps.first, let name = target["name"] as? String else { throw invalid }
        func release(_ item: Plist) throws -> Plist {
            guard let key = item["buildConfigurationList"] as? String,
                  let configs = objects[key]?["buildConfigurations"] as? [String],
                  let config = configs.compactMap({ objects[$0] }).first(where: { $0["name"] as? String == "Release" })
            else { throw Issue("缺少 Release 构建配置。") }
            return config
        }
        let folder = url.appendingPathComponent("xcshareddata/xcschemes")
        let shared = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let schemes = Set(shared.filter { $0.pathExtension == "xcscheme" }.map { $0.deletingPathExtension().lastPathComponent } + [name])
            .filter { !$0.hasPrefix("-") }.sorted()
        var bundle = ""
        func unavailable(_ reason: String) -> Analysis {
            .unavailable(UnavailableProject(path: url.path, name: name, bundle: bundle, schemes: schemes, reason: reason))
        }
        var base = ReleaseSettings(root: url.deletingLastPathComponent(), objects: objects, mainGroup: project["mainGroup"] as? String)
        let app: BundleTarget
        var appSettings: ReleaseSettings?
        var team = ""
        var extensions: [BundleTarget] = []
        do {
            try base.apply(release(project))
            func readTarget(_ item: Plist, named name: String, isApp: Bool) throws -> BundleTarget {
                // Sibling targets inherit the project settings, never the host's overrides.
                var settings = base
                try settings.apply(release(item))
                let id = try settings.field("PRODUCT_BUNDLE_IDENTIFIER", label: "应用标识")
                if isApp {
                    bundle = id
                    appSettings = settings
                }
                let result = try settings.signingTarget(name: name, bundle: id)
                let configured = try settings.field("DEVELOPMENT_TEAM", label: "开发团队")
                if !configured.isEmpty {
                    guard DevelopmentTeams.isValid(configured) else {
                        throw Issue("Release 的开发团队 ID 格式无效，请检查 DEVELOPMENT_TEAM。")
                    }
                    guard team.isEmpty || team == configured else { throw Issue("主应用和扩展的开发团队不一致。") }
                    team = configured
                }
                return result
            }
            app = try readTarget(target, named: name, isApp: true)
            var embedded = try embeddedProducts(in: target, objects: objects)
            var identifiers = Set<String>()
            for item in native {
                switch item["productType"] as? String {
                case "com.apple.product-type.application", "com.apple.product-type.bundle.unit-test",
                     "com.apple.product-type.bundle.ui-testing": continue
                case "com.apple.product-type.app-extension": break
                default: return unavailable("暂不支持此附加目标。仅支持一个 iOS 主应用、内嵌应用扩展和测试目标。")
                }
                guard let label = item["name"] as? String, !label.isEmpty else { return unavailable("无法识别应用扩展名称。") }
                guard let product = item["productReference"] as? String, embedded.remove(product) != nil else {
                    return unavailable("请在主应用的构建阶段将扩展「\(label)」嵌入 PlugIns。")
                }
                let child: BundleTarget
                do { child = try readTarget(item, named: label, isApp: false) }
                catch let issue as Issue { return unavailable("扩展「\(label)」配置有误。\(issue.text)") }
                guard child.bundle.hasPrefix(bundle + ".") else {
                    return unavailable("扩展「\(label)」的应用标识必须以 \(bundle). 开头。")
                }
                guard identifiers.insert(child.bundle.lowercased()).inserted else {
                    return unavailable("扩展「\(label)」的应用标识与其他扩展重复。")
                }
                extensions.append(child)
            }
            guard embedded.isEmpty else { return unavailable("主应用嵌入了无法对应到工程目标的扩展。") }
        } catch let issue as Issue where issue != ReleaseSettings.nonIOS {
            return unavailable(issue.text)
        }
        let values = objects.values
        if values.contains(where: { object in
            guard let value = object["path"] as? String ?? object["relativePath"] as? String else { return false }
            let tree = object["sourceTree"] as? String ?? ""
            return !["SDKROOT", "DEVELOPER_DIR", "BUILT_PRODUCTS_DIR"].contains(tree)
                && (value.hasPrefix("/") || value.split(separator: "/").contains("..") || tree == "<absolute>")
        }) { return unavailable("工程引用了外部路径，请先将依赖移入工程目录。") }
        if values.contains(where: { $0["isa"] as? String == "XCRemoteSwiftPackageReference" }),
           !FileManager.default.fileExists(atPath: url.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved").path) {
            return unavailable("请先在 Xcode 锁定 Swift 包依赖。")
        }
        let selected = scheme ?? name
        guard schemes.contains(selected) else { return unavailable("找不到已选择的 Scheme。") }
        let presentation = appSettings?.presentation(target: target, name: name, project: url.deletingPathExtension().lastPathComponent)
        return .ready(Source(path: url.path, name: name, scheme: selected, team: team, bundle: bundle,
                             release: app.release, schemes: schemes,
                             scripts: values.contains { $0["isa"] as? String == "PBXShellScriptBuildPhase" },
                             embeddedExtensions: extensions.isEmpty ? nil : extensions, presentation: presentation))
    }

    // Xcode's copy destination 13 is PlugIns. Phase names vary and can be localized.
    private static func embeddedProducts(in app: Plist, objects: [String: Plist]) throws -> Set<String> {
        var products = Set<String>()
        for id in app["buildPhases"] as? [String] ?? [] {
            guard let phase = objects[id], phase["isa"] as? String == "PBXCopyFilesBuildPhase",
                  (phase["dstSubfolderSpec"] as? String ?? (phase["dstSubfolderSpec"] as? NSNumber)?.stringValue) == "13"
            else { continue }
            for file in phase["files"] as? [String] ?? [] {
                guard let ref = objects[file]?["fileRef"] as? String, objects[ref] != nil,
                      products.insert(ref).inserted else { throw Issue("请检查主应用的扩展嵌入配置，存在重复或无效的引用。") }
            }
        }
        return products
    }
}

private extension ReleaseSettings {
    static let nonIOS = Issue("未识别到 iOS 构建平台。")

    func signingTarget(name: String, bundle: String) throws -> BundleTarget {
        let sdk = try field("SDKROOT", label: "SDK")
        guard try sdk == "iphoneos" || field("SUPPORTED_PLATFORMS", label: "支持平台").split(separator: " ").contains("iphoneos") else {
            throw Self.nonIOS
        }
        guard try ["", "Automatic"].contains(field("CODE_SIGN_STYLE", label: "签名方式")) else {
            throw Issue("请在 Xcode 为 Release 启用自动签名。")
        }
        let version = try field("MARKETING_VERSION", label: "版本号")
        let build = try field("CURRENT_PROJECT_VERSION", label: "构建号")
        let required = [(bundle, "应用标识"), (version, "版本号"), (build, "构建号")]
        let missing = required.filter { $0.0.isEmpty }.map { $0.1 }
        if !missing.isEmpty { throw Issue("Release 缺少" + missing.joined(separator: "、") + "，请检查构建设置。") }
        guard bundle.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil else {
            throw Issue("Release 的应用标识格式无效，请检查 PRODUCT_BUNDLE_IDENTIFIER。")
        }
        for (value, label) in [(version, "版本号"), (build, "构建号")] {
            if value.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) == nil {
                throw Issue("Release 的\(label)格式无效，请使用数字和小数点。")
            }
        }
        return BundleTarget(name: name, bundle: bundle, release: Release(version: version, build: build))
    }
}

struct Snapshots {
    let root: URL
    private let fm = FileManager.default
    func folder(_ id: UUID, _ digest: String) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathComponent(digest)
    }

    // Hash length-delimited paths, executable bits and file content. Never follow a symlink outside a snapshot.
    func digest(_ directory: URL, copyTo output: URL? = nil) throws -> String {
        let origin = directory.standardizedFileURL.resolvingSymlinksInPath()
        let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard origin.path != home.path, origin.pathComponents.count > 2,
              !["Desktop", "Downloads", "Documents", "Library", "Pictures", "Movies", "Music"].contains(where: {
                  origin.path == home.appendingPathComponent($0).path
              }),
              !root.resolvingSymlinksInPath().path.hasPrefix(origin.path + "/") else {
            throw Issue("请为应用使用独立的工程目录。")
        }
        var hash = SHA256()
        var total = 0, count = 0
        func add(_ text: String) {
            hash.update(data: Data("\(text.utf8.count):\(text)".utf8))
        }
        func walk(_ dir: URL, _ prefix: String) throws {
            let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]
            let children = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))
            for file in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = file.lastPathComponent
                if Discovery.ignored.contains(name) || (prefix.isEmpty && name == "build") { continue }
                let info = try file.resourceValues(forKeys: keys)
                guard info.isSymbolicLink != true else { throw Issue("快照不支持符号链接，请检查项目目录。") }
                let relative = prefix + name
                let target = output?.appendingPathComponent(relative)
                count += 1
                total += info.fileSize ?? 0
                guard count < 50_000, total < 2_000_000_000 else { throw Issue("工程目录过大，请移出无关文件和构建产物。") }
                add(relative)
                if info.isDirectory == true {
                    add("directory")
                    if let target { try fm.createDirectory(at: target, withIntermediateDirectories: true) }
                    try walk(file, relative + "/")
                } else {
                    guard info.isRegularFile == true else { throw Issue("工程内存在无法快照的特殊文件。") }
                    if let target { try fm.copyItem(at: file, to: target) }
                    let item = target ?? file
                    add(fm.isExecutableFile(atPath: item.path) ? "executable" : "file")
                    let input = try FileHandle(forReadingFrom: item)
                    defer { try? input.close() }
                    var content = SHA256()
                    while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty { content.update(data: chunk) }
                    hash.update(data: Data(content.finalize()))
                }
            }
        }
        if let output { try fm.createDirectory(at: output, withIntermediateDirectories: true) }
        try walk(origin, "")
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func capture(_ project: Project, digest expected: String, source: Source) throws -> URL {
        let target = folder(project.id, expected)
        guard expected.count == 64, expected.allSatisfy(\.isHexDigit) else { throw Issue.changed }
        if fm.fileExists(atPath: target.path), try digest(target) == expected { return target }
        let staging = root.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        guard try digest(source.directory, copyTo: staging) == expected, try digest(staging) == expected else { throw Issue.changed }
        if fm.fileExists(atPath: target.path) {
            try fm.moveItem(at: target, to: root.appendingPathComponent("damaged-" + UUID().uuidString))
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: staging, to: target)
        return target
    }
}
