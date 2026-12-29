import XCTest
@testable import SignOnce

// Move the probe's Release settings into a standalone config in a temporary copy.
@discardableResult
func configureProbe(_ project: URL, target: Plist = [:], projectSettings: Plist? = nil) throws -> URL {
    let pbx = project.appendingPathComponent("project.pbxproj")
    var file = try plist(Data(contentsOf: pbx))
    var objects = try XCTUnwrap(file["objects"] as? [String: Plist])
    let release = "AB1000000000000000000014"
    objects[release]?["buildSettings"] = target
    objects[release]?["baseConfigurationReference"] = "APP"
    objects["APP"] = ["isa": "PBXFileReference", "path": "App.xcconfig", "sourceTree": "SOURCE_ROOT"]
    if let projectSettings {
        let base = "AB1000000000000000000004"
        objects[base]?["buildSettings"] = projectSettings
        objects[base]?["baseConfigurationReference"] = "BASE"
        objects["BASE"] = ["isa": "PBXFileReference", "path": "Base.xcconfig", "sourceTree": "<group>"]
        objects["CONFIGS"] = ["isa": "PBXGroup", "path": "Config Files", "sourceTree": "<group>", "children": ["BASE"]]
        objects["AB1000000000000000000005"]?["children"] = ["CONFIGS", "AB1000000000000000000008", "AB1000000000000000000006"]
    }
    file["objects"] = objects
    try PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0).write(to: pbx)
    let config = project.deletingLastPathComponent().appendingPathComponent("App.xcconfig")
    try """
    PRODUCT_BUNDLE_IDENTIFIER = local.example.config
    MARKETING_VERSION = 5.3.6
    CURRENT_PROJECT_VERSION = 29
    CODE_SIGN_STYLE = Automatic
    SUPPORTED_PLATFORMS = iphoneos iphonesimulator
    LD_RUNPATH_SEARCH_PATHS = $(inherited) @executable_path/Frameworks
    """.write(to: config, atomically: true, encoding: .utf8)
    return config
}

