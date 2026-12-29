import CoreServices
import Foundation
import Observation

enum Spotlight {
    // A static query only reads the local index. Run it off the main actor.
    static func projects() throws -> [URL] {
        let predicate = #"kMDItemFSName == "*.xcodeproj"c"# as CFString
        guard let query = MDQueryCreate(nil, predicate, nil, nil) else { throw unavailable }
        MDQuerySetSearchScope(query, [kMDQueryScopeComputerIndexed!] as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { throw unavailable }
        return (0..<MDQueryGetResultCount(query)).compactMap { index in
            guard let raw = MDQueryGetResultAtIndex(query, index) else { return nil }
            // With no custom result callback, the query owns each MDItem.
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    static let unavailable = Issue("无法查询 Spotlight 索引，请稍后重试或手动选择项目。")
}

@MainActor @Observable
final class ProjectSearch {
    private let lookup: @Sendable () throws -> [URL]
    private var lastScan: Date?
    private(set) var task: Task<Void, Never>?
    var result = Discovery()
    private(set) var error: String?

    init(lookup: @escaping @Sendable () throws -> [URL] = { try Spotlight.projects() }) {
        self.lookup = lookup
    }

    func refresh(excluding dataDirectory: URL, ifOlderThan interval: TimeInterval = 0, now: Date = Date()) {
        guard task == nil else { return }
        if interval > 0, let lastScan, now.timeIntervalSince(lastScan) < interval { return }
        lastScan = now
        error = nil
        task = Task { [lookup] in
            defer { task = nil }
            do {
                result = try await Task.detached(priority: .utility) {
                    try Discovery.indexed(lookup(), excluding: dataDirectory)
                }.value
            } catch {
                result = Discovery()
                self.error = Spotlight.unavailable.text
            }
        }
    }
}
