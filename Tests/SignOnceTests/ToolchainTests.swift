import XCTest
@testable import SignOnce

let sample = Source(path: "/Projects/Harbor/Harbor.xcodeproj", name: "Harbor", scheme: "Harbor", team: "ABCDE12345",
                    bundle: "local.demo.harbor", release: Release(version: "2.1.0", build: "48"), schemes: ["Harbor"], scripts: false)

final class ToolchainTests: XCTestCase {
    func testProfileAndEntitlementMismatch() throws {
        let info = ["CFBundleIdentifier": sample.bundle, "CFBundleShortVersionString": "2.1.0", "CFBundleVersion": "48"]
        let rights: Plist = ["application-identifier": sample.team + "." + sample.bundle,
                             "com.apple.developer.team-identifier": sample.team, "get-task-allow": true]
        let expiry = Date().addingTimeInterval(3600)
        var profile: Plist = ["TeamIdentifier": [sample.team], "Entitlements": rights, "ProvisionedDevices": ["PHONE"], "ExpirationDate": expiry]
        XCTAssertEqual(try Xcode.validate(info: info, rights: rights, profile: profile, source: sample, phone: "PHONE"), expiry)
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: rights, profile: profile, source: sample, phone: "OTHER"))
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: [:], profile: profile, source: sample, phone: "PHONE"))
        XCTAssertThrowsError(try Xcode.validate(info: [:], rights: rights, profile: profile, source: sample, phone: "PHONE"))
        profile["TeamIdentifier"] = ["OTHER"]
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: rights, profile: profile, source: sample, phone: "PHONE"))
        profile["TeamIdentifier"] = [sample.team]
        profile["ExpirationDate"] = Date.distantPast
        XCTAssertThrowsError(try Xcode.validate(info: info, rights: rights, profile: profile, source: sample, phone: "PHONE"))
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