final class ReleaseSettingsTests: XCTestCase {
    private let fm = FileManager.default
    private var tmp: URL!
    private var project: URL!
    private var config: URL!
    private var root: URL { project.deletingLastPathComponent() }
    private var store: URL { tmp.appendingPathComponent("store") }

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = tmp.appendingPathComponent("示例 工程")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        try fm.copyItem(at: sampleDir, to: dir)
        project = dir.appendingPathComponent("SignOnceProbe.xcodeproj")
        config = try configureProbe(project)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: tmp) }

    private func write(_ text: String) throws {
        try text.write(to: config, atomically: true, encoding: .utf8)
    }
    private func reason() throws -> String {
        let result = Discovery.scan(project)
        XCTAssertTrue(result.sources.isEmpty)
        XCTAssertTrue(result.skipped.isEmpty)
        return try XCTUnwrap(result.unavailable.first?.reason)
    }

    func testLocalTeamRequiredBeforeAddingAndSavedOnlyInLibrary() async throws {
        let pbx = project.appendingPathComponent("project.pbxproj")
        let before = try [config!, pbx].map { try Data(contentsOf: $0) }
        let found = try XCTUnwrap(Discovery.indexed([project], excluding: store).sources.first)
        XCTAssertEqual(found, Discovery.scan(project).sources.first)
        XCTAssertEqual(found.release, Release(version: "5.3.6", build: "29"))
        XCTAssertEqual(found.bundle, "local.example.config")
        XCTAssertTrue(found.team.isEmpty)
        let choice = try XCTUnwrap(found.selectingTeam("TEST123456"))
        // Force the coordinator to stop after saving, without invoking Xcode or a device.
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let file = store.appendingPathComponent("library.json")
        try JSONEncoder().encode(Library(developerDir: tmp.path)).write(to: file)
        let coordinator = Coordinator(root: store)
        do {
            _ = try await coordinator.execute(.add(found)) { _ in }
            XCTFail("Adding without a team must fail")
        } catch is Issue {}
        let report = try await coordinator.execute(.add(choice)) { _ in }
        XCTAssertEqual(report.library.projects.first?.source, choice)
        let saved = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
        let restored = try XCTUnwrap(saved.projects.first?.source)
        XCTAssertEqual(restored.selectedTeam, "TEST123456")
        XCTAssertEqual(try restored.reread(), choice)
        XCTAssertEqual(try [config!, pbx].map { try Data(contentsOf: $0) }, before)
    }

    func testLayerOrderIncludesGroupsVariablesAndComments() throws {
        try configureProbe(project, target: ["CURRENT_PROJECT_VERSION": 31],
                           projectSettings: ["PRODUCT_PREFIX": "local.example"])
        let folder = root.appendingPathComponent("Config Files")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        SDKROOT = iphoneos
        PRODUCT_PREFIX = ignored
        DEVELOPMENT_TEAM = ABCDE12345
        MARKETING_VERSION = 1.0
        """.write(to: folder.appendingPathComponent("Base.xcconfig"), atomically: true, encoding: .utf8)
        try """
        #include? "../Absent.xcconfig"
        NAME = demo
        CURRENT_PROJECT_VERSION = 30
        MARKETING_VERSION = 2.0
        """.write(to: folder.appendingPathComponent("Shared.xcconfig"), atomically: true, encoding: .utf8)
        try write("""
        // Target config
        #include "Config Files/Shared.xcconfig" // common
        PRODUCT_BUNDLE_IDENTIFIER = "$(PRODUCT_PREFIX).${NAME}"
        DEVELOPMENT_TEAM = $(inherited)
        MARKETING_VERSION = 2.1 // release
        """)
        let source = try Discovery.read(project)
        XCTAssertEqual(source.release, Release(version: "2.1", build: "31"))
        XCTAssertEqual(source.bundle, "local.example.demo")
        XCTAssertEqual(source.team, "ABCDE12345")
        XCTAssertNil(source.selectedTeam)
        XCTAssertNil(source.selectingTeam("OTHER12345"))
        XCTAssertThrowsError(try Discovery.read(project, selectedTeam: "OTHER12345"))
    }

    func testMissingInvalidAndUnsupportedSettingsHaveDistinctReasons() throws {
        let base = try String(contentsOf: config, encoding: .utf8)
        try write(base + "\nMARKETING_VERSION = ")
        XCTAssertTrue(try reason().contains("缺少版本号"))
        try write(base + "\nMARKETING_VERSION = $(UNKNOWN)")
        XCTAssertTrue(try reason().contains("暂不支持解析 Release 的版本号"))
        try write(base + "\nDEVELOPMENT_TEAM = WRONG")
        XCTAssertTrue(try reason().contains("团队 ID 格式无效"))
        try write(base + "\nDEVELOPMENT_TEAM[sdk=iphoneos*] = ABCDE12345")
        XCTAssertTrue(try reason().contains("暂不支持解析 Release 的开发团队"))
        XCTAssertThrowsError(try Discovery.read(project, selectedTeam: "OTHER12345"))
        try write(base + "\nDEVELOPMENT_TEAM = $(LOOP)\nLOOP = $(DEVELOPMENT_TEAM)")
        XCTAssertTrue(try reason().contains("暂不支持解析 Release 的开发团队"))
        try write(base + "\nCODE_SIGN_STYLE = Manual")
        XCTAssertTrue(try reason().contains("自动签名"))
    }

    func testSynchronizedGroupAnchorWithRelativeInclude() throws {
        let folder = root.appendingPathComponent("Config Files")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        #include "../App.xcconfig"
        DEVELOPMENT_TEAM = ABCDE12345
        """.write(to: folder.appendingPathComponent("Target.xcconfig"), atomically: true, encoding: .utf8)
        var settings = ReleaseSettings(root: root, objects: [
            "ROOT": ["isa": "PBXGroup", "children": ["SYNC"]],
            "SYNC": ["isa": "PBXFileSystemSynchronizedRootGroup", "path": "Config Files", "sourceTree": "<group>"]
        ], mainGroup: "ROOT")
        try settings.apply(["baseConfigurationReferenceAnchor": "SYNC",
                            "baseConfigurationReferenceRelativePath": "Target.xcconfig", "buildSettings": [:]])
        XCTAssertEqual(try settings.field("DEVELOPMENT_TEAM", label: "开发团队"), "ABCDE12345")
        XCTAssertEqual(try settings.field("CURRENT_PROJECT_VERSION", label: "构建号"), "29")
    }

    func testNonIOSProjectsStayInSkippedResults() throws {
        try write("SDKROOT = macosx")
        let result = Discovery.scan(project)
        XCTAssertTrue(result.sources.isEmpty)
        XCTAssertTrue(result.unavailable.isEmpty)
        XCTAssertEqual(result.skipped.count, 1)
    }

    func testRejectMissingCyclicExternalSymlinkAndOversizeReferences() throws {
        try write("#include \"Absent.xcconfig\"")
        XCTAssertTrue(try reason().contains("缺少配置文件"))
        try write("#include \"./App.xcconfig\"")
        XCTAssertTrue(try reason().contains("循环引用"))
        try write("#include? \"../External.xcconfig\"")
        XCTAssertTrue(try reason().contains("工程目录之外"))
        try write("#include \"/tmp/External.xcconfig\"")
        XCTAssertTrue(try reason().contains("工程目录之外"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Link"), withDestinationURL: tmp)
        try write("#include? \"Link/External.xcconfig\"")
        XCTAssertTrue(try reason().contains("符号链接"))
        try write(String(repeating: "a", count: 1_048_577))
        XCTAssertTrue(try reason().contains("过大"))
        try fm.removeItem(at: config)
        XCTAssertTrue(try reason().contains("缺少配置文件"))
    }

    func testStaleSelectionCannotOverrideTeamAddedToConfig() async throws {
        let candidate = try XCTUnwrap(Discovery.scan(project).sources.first?.selectingTeam("TEST123456"))
        try write(String(contentsOf: config, encoding: .utf8) + "\nDEVELOPMENT_TEAM = OTHER12345")
        XCTAssertThrowsError(try candidate.reread())
        let coordinator = Coordinator(root: store)
        do {
            _ = try await coordinator.execute(.add(candidate)) { _ in }
            XCTFail("Stale selection must not be saved")
        } catch let issue as Issue { XCTAssertTrue(issue.text.contains("重新查找")) }
        XCTAssertFalse(fm.fileExists(atPath: store.appendingPathComponent("library.json").path))
    }
}
