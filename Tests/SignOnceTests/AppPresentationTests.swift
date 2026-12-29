import XCTest
@testable import SignOnce

final class AppPresentationTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var project: URL { root.appendingPathComponent("SignOnceProbe.xcodeproj") }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.copyItem(at: sampleDir, to: root)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testDisplayNameIsSearchableWithoutChangingTargetOrScheme() throws {
        let config = try configureProbe(project)
        let original = try String(contentsOf: config, encoding: .utf8)
        try (original + """

        PRODUCT_NAME = $(TARGET_NAME)
        APP_TITLE = 小船
        INFOPLIST_KEY_CFBundleDisplayName = $(APP_TITLE)
        """).write(to: config, atomically: true, encoding: .utf8)
        let result = Discovery.scan(project)
        let source = try XCTUnwrap(result.matching("小船").sources.first)
        XCTAssertEqual(source.displayName, "小船")
        XCTAssertEqual(source.appTarget.name, "SignOnceProbe")
        XCTAssertEqual(source.scheme, "SignOnceProbe")
        XCTAssertEqual(result.matching("SignOnceProbe").sources, [source])
        XCTAssertNil(source.presentation?.icon)
        XCTAssertEqual(try JSONDecoder().decode(Source.self, from: JSONEncoder().encode(source)), source)
    }

    func testPlistAndProductFallbacksNeverBlockDiscovery() throws {
        try configureProbe(project, target: ["INFOPLIST_FILE": "$(SRCROOT)/Info.plist", "PRODUCT_NAME": "Planner"])
        let file = root.appendingPathComponent("Info.plist")
        func write(_ info: Plist) throws {
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: file)
        }
        try write(["CFBundleDisplayName": "$(PRODUCT_NAME) 日历", "CFBundleName": "其他"])
        XCTAssertEqual(Discovery.scan(project).sources.first?.displayName, "Planner 日历")
        try write(["CFBundleDisplayName": "$(UNKNOWN)", "CFBundleName": "日历"])
        XCTAssertEqual(Discovery.scan(project).sources.first?.displayName, "日历")
        try Data().write(to: file)
        XCTAssertEqual(Discovery.scan(project).sources.first?.displayName, "Planner")
        try configureProbe(project, target: ["PRODUCT_NAME": "$(TARGET_NAME)"])
        XCTAssertEqual(Discovery.scan(project).sources.first?.displayName, "SignOnceProbe")
    }

    func testCatalogFromHostResourcesAndSynchronizedGroups() throws {
        let folder = root.appendingPathComponent("App/Resources/Artwork.xcassets/Primary.appiconset")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"images":[
          {"filename":"Small.png","idiom":"iphone","size":"20x20","scale":"2x"},
          {"filename":"Normal.png","platform":"ios","size":"1024x1024","idiom":"universal"},
          {"filename":"Night.png","appearances":[{"appearance":"luminosity","value":"dark"}]},
          {"filename":"Tint.png","appearances":[{"appearance":"luminosity","value":"tinted"}]}
        ]}
        """.write(to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: folder.appendingPathComponent("Normal.png"))
        let settings = ReleaseSettings(root: root, objects: [
            "SYNC": ["path": "App", "sourceTree": "SOURCE_ROOT"],
            "RES": ["isa": "PBXResourcesBuildPhase", "files": ["FILE"]],
            "FILE": ["fileRef": "ASSETS"],
            "ASSETS": ["path": "App/Resources/Artwork.xcassets", "sourceTree": "SOURCE_ROOT"]
        ], mainGroup: nil)
        let icon = try XCTUnwrap(settings.appIcon(named: "Primary", target: ["fileSystemSynchronizedGroups": ["SYNC"]]))
        XCTAssertEqual(icon, settings.appIcon(named: "Primary", target: ["buildPhases": ["RES"]]))
        XCTAssertNil(settings.appIcon(named: "Primary", target: [:]))
        XCTAssertEqual(icon.standard, "App/Resources/Artwork.xcassets/Primary.appiconset/Normal.png")
        XCTAssertEqual(icon.dark, "App/Resources/Artwork.xcassets/Primary.appiconset/Night.png")
        XCTAssertNotNil(icon.thumbnail(in: root, darkMode: false, pixels: 72))
        // No dark PNG on disk. Fall back to the regular image.
        XCTAssertNotNil(icon.thumbnail(in: root, darkMode: true, pixels: 72))
    }

    func testDoNotReadThroughLinksOrEscapeTheProject() throws {
        try fm.createSymbolicLink(at: root.appendingPathComponent("Alias"), withDestinationURL: project)
        XCTAssertNil(ProjectResource.read("Alias/project.pbxproj", in: root, limit: 65536))
        XCTAssertNil(ProjectResource.read("../SignOnceProbe.swift", in: project, limit: 65536))
        XCTAssertNil(ProjectResource.read("SignOnceProbe.swift", in: root, limit: 16))
        XCTAssertNil(ProjectResource.read(project.path + "/project.pbxproj", in: root, limit: 65536))
    }

    func testExistingRecordPicksUpLocalNameButConfirmedAppKeepsItsOwn() throws {
        let legacy = try JSONDecoder().decode(Source.self, from: JSONEncoder().encode(sample))
        var local = legacy
        local.presentation = AppPresentation(name: "新版", icon: nil)
        let installed = Installed(release: legacy.release, location: "file:///App", developer: true)
        var state = Decision(project: Project(source: legacy), seen: ObservationState(device: .present(installed), local: local),
                             phoneID: testPhone.id)
        XCTAssertTrue(state.external)
        XCTAssertEqual(state.displaySource.displayName, "新版")
        var saved = local
        saved.presentation = AppPresentation(name: "原版", icon: AppIcon(standard: "Primary.png", dark: nil))
        let snapshot = Snapshot(source: saved, digest: "abc", toolchain: "test")
        state.project.current = Confirmation(snapshot: snapshot, phoneID: testPhone.id, installed: installed, expires: Date(), date: Date())
        state.seen.snapshotOK = true
        XCTAssertEqual(state.displaySource.displayName, "原版")
        XCTAssertEqual(state.displaySource.presentation?.icon?.standard, "Primary.png")
        XCTAssertEqual(state.iconRoot(in: root), Snapshots(root: root.appendingPathComponent("Snapshots")).folder(state.project.id, "abc"))
        state.seen.snapshotOK = false
        XCTAssertNil(state.displaySource.presentation?.icon)
        state.seen.device = .absent
        XCTAssertEqual(state.displaySource.displayName, "新版")
        XCTAssertNil(state.iconRoot(in: root))
    }

    func testLegacySnapshotUsesOriginalNameAfterLocalRename() throws {
        let store = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: store) }
        let repo = try Repository(root: store)
        let tools = MockTools()
        let engine = Engine(repo: repo, tools: tools, work: try repo.temporaryDirectory())
        func rename(_ title: String) throws {
            try configureProbe(project, target: ["DEVELOPMENT_TEAM": "ABCDE12345", "INFOPLIST_KEY_CFBundleDisplayName": title])
        }
        try rename("原版")
        var source = try Discovery.read(project)
        source.presentation = nil
        var managed = Project(source: source)
        let digest = try repo.snapshots.digest(root)
        _ = try repo.snapshots.capture(managed, digest: digest, source: source)
        let snapshot = Snapshot(source: source, digest: digest, toolchain: "test")
        let installed = Installed(release: source.release, location: "file:///App", developer: true)
        managed.current = Confirmation(snapshot: snapshot, phoneID: testPhone.id, installed: installed, expires: Date(), date: Date())
        tools.apps[source.bundle] = installed
        try rename("新版")
        let seen = engine.inspect(managed, phone: testPhone)
        let state = Decision(project: managed, seen: seen, phoneID: testPhone.id)
        XCTAssertEqual(state.displaySource.displayName, "原版")
        XCTAssertEqual(seen.local?.displayName, "新版")
        XCTAssertEqual(state.actions, [.renew, .update])
        XCTAssertEqual(tools.installations, 0)
    }
}
