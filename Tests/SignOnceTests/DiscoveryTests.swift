import XCTest
@testable import SignOnce

final class DiscoveryTests: XCTestCase {
    private let fm = FileManager.default
    private var tmp: URL!
    private var store: URL { tmp.appendingPathComponent("SignOnce") }

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: tmp)
    }

    private func fixture(_ directory: String, team: Bool = true) throws -> URL {
        let folder = tmp.appendingPathComponent(directory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = folder.appendingPathComponent("SignOnceProbe.xcodeproj")
        try fm.copyItem(at: sampleDir.appendingPathComponent(project.lastPathComponent), to: project)
        let pbx = project.appendingPathComponent("project.pbxproj")
        if team {
            let data = try String(contentsOf: pbx, encoding: .utf8)
            try data.replacingOccurrences(of: "DEVELOPMENT_TEAM = \"\"", with: "DEVELOPMENT_TEAM = ABCDE12345")
                .write(to: pbx, atomically: true, encoding: .utf8)
        }
        return project
    }

    func testGlobalSearchUsesSeparateLocationsAndPreservesDistinctSourceChoices() throws {
        let a = try fixture("中文 路径/Alpha")
        let b = try fixture("Other/Beta")
        let schemes = b.appendingPathComponent("xcshareddata/xcschemes")
        try fm.createDirectory(at: schemes, withIntermediateDirectories: true)
        try Data().write(to: schemes.appendingPathComponent("Second.xcscheme"))
        let result = Discovery.indexed([b, a, a], excluding: store)
        XCTAssertTrue(result.skipped.isEmpty)
        XCTAssertEqual(result.sources.map(\.path), [b, a].map { $0.resolvingSymlinksInPath().path }.sorted())
        let source = try XCTUnwrap(result.sources.first { $0.path.contains("Beta") })
        XCTAssertEqual(source.name, "SignOnceProbe")
        XCTAssertEqual(source.bundle, "local.signonce.fixture.check")
        XCTAssertEqual(source.schemes, ["Second", "SignOnceProbe"])
        XCTAssertFalse(fm.fileExists(atPath: store.path))
    }

    func testGlobalSearchIgnoresCachesPackagesLinksAndOwnCopies() throws {
        let paths = ["DerivedData", "Pods", ".hidden", "build", "App.app", "node_modules",
                     "Library/Caches/Test", "Library/Application Support/OtherService", "SignOnce/Snapshots", "SignOnce/Work"]
        let ignored = try paths.map { try fixture($0) }
        let link = tmp.appendingPathComponent("Link.xcodeproj")
        try fm.createSymbolicLink(at: link, withDestinationURL: ignored[0])
        let result = Discovery.indexed(ignored + [link, tmp.appendingPathComponent("Other.txt")], excluding: store)
        XCTAssertTrue(result.sources.isEmpty)
        XCTAssertTrue(result.unavailable.isEmpty)
        XCTAssertTrue(result.skipped.isEmpty)
        XCTAssertTrue(Discovery.scan(store, excluding: store).sources.isEmpty)
        XCTAssertFalse(Discovery.scan(tmp, excluding: store).sources.contains { $0.path.contains("/SignOnce/") })
    }

    func testManualAndGlobalSearchAllowTeamSelectionAndRetainValidNeighbors() throws {
        let good = try fixture("Project")
        let unconfigured = try fixture("Unconfigured", team: false)
        let sources = Discovery.scan(good).sources
        XCTAssertEqual(sources.count, 1)
        for result in [Discovery.scan(tmp), Discovery.indexed([unconfigured, good], excluding: store)] {
            XCTAssertEqual(result.sources.filter { !$0.team.isEmpty }, sources)
            XCTAssertTrue(result.skipped.isEmpty)
            XCTAssertTrue(result.unavailable.isEmpty)
            XCTAssertEqual(result.sources.count, 2)
            let item = try XCTUnwrap(result.sources.first { $0.team.isEmpty })
            XCTAssertTrue(item.path.contains("Unconfigured/SignOnceProbe.xcodeproj"))
            XCTAssertEqual(item.name, "SignOnceProbe")
            XCTAssertEqual(item.bundle, "local.signonce.fixture.check")
            XCTAssertEqual(item.schemes, ["SignOnceProbe"])
            XCTAssertNil(item.selectingTeam("ABCDE"))
            XCTAssertNil(item.selectingTeam("ABCDE/1234"))
            let selected = try XCTUnwrap(item.selectingTeam(" abcde12345 "))
            XCTAssertEqual(selected.selectedTeam, "ABCDE12345")
            XCTAssertEqual(try selected.reread(), selected)
            XCTAssertNil(sources.first?.selectingTeam("OTHER12345"))
            XCTAssertThrowsError(try Discovery.read(unconfigured))
        }
    }

    func testSearchByNameIdentifierAndPathIncludesUnconfiguredProjects() throws {
        let a = try fixture("开发/One"), b = try fixture("开发/Two", team: false)
        let result = Discovery.indexed([a, b], excluding: store)
        XCTAssertEqual(result.matching("probe").sources.count, 2)
        XCTAssertEqual(result.matching(" FIXTURE.check ").sources.count, 2)
        XCTAssertEqual(result.matching("开发/Two").sources.count, 1)
        XCTAssertEqual(result.matching("开发/Two").sources.first?.team, "")
        XCTAssertTrue(result.matching("other").sources.isEmpty)
    }

    @MainActor
    func testGlobalRefreshThrottlesCoalescesAndReplacesResults() async throws {
        let project = try fixture("Refresh")
        let search = ProjectSearch { [project] in [project] }
        let now = Date()
        search.refresh(excluding: store, now: now)
        let first = try XCTUnwrap(search.task)
        search.refresh(excluding: store)
        XCTAssertEqual(search.task, first)
        await first.value
        XCTAssertEqual(search.result.sources.count, 1)
        try fm.removeItem(at: project)
        search.refresh(excluding: store, ifOlderThan: 60, now: now.addingTimeInterval(59))
        XCTAssertNil(search.task)
        search.refresh(excluding: store, ifOlderThan: 60, now: now.addingTimeInterval(60))
        await search.task?.value
        XCTAssertTrue(search.result.sources.isEmpty)
        XCTAssertNil(search.error)
    }

    @MainActor
    func testUnavailableIndexDoesNotBlockManualSearch() async throws {
        let search = ProjectSearch { throw Spotlight.unavailable }
        search.refresh(excluding: store)
        await search.task?.value
        XCTAssertTrue(search.error?.contains("Spotlight") == true)
        XCTAssertNil(search.task)
        let manual = Discovery.scan(try fixture("Unindexed"))
        XCTAssertEqual(manual.sources.count, 1)
    }

    @MainActor
    func testCandidatesRespectManagementByPathAndBundleWithoutAutomaticAddition() throws {
        let model = AppModel()
        let a = try fixture("A"), b = try fixture("B")
        model.search.result = Discovery.indexed([a, b], excluding: store)
        XCTAssertEqual(model.candidates.count, 2)
        XCTAssertTrue(model.projects.isEmpty)
        model.report.library.projects = [Project(source: try XCTUnwrap(model.candidates.first))]
        XCTAssertTrue(model.candidates.isEmpty)
        var samePath = sample
        samePath.path = model.projects[0].source.path
        XCTAssertTrue(model.report.library.manages(samePath))
        model.report.library.projects.removeAll()
        XCTAssertEqual(model.candidates.count, 2)
    }

    func testChangedCandidateCannotBeAddedFromStaleResults() async throws {
        let project = try fixture("Changed")
        let source = try Discovery.read(project)
        try fm.removeItem(at: project)
        let coordinator = Coordinator(root: store)
        do {
            _ = try await coordinator.execute(.add(source)) { _ in }
            XCTFail("Removed project should not be added")
        } catch let issue as Issue {
            XCTAssertTrue(issue.text.contains("重新查找"))
        }
        XCTAssertFalse(fm.fileExists(atPath: store.appendingPathComponent("library.json").path))
    }

    @MainActor
    func testLiveSpotlightDiscoveryAtStartup() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIGNONCE_SPOTLIGHT"] == "1")
        let model = AppModel()
        model.busy = "测试期间跳过设备检查"
        model.tick()
        let task = try XCTUnwrap(model.search.task)
        await task.value
        XCTAssertNil(model.search.error)
        let result = model.search.result
        let probe = sampleDir.appendingPathComponent("SignOnceProbe.xcodeproj").resolvingSymlinksInPath().path
        XCTAssertTrue(result.sources.contains { $0.path == probe } || result.unavailable.contains { $0.path == probe })
        XCTAssertTrue(model.projects.isEmpty)
        print("Spotlight discovered \(result.sources.count) eligible, \(result.unavailable.count) unavailable, \(result.skipped.count) skipped")
    }
}
