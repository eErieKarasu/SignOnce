import Foundation
import Darwin

// Resolve only settings used by discovery. Never invoke Xcode, expand environment
// variables, or look outside the directory that will become the source snapshot.
struct ReleaseSettings {
    let root: URL
    let objects: [String: Plist]
    let mainGroup: String?
    private var values: [String: String] = [:]
    private var unsupported = Set<String>()
    private var includes = Set<String>()
    private var filesLeft = 64
    private var bytesLeft = 1_048_576

    init(root: URL, objects: [String: Plist], mainGroup: String?) {
        self.root = root.resolvingSymlinksInPath()
        self.objects = objects
        self.mainGroup = mainGroup
    }

    // Called first for the project, then for the target. At each level inline
    // build settings take precedence over the referenced configuration file.
    mutating func apply(_ configuration: Plist) throws {
        if let reference = configuration["baseConfigurationReference"] {
            guard let id = reference as? String else { throw Self.badReference }
            try load(path: referencePath(id))
        } else if configuration["baseConfigurationReferenceAnchor"] != nil || configuration["baseConfigurationReferenceRelativePath"] != nil {
            guard let anchor = configuration["baseConfigurationReferenceAnchor"] as? String,
                  let path = configuration["baseConfigurationReferenceRelativePath"] as? String else {
                throw Self.badReference
            }
            try load(path: path, directory: referencePath(anchor))
        }
        guard let settings = (configuration["buildSettings"] ?? Plist()) as? Plist else {
            throw Issue("缺少 Release 构建配置。")
        }
        for (key, value) in settings {
            assign(key, value as? String ?? (value as? NSNumber)?.stringValue)
        }
    }

    private static let badReference = Issue("暂不支持解析此 Release 配置文件引用，请检查 .xcconfig 路径和分组。")
    private static let outside = Issue("暂不支持解析工程目录之外或通过符号链接引用的 .xcconfig 文件。")

    func referencePath(_ id: String, visited: Set<String> = []) throws -> String {
        guard visited.count < 64, !visited.contains(id), let item = objects[id] else { throw Self.badReference }
        let path = item["path"] as? String ?? ""
        guard !path.hasPrefix("/") else { throw Self.outside }
        switch item["sourceTree"] as? String ?? "<group>" {
        case "SOURCE_ROOT": return path
        case "<group>":
            if id == mainGroup { return path }
            let parents = objects.filter { ($0.value["children"] as? [String])?.contains(id) == true }
            guard parents.count == 1, let parent = parents.keys.first else { throw Self.badReference }
            let prefix = try referencePath(parent, visited: visited.union([id]))
            return [prefix, path].filter { !$0.isEmpty }.joined(separator: "/")
        default: throw Self.badReference
        }
    }

