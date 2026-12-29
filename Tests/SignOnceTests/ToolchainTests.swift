import XCTest
@testable import SignOnce

let sample = Source(path: "/Projects/Harbor/Harbor.xcodeproj", name: "Harbor", scheme: "Harbor", team: "ABCDE12345",
                    bundle: "local.demo.harbor", release: Release(version: "2.1.0", build: "48"), schemes: ["Harbor"], scripts: false)

final class ToolchainTests: XCTestCase {
    func testParsingErrorsNameTheInputWithoutLeakingItsContents() throws {
        let text = Data("[Dict]\n\t[Key] application-identifier\n\t[Value] private-id".utf8)
        let array = try PropertyListSerialization.data(fromPropertyList: ["private-id"], format: .xml, options: 0)
        for (data, name) in [(text, "签名权限"), (Data(), "签名权限"), (array, "签名描述文件"), (text, "主应用的 Info.plist")] {
            XCTAssertThrowsError(try plist(data, named: name)) { error in
                let message = Issue.safe(error).text
                XCTAssertTrue(message.contains(name))
                XCTAssertFalse(message.contains("private-id"))
                XCTAssertFalse(message.contains("空间"))
            }
        }
    }

    func testSafeErrorsDistinguishFileFailuresAndDoNotExposeSystemDetails() {
        XCTAssertEqual(Issue.safe(Issue.offline), Issue.offline)
        XCTAssertTrue(Issue.safe(CocoaError(.fileReadNoPermission)).text.contains("读取权限"))
        XCTAssertTrue(Issue.safe(CocoaError(.fileWriteNoPermission)).text.contains("可写"))
        XCTAssertTrue(Issue.safe(CocoaError(.fileWriteOutOfSpace)).text.contains("空间不足"))
        XCTAssertTrue(Issue.safe(CocoaError(.propertyListReadCorrupt)).text.contains("解析"))
        let error = NSError(domain: "Test", code: 42, userInfo: [NSLocalizedDescriptionKey: "/private/secret"])
        let message = Issue.safe(error).text
        XCTAssertTrue(message.contains("42"))
        XCTAssertFalse(message.contains("secret"))
        XCTAssertFalse(message.contains("权限"))
    }

    func testSystemCodesignReturnsParseableEntitlements() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let runner = Runner(developer: try Runner.locate(nil), work: work)
        let binary = work.appendingPathComponent("Probe")
        try "int main(void) { return 0; }".write(to: work.appendingPathComponent("probe.c"), atomically: true, encoding: .utf8)
        try runner.run("xcrun", ["--sdk", "macosx", "clang", "probe.c", "-o", binary.path], task: "构建签名测试程序")
        let id = sample.team + "." + sample.bundle + ".widget"
        let rights: Plist = ["application-identifier": id, "get-task-allow": true]
        try PropertyListSerialization.data(fromPropertyList: rights, format: .xml, options: 0)
            .write(to: work.appendingPathComponent("rights.plist"))
        try runner.run("codesign", ["--force", "--sign", "-", "--entitlements", "rights.plist", binary.path], task: "本机临时签名")
        let result = try Xcode(runner: runner).verifiedEntitlements(at: binary)
        XCTAssertEqual(result["application-identifier"] as? String, id)
        XCTAssertEqual(result["get-task-allow"] as? Bool, true)
    }

    func testProfileAndEntitlementMismatch() throws {
        let info = ["CFBundleIdentifier": sample.bundle, "CFBundleShortVersionString": "2.1.0", "CFBundleVersion": "48"]
        let rights: Plist = ["application-identifier": sample.team + "." + sample.bundle,
                             "com.apple.developer.team-identifier": sample.team, "get-task-allow": true]
        let expiry = Date().addingTimeInterval(3600)
        var profile: Plist = ["TeamIdentifier": [sample.team], "Entitlements": rights, "ProvisionedDevices": ["PHONE"], "ExpirationDate": expiry]
        XCTAssertEqual(try Xcode.validate(info: info, rights: rights, profile: profile, target: sample.appTarget, team: sample.team, phone: "PHONE"), expiry)
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: rights, profile: profile, target: sample.appTarget, team: sample.team, phone: "OTHER")) {
            XCTAssertTrue(Issue.safe($0).text.contains("iPhone"))
        }
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: [:], profile: profile, target: sample.appTarget, team: sample.team, phone: "PHONE"))
        XCTAssertThrowsError(try Xcode.validate(info: [:], rights: rights, profile: profile, target: sample.appTarget, team: sample.team, phone: "PHONE"))
        profile["TeamIdentifier"] = ["OTHER"]
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: rights, profile: profile, target: sample.appTarget, team: sample.team, phone: "PHONE")) {
            XCTAssertTrue(Issue.safe($0).text.contains("团队"))
        }
        profile["TeamIdentifier"] = [sample.team]
        profile["ExpirationDate"] = Date.distantPast
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: rights, profile: profile, target: sample.appTarget, team: sample.team, phone: "PHONE")) {
            XCTAssertTrue(Issue.safe($0).text.contains("已过期"))
        }
    }
    func testReceiptAndDeviceInventory() throws {
        XCTAssertThrowsError(try Xcode.decodeReceipt(["installedApplications": [["bundleID":"wrong"]]], bundle: sample.bundle))
        XCTAssertThrowsError(try Xcode.decodeReceipt([:], bundle: sample.bundle))
        XCTAssertNoThrow(try Xcode.decodeReceipt(["installedApplications": [["bundleID":sample.bundle]]], bundle: sample.bundle))
        XCTAssertThrowsError(try Xcode.decodeApps([:], bundle: sample.bundle))
        XCTAssertThrowsError(try Xcode.decodeApps(["apps":[["bundleIdentifier":"other"]]], bundle: sample.bundle))
        XCTAssertNil(try Xcode.decodeApps(["apps":[]], bundle: sample.bundle))
        let item: Plist = ["bundleIdentifier":sample.bundle, "version":"2.1.0", "bundleVersion":"48", "url":"file:///Demo", "builtByDeveloper":true]
        XCTAssertEqual(try Xcode.decodeApps(["apps":[item]], bundle: sample.bundle)?.release, sample.release)
    }
    func testSimulatorAndUnpairedFiltered() throws {
        let devices = ["sameMachine", "localNetwork", "wired", "offline"].map { transport -> Plist in
            ["hardwareProperties":["udid": transport, "deviceType":"iPhone"],
             "connectionProperties":["transportType":transport, "pairingState":transport == "offline" ? "unpaired":"paired"],
             "deviceProperties":["developerModeStatus":"enabled"]]
        }
        XCTAssertEqual(try Xcode.decodePhones(["devices":devices]).map(\.id), ["localNetwork", "wired"])
    }
    func testReadonlyLiveProbe() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIGNONCE_LIVE_PROBE"] == "1")
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let client = Xcode(runner: Runner(developer: try Runner.locate(nil), work: work))
        XCTAssertFalse(try client.version().isEmpty)
        let phone = try XCTUnwrap(try client.phones().first(where: { $0.available && $0.developer }))
        _ = try client.installed(phone: phone, bundle: "local.signonce.fixture.check")
    }
}
