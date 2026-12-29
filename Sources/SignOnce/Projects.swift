import Foundation
import CryptoKit

typealias Plist = [String: Any]
func plist(_ data: Data) throws -> Plist {
    guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? Plist
    else { throw Issue("无法解析属性列表。") }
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

    private static func skipDirectory(_ name: String) -> Bool {
        name.hasPrefix(".") || ignoredDirectories.contains(name)
            || ignoredPackages.contains((name as NSString).pathExtension.lowercased())
    }

    func matching(_ filter: String) -> Discovery {
        let term = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return self }
        func matches(_ name: String, _ bundle: String, _ path: String) -> Bool {
            [name, bundle, path].contains { $0.localizedStandardContains(term) }
        }
        return Discovery(sources: sources.filter { matches($0.name, $0.bundle, $0.path) },
                         unavailable: unavailable.filter { matches($0.name, $0.bundle, $0.path) },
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
            if $0.name == $1.name { return $0.path < $1.path }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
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
    static func read(_ url: URL, scheme: String? = nil) throws -> Source {
        switch try analyze(url, scheme: scheme) {
        case .ready(let source): return source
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
        let file = try plist(Data(contentsOf: path))
        guard let objects = file["objects"] as? [String: Plist], let root = file["rootObject"] as? String,
              let project = objects[root], let ids = project["targets"] as? [String] else { throw invalid }
        let native = ids.compactMap { objects[$0] }.filter { $0["isa"] as? String == "PBXNativeTarget" }
        let apps = native.filter { $0["productType"] as? String == "com.apple.product-type.application" }
        guard apps.count == 1, let target = apps.first, let name = target["name"] as? String else { throw invalid }
        func release(_ item: Plist) throws -> Plist {
            guard let key = item["buildConfigurationList"] as? String,
                  let configs = objects[key]?["buildConfigurations"] as? [String],
                  let config = configs.compactMap({ objects[$0] }).first(where: { $0["name"] as? String == "Release" }),
                  let settings = config["buildSettings"] as? Plist else { throw Issue("缺少 Release 构建配置。") }
            return settings
        }
        let settings = try release(project).merging(release(target)) { _, value in value }
        func field(_ key: String) -> String {
            if let v = settings[key] as? NSNumber { return v.stringValue }
            return settings[key] as? String ?? ""
        }
        guard field("SDKROOT") == "iphoneos" || field("SUPPORTED_PLATFORMS").contains("iphoneos") else {
            throw Issue("未识别到 iOS 构建平台。")
        }
        let folder = url.appendingPathComponent("xcshareddata/xcschemes")
        let shared = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let schemes = Set(shared.filter { $0.pathExtension == "xcscheme" }.map { $0.deletingPathExtension().lastPathComponent } + [name])
            .filter { !$0.hasPrefix("-") }.sorted()
        let bundle = field("PRODUCT_BUNDLE_IDENTIFIER")
        func unavailable(_ reason: String) -> Analysis {
            .unavailable(UnavailableProject(path: url.path, name: name, bundle: bundle, schemes: schemes, reason: reason))
        }
        guard native.allSatisfy({ let kind = $0["productType"] as? String ?? ""
            return ["com.apple.product-type.application", "com.apple.product-type.bundle.unit-test",
                    "com.apple.product-type.bundle.ui-testing"].contains(kind) })
        else { return unavailable("暂不支持带有扩展或其他附加目标的工程。") }
        guard ["", "Automatic"].contains(field("CODE_SIGN_STYLE")) else {
            return unavailable("请在 Xcode 为 Release 启用自动签名。")
        }
        let team = field("DEVELOPMENT_TEAM")
        let version = field("MARKETING_VERSION"), build = field("CURRENT_PROJECT_VERSION")
        var missing: [String] = []
        if team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) == nil {
            missing.append("开发团队")
        }
        if bundle.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) == nil { missing.append("应用标识") }
        for (value, label) in [(version, "版本号"), (build, "构建号")] {
            if value.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) == nil { missing.append(label) }
        }
        if missing == ["开发团队"] { return unavailable("请先在 Xcode 为 Release 选择开发团队。") }
        if !missing.isEmpty { return unavailable("未能直接读取 Release 的" + missing.joined(separator: "、") + "。") }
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
        return .ready(Source(path: url.path, name: name, scheme: selected, team: team, bundle: bundle,
                             release: Release(version: version, build: build), schemes: schemes,
                             scripts: values.contains { $0["isa"] as? String == "PBXShellScriptBuildPhase" }))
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
