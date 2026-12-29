import Darwin
import Foundation
import ImageIO

struct AppPresentation: Codable, Equatable {
    let name: String
    let icon: AppIcon?
}

// Discovery also runs on projects the user has never opened. Read only small,
// regular files inside the project, including for paths supplied by a catalog.
enum ProjectResource {
    static func valid(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\0") &&
            path.split(separator: "/").allSatisfy { $0 == "." || !Discovery.skipDirectory(String($0)) }
    }

    static func read(_ path: String, in root: URL, limit: Int) -> Data? {
        guard valid(path) else { return nil }
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let fd = openat(dir, path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }
}

extension ReleaseSettings {
    func appIcon(named name: String, target: Plist) -> AppIcon? {
        guard !name.contains("/"), !name.hasPrefix(".") else { return nil }
        func icon(in catalog: String) -> AppIcon? {
            AppIcon.read(catalog + "/" + name + ".appiconset", in: root)
        }
        // Only use resources belonging to the host, never an extension's catalog.
        for phaseID in target["buildPhases"] as? [String] ?? [] {
            guard let phase = objects[phaseID], phase["isa"] as? String == "PBXResourcesBuildPhase" else { continue }
            for id in phase["files"] as? [String] ?? [] {
                guard let ref = objects[id]?["fileRef"] as? String,
                      (objects[ref]?["path"] as? String)?.hasSuffix(".xcassets") == true,
                      let path = try? referencePath(ref) else { continue }
                if let result = icon(in: path) { return result }
            }
        }
        // Xcode's synchronized groups don't list individual resource files.
        var remaining = 2_000
        for id in target["fileSystemSynchronizedGroups"] as? [String] ?? [] {
            guard let path = try? referencePath(id), ProjectResource.valid(path) else { continue }
            let folder = root.appendingPathComponent(path)
            guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path,
                  let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in files {
                remaining -= 1
                guard remaining >= 0, !Task.isCancelled else { return nil }
                if file.pathExtension == "xcassets" {
                    files.skipDescendants()
                    // FileManager may spell /var as /private/var during enumeration.
                    let relative = file.pathComponents.suffix(files.level).joined(separator: "/")
                    if let result = icon(in: path + "/" + relative) { return result }
                } else if Discovery.skipDirectory(file.lastPathComponent) {
                    files.skipDescendants()
                }
            }
        }
        return nil
    }
}

struct AppIcon: Codable, Equatable {
    let standard: String?
    let dark: String?

    static func read(_ directory: String, in root: URL) -> Self? {
        guard let data = ProjectResource.read(directory + "/Contents.json", in: root, limit: 256 * 1024),
              let catalog = try? JSONSerialization.jsonObject(with: data) as? Plist,
              let images = catalog["images"] as? [Plist] else { return nil }
        var variants: [String: (path: String, size: Double)] = [:]
        for image in images {
            guard let name = image["filename"] as? String, !name.contains("/"), name.lowercased().hasSuffix(".png"),
                  (image["platform"] as? String ?? "ios") == "ios",
                  ["universal", "iphone", "ios-marketing"].contains(image["idiom"] as? String ?? "universal") else { continue }
            let appearances = image["appearances"] as? [[String: String]] ?? []
            let variant = appearances.first?["value"] ?? "any"
            guard ["any", "dark"].contains(variant) else { continue }
            let points = (image["size"] as? String)?.split(separator: "x").first.flatMap { Double($0) } ?? 0
            let scale = (image["scale"] as? String)?.split(separator: "x").first.flatMap { Double($0) } ?? 1
            if points * scale > (variants[variant]?.size ?? -1) {
                variants[variant] = (directory + "/" + name, points * scale)
            }
        }
        guard !variants.isEmpty else { return nil }
        return Self(standard: variants["any"]?.path, dark: variants["dark"]?.path)
    }

    func thumbnail(in root: URL, darkMode: Bool, pixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        for case let path? in [darkMode ? dark : nil, standard ?? dark] {
            guard let data = ProjectResource.read(path, in: root, limit: 16 * 1024 * 1024),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? == "public.png",
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
            return image
        }
        return nil
    }
}