    private mutating func load(path: String, directory: String = "", optional: Bool = false) throws {
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { throw Self.outside }
        let relative = [directory, path].filter { !$0.isEmpty }.joined(separator: "/")
        guard !relative.contains("$"), !relative.contains("\0"), path.lowercased().hasSuffix(".xcconfig") else {
            throw Self.badReference
        }
        var components: [String] = []
        for part in relative.split(separator: "/") where part != "." {
            if part == ".." {
                guard components.popLast() != nil else { throw Self.outside }
            } else {
                guard !Discovery.ignored.contains(String(part)), !(components.isEmpty && part == "build") else {
                    throw Issue("暂不支持解析快照忽略目录中的 .xcconfig 文件。")
                }
                components.append(String(part))
            }
        }
        let name = components.joined(separator: "/")
        guard includes.insert(name).inserted else { throw Issue("暂不支持解析循环引用的 .xcconfig 文件。") }
        defer { includes.remove(name) }
        filesLeft -= 1
        let limit = Issue("暂不支持解析过大或引用过多的 .xcconfig 文件。")
        guard filesLeft >= 0, includes.count <= 16 else { throw limit }
        // macOS may alias ancestors of the project (e.g. /var). Enforce the
        // no-symlink rule on the path inside the project, starting at its root.
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { throw Issue("无法打开工程目录，请检查访问权限。") }
        defer { close(dir) }
        let url = root.appendingPathComponent(name)
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT {
                if optional { return }
                throw Issue("Release 缺少配置文件 \(url.lastPathComponent)，请检查 .xcconfig 引用。")
            }
            if errno == ELOOP { throw Self.outside }
            throw Issue("无法读取 Release 的 .xcconfig 文件，请检查访问权限。")
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Self.badReference }
        guard info.st_size <= bytesLeft else { throw limit }
        let data: Data
        do { data = try file.read(upToCount: bytesLeft + 1) ?? Data() }
        catch { throw Issue("无法读取 Release 的 .xcconfig 文件，请检查访问权限。") }
        bytesLeft -= data.count
        guard bytesLeft >= 0 else { throw limit }
        guard let text = String(data: data, encoding: .utf8) else {
            throw Issue("暂不支持解析非 UTF-8 编码的 .xcconfig 文件。")
        }
        let folder = components.dropLast().joined(separator: "/")
        for raw in text.drop(while: { $0 == "\u{FEFF}" }).split(whereSeparator: \.isNewline) {
            let line = raw.components(separatedBy: "//")[0].trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let include = line.wholeMatch(of: #/#include(\??)\s*"([^"]+)"/#) {
                try load(path: String(include.2), directory: folder, optional: !include.1.isEmpty)
            } else if !line.hasSuffix("\\"), let assignment = line.wholeMatch(of: #/([A-Za-z_][A-Za-z_0-9]*(?:\s*\[[^\]]+\])*)\s*=\s*(.*)/#) {
                assign(String(assignment.1), String(assignment.2))
            } else {
                throw Issue("暂不支持解析 \(url.lastPathComponent) 中的 .xcconfig 语法。")
            }
        }
    }

    private mutating func assign(_ key: String, _ value: String?) {
        // Do not guess which conditional setting Xcode will select, including
        // conditions on variables referenced indirectly by an identity field.
        if let bracket = key.firstIndex(of: "[") {
            unsupported.insert(key[..<bracket].trimmingCharacters(in: .whitespaces))
            return
        }
        guard var value else { unsupported.insert(key); return }
        if value.count >= 2, value.first == "\"", value.last == "\"" {
            value = String(value.dropFirst().dropLast())
        }
        let inherited = values[key] ?? ""
        for token in ["$(inherited)", "${inherited}"] where value.contains(token) {
            guard (inherited.utf8.count + 1) * value.components(separatedBy: token).count < 16_384 else {
                unsupported.insert(key)
                return
            }
            value = value.replacingOccurrences(of: token, with: inherited)
        }
        values[key] = value.trimmingCharacters(in: .whitespaces)
    }

    // Use Xcode's common built-ins only for presentation. Never make a signing
    // setting valid by guessing the expansion of a variable.
    func presentation(target: Plist, name: String, project: String) -> AppPresentation {
        var settings = self
        settings.values["TARGET_NAME"] = name
        settings.values["PROJECT_NAME"] = project
        settings.values["SRCROOT"] = "."
        settings.values["PROJECT_DIR"] = "."
        if settings.values["PRODUCT_NAME"] == nil { settings.values["PRODUCT_NAME"] = name }
        func value(_ key: String) -> String? {
            guard let text = try? settings.field(key, label: key), !text.isEmpty else { return nil }
            return text
        }
        if let path = value("INFOPLIST_FILE"), path.lowercased().hasSuffix(".plist"),
           let data = ProjectResource.read(path, in: root, limit: 1_048_576), let info = try? plist(data) {
            for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleIconName"] {
                let setting = "INFOPLIST_KEY_" + key
                if value(setting) == nil { settings.values[setting] = info[key] as? String }
            }
        }
        let title = value("INFOPLIST_KEY_CFBundleDisplayName") ?? value("INFOPLIST_KEY_CFBundleName") ?? value("PRODUCT_NAME") ?? name
        let iconName = value("ASSETCATALOG_COMPILER_APPICON_NAME") ?? value("INFOPLIST_KEY_CFBundleIconName")
        let icon = iconName.flatMap { appIcon(named: $0, target: target) }
        return AppPresentation(name: title, icon: icon)
    }

    func field(_ key: String, label: String) throws -> String {
        let issue = Issue("暂不支持解析 Release 的\(label)（\(key)），请检查条件设置或变量引用。")
        if values[key] == nil && !unsupported.contains(key) { return "" }
        var remaining = 64
        func resolve(_ name: String) throws -> String {
            remaining -= 1
            guard remaining >= 0, !unsupported.contains(name), let value = values[name] else { throw issue }
            guard value.utf8.count <= 4096 else { throw issue }
            var result = ""
            var rest = value[...]
            while let start = rest.firstIndex(of: "$") {
                result += rest[..<start]
                guard let match = rest[start...].prefixMatch(of: #/\$(?:\(([A-Za-z_0-9]+)\)|\{([A-Za-z_0-9]+)\})/#),
                      let variable = match.1 ?? match.2 else { throw issue }
                result += try resolve(String(variable))
                guard result.utf8.count <= 4096 else { throw issue }
                rest = rest[match.range.upperBound...]
            }
            return (result + rest).trimmingCharacters(in: .whitespaces)
        }
        return try resolve(key)
    }
}
