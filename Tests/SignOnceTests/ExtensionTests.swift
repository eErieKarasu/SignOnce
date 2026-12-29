import XCTest
@testable import SignOnce

let widgetDir = sampleDir.deletingLastPathComponent().appendingPathComponent("WidgetProbe")

final class ExtensionTests: XCTestCase {
    private let fm = FileManager.default
    private var tmp: URL!
    private var project: URL { tmp.appendingPathComponent("WidgetProbe.xcodeproj") }
    private var app: URL { tmp.appendingPathComponent("WidgetProbe.app") }
    private var plugins: URL { app.appendingPathComponent("PlugIns") }
    private var widget: URL { plugins.appendingPathComponent("ProbeWidget.appex") }
    private var source: Source!
    private var child: BundleTarget!
    private let early = Date().addingTimeInterval(3600)
    private let late = Date().addingTimeInterval(7 * 86400)

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.copyItem(at: widgetDir, to: tmp)
        source = try Discovery.read(project, selectedTeam: sample.team)
        child = try XCTUnwrap(source.extensions.first)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: tmp) }

    func testDiscoveryAndCompatibility() throws {
        let result = Discovery.indexed([project], excluding: tmp.appendingPathComponent("store"))
        let candidate = try XCTUnwrap(result.sources.first)
        XCTAssertEqual(result.matching("ProbeWidget").sources, [candidate])
        XCTAssertEqual(result.matching(candidate.bundle + ".widget").sources, [candidate])
        XCTAssertEqual(candidate.extensions, [BundleTarget(name: "ProbeWidget", bundle: candidate.bundle + ".widget",
                                                          release: Release(version: "1.0", build: "1"))])
        XCTAssertEqual(candidate.selectingTeam(sample.team), source)
        XCTAssertEqual(try source.reread(), source)
        let data = try JSONEncoder().encode(source)
        XCTAssertEqual(try JSONDecoder().decode(Source.self, from: data), source)
        let legacy = try JSONEncoder().encode(sample)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("embeddedExtensions"))
        XCTAssertTrue(try JSONDecoder().decode(Source.self, from: legacy).extensions.isEmpty)
    }

    func testRefusesInvalidEmbedSettingsTeamsAndNonExtensionTargets() throws {
        let pbx = project.appendingPathComponent("project.pbxproj")
        let original = try String(contentsOf: pbx, encoding: .utf8)
        let id = "$(PROBE_ID).widget"
        let cases = [
            ("dstSubfolderSpec = 13", "dstSubfolderSpec = 7", "嵌入"),
            (id, "$(PROBE_ID)other.widget", "应用标识"),
            ("SKIP_INSTALL = YES", "CODE_SIGN_STYLE = Manual", "自动签名"),
            ("SKIP_INSTALL = YES", "DEVELOPMENT_TEAM = INVALID", "团队 ID"),
            ("SKIP_INSTALL = YES", "MARKETING_VERSION = \"\"", "版本号"),
            ("com.apple.product-type.app-extension", "com.apple.product-type.framework", "附加目标")
        ]
        for (needle, replacement, expected) in cases {
            try original.replacingOccurrences(of: needle, with: replacement).write(to: pbx, atomically: true, encoding: .utf8)
            let scan = Discovery.scan(project)
            XCTAssertTrue(scan.sources.isEmpty, replacement)
            XCTAssertTrue(scan.unavailable.first?.reason.contains(expected) == true, replacement)
        }
        let conflict = original.replacingOccurrences(of: "CODE_SIGN_STYLE = Automatic", with: "DEVELOPMENT_TEAM = ABCDE12345")
            .replacingOccurrences(of: "SKIP_INSTALL = YES", with: "DEVELOPMENT_TEAM = OTHER12345")
        try conflict.write(to: pbx, atomically: true, encoding: .utf8)
        XCTAssertTrue(Discovery.scan(project).unavailable.first?.reason.contains("团队不一致") == true)
    }

    func testMultipleExtensionsAndTestsInOneProject() throws {
        let pbx = project.appendingPathComponent("project.pbxproj")
        var file = try plist(Data(contentsOf: pbx))
        var objects = try XCTUnwrap(file["objects"] as? [String: Plist])
        let root = try XCTUnwrap(file["rootObject"] as? String)
        let targets = try XCTUnwrap(objects[root]?["targets"] as? [String])
        objects[root]?["targets"] = targets + ["Share", "Tests"]
        objects["Tests"] = ["isa": "PBXNativeTarget", "productType": "com.apple.product-type.bundle.ui-testing"]
        objects["Share"] = ["isa": "PBXNativeTarget", "name": "Share", "productType": "com.apple.product-type.app-extension",
                            "productReference": "Product", "buildConfigurationList": "Configs"]
        objects["Configs"] = ["buildConfigurations": ["Config"]]
        objects["Product"] = ["isa": "PBXFileReference", "path": "Share.appex", "sourceTree": "BUILT_PRODUCTS_DIR"]
        objects["Copy"] = ["isa": "PBXBuildFile", "fileRef": "Product"]
        let phase = try XCTUnwrap(objects.first { $0.value["isa"] as? String == "PBXCopyFilesBuildPhase" }?.key)
        let files = try XCTUnwrap(objects[phase]?["files"] as? [String])
        objects[phase]?["files"] = files + ["Copy"]
        func configure(_ id: String) throws {
            objects["Config"] = ["name": "Release", "buildSettings": ["PRODUCT_BUNDLE_IDENTIFIER": id]]
            file["objects"] = objects
            try PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0).write(to: pbx)
        }
        try configure("$(PROBE_ID).share")
        let result = try Discovery.read(project, selectedTeam: sample.team)
        XCTAssertEqual(result.extensions.map(\.name), ["ProbeWidget", "Share"])
        try configure("$(PROBE_ID).widget")
        XCTAssertTrue(Discovery.scan(project).unavailable.first?.reason.contains("重复") == true)
    }

    private func write(_ target: BundleTarget, to url: URL, overrides: Plist = [:]) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        var info: Plist = ["CFBundleIdentifier": target.bundle, "CFBundleVersion": target.release.build,
                           "CFBundleShortVersionString": target.release.version]
        if url.pathExtension == "appex" {
            info["CFBundlePackageType"] = "XPC!"
            info["NSExtension"] = ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]
        }
        info.merge(overrides) { _, new in new }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Info.plist"))
    }

    func testChecksEveryBundleAndTakesEarliestExpirationInEitherOrder() throws {
        let share = BundleTarget(name: "Share", bundle: source.bundle + ".share", release: source.release)
        source.embeddedExtensions = [child, share]
        let other = plugins.appendingPathComponent("Share.appex")
        try write(source.appTarget, to: app)
        try write(child, to: widget)
        try write(share, to: other)
        let bundles = [app.lastPathComponent: source.bundle, widget.lastPathComponent: child.bundle, other.lastPathComponent: share.bundle]
        for first in bundles.keys {
            var checked: [String] = []
            let result = try Xcode.validatePackage(at: app, source: source, phone: testPhone.id) { url in
                checked.append(url.lastPathComponent)
                let id = try XCTUnwrap(bundles[url.lastPathComponent])
                return signature(for: id, expires: url.lastPathComponent == first ? early : late)
            }
            XCTAssertEqual(result, early)
            XCTAssertEqual(checked.sorted(), bundles.keys.sorted())
        }
    }

    func testMissingDuplicateUnexpectedOrRedirectedExtensionIsRejected() throws {
        try write(source.appTarget, to: app)
        func check() throws -> Date {
            try Xcode.validatePackage(at: app, source: source, phone: testPhone.id) { url in
                signature(for: url.pathExtension == "app" ? source.bundle : child.bundle, expires: late)
            }
        }
        XCTAssertThrowsError(try check())
        try write(child, to: widget)
        XCTAssertEqual(try check(), late)
        let duplicate = plugins.appendingPathComponent("Duplicate.appex")
        try fm.copyItem(at: widget, to: duplicate)
        XCTAssertThrowsError(try check())
        try fm.removeItem(at: duplicate)
        try write(child, to: widget, overrides: ["CFBundleVersion": "99"])
        XCTAssertThrowsError(try check())
        try write(child, to: widget, overrides: ["NSExtension": Plist()])
        XCTAssertThrowsError(try check())
        try write(child, to: widget, overrides: ["CFBundleIdentifier": source.bundle + ".unexpected"])
        XCTAssertThrowsError(try check())
        try write(child, to: widget)
        let external = tmp.appendingPathComponent("Other.appex")
        try fm.moveItem(at: widget, to: external)
        try fm.createSymbolicLink(at: widget, withDestinationURL: external)
        XCTAssertThrowsError(try check())
        try fm.removeItem(at: widget)
        try fm.moveItem(at: external, to: widget)
        source.embeddedExtensions = nil
        XCTAssertThrowsError(try check())
        try fm.removeItem(at: plugins)
        XCTAssertEqual(try check(), late)
    }

    func testChildRequiresOwnValidProfileAndSignedEntitlements() throws {
        try write(source.appTarget, to: app)
        try write(child, to: widget)
        let good = signature(for: child.bundle, expires: late)
        let host = signature(for: source.bundle, expires: late)
        let failures: [(Plist, Plist)] = [
            (host.rights, host.profile), (host.rights, good.profile), (good.rights, host.profile),
            ([:], good.profile), (good.rights, [:]),
            (good.rights, good.profile.merging(["ExpirationDate": Date.distantPast]) { _, new in new }),
            (good.rights, good.profile.merging(["TeamIdentifier": ["OTHER12345"]]) { _, new in new }),
            (good.rights, good.profile.merging(["ProvisionedDevices": ["OTHER"]]) { _, new in new }),
            (good.rights.merging(["get-task-allow": false]) { _, new in new }, good.profile)
        ]
        for failure in failures {
            XCTAssertThrowsError(try Xcode.validatePackage(at: app, source: source, phone: testPhone.id) { url in
                url.pathExtension == "app" ? host : failure
            }) { error in
                XCTAssertTrue(Issue.safe(error).text.contains(self.child.name))
            }
        }
    }
}

private func signature(for id: String, expires: Date) -> (rights: Plist, profile: Plist) {
    let rights: Plist = ["application-identifier": sample.team + "." + id,
                         "com.apple.developer.team-identifier": sample.team, "get-task-allow": true]
    let profile: Plist = ["TeamIdentifier": [sample.team], "ProvisionedDevices": [testPhone.id],
                          "ExpirationDate": expires, "Entitlements": rights]
    return (rights, profile)
}
