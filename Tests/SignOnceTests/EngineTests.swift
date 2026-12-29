import XCTest
@testable import SignOnce

let testPhone = Phone(id: "PHONE", name: "iPhone 16 Pro", transport: "localNetwork", available: true, developer: true)

final class MockTools: Tools {
    var devices = [testPhone]
    var apps: [String: Installed] = [:]
    var expires = Date().addingTimeInterval(86400)
    var failBuild = false
    var missingReceipt = false
    var loseConnection = false
    var offline = false
    var changeDuringBuild = false
    var inputName = "SignOnceProbe.swift"
    var built: [(Source, String)] = []
    var installations = 0

    func version() throws -> String { "Xcode Test" }
    func phones() throws -> [Phone] { devices }
    func installed(phone: Phone, bundle: String) throws -> Installed? {
        if offline { throw Issue.offline }
        return apps[bundle]
    }
    func build(project: URL, source: Source, phone: Phone) throws -> Build {
        if failBuild { throw Issue("模拟构建失败") }
        let code = try String(contentsOf: project.deletingLastPathComponent().appendingPathComponent(inputName), encoding: .utf8)
        built.append((source, code))
        if changeDuringBuild { apps[source.bundle] = Installed(release: source.release, location: "file:///unknown", developer: true) }
        return Build(app: project, expires: expires)
    }
    func install(_ app: URL, phone: Phone, bundle: String) throws -> Receipt {
        installations += 1
        let path = "file:///private/\(installations)/Probe.app/"
        apps[bundle] = Installed(release: built.last!.0.release, location: path, developer: true)
        if missingReceipt { throw Issue.unverified }
        if loseConnection { offline = true }
        return Receipt(location: path)
    }
}

let sampleDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples/SignOnceProbe")

final class EngineTests: XCTestCase {
    var tmp: URL!
    var repo: Repository!
    var mock: MockTools!
    var engine: Engine!
    var source: Source!
    var file: URL!
    var report: Report!
    var project: Project { report.library.projects[0] }
    var state: Decision { Decision(project: project, seen: report.observations[project.id]!, phoneID: report.active?.id) }

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = tmp.appendingPathComponent("中文 路径")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sampleDir, to: dir)
        file = dir.appendingPathComponent("SignOnceProbe.swift")
        let pbx = dir.appendingPathComponent("SignOnceProbe.xcodeproj/project.pbxproj")
        let config = try String(contentsOf: pbx, encoding: .utf8)
        try config.replacingOccurrences(of: "DEVELOPMENT_TEAM = \"\"", with: "DEVELOPMENT_TEAM = ABCDE12345").write(to: pbx, atomically: true, encoding: .utf8)
        let result = Discovery.scan(dir)
        source = try XCTUnwrap(result.sources.first, result.skipped.joined())
        repo = try Repository(root: tmp.appendingPathComponent("store"))
        mock = MockTools()
        engine = Engine(repo: repo, tools: mock, work: try repo.temporaryDirectory())
        report = try engine.check(library: Library(projects: [Project(source: source)]), command: .check)
    }
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: tmp)
    }
    func command(_ action: Action, adopt: Bool = false) -> Command {
        let digest = action == .renew ? project.current!.snapshot.digest : state.seen.digest!
        return .run(Request(projectID: project.id, action: action, observed: state.seen.device, digest: digest,
                            phoneID: testPhone.id, acknowledgeExternal: adopt))
    }
    func runCheck(_ command: Command = .check) throws {
        report = try engine.check(library: report.library, command: command)
    }
    func install() throws {
        try runCheck(command(.install))
        XCTAssertNil(report.issue)
        XCTAssertNotNil(project.current)
    }
    func modify() throws {
        try "// new".write(to: file, atomically: true, encoding: .utf8)
        try runCheck()
    }
    func testInstallRenewAndUpdateSameVersion() throws {
        XCTAssertEqual(state.actions, [.install])
        try install()
        XCTAssertEqual(state.actions, [.renew])
        XCTAssertNil(project.renewed)
        let original = project.current!.snapshot
        try modify()
        XCTAssertEqual(state.actions, [.renew, .update])
        mock.expires.addTimeInterval(86400)
        try runCheck(command(.renew))
        let last = try XCTUnwrap(project.renewed)
        XCTAssertEqual(mock.built.first?.1, mock.built.last?.1)
        XCTAssertEqual(project.current?.snapshot, original)
        try runCheck(command(.update))
        XCTAssertEqual(mock.built.last?.1, "// new")
        XCTAssertEqual(project.renewed, last)
        XCTAssertNotEqual(project.current?.snapshot.digest, original.digest)
        XCTAssertEqual(state.actions, [.renew])
        mock.expires.addTimeInterval(600)
        try runCheck(command(.renew))
        XCTAssertEqual(mock.built.last?.1, "// new")
        XCTAssertEqual(try repo.load().projects[0].history.map(\.action), [.renew, .update, .renew, .install])
    }
    func testExtensionOnlyEditWaitsForUpdateAndRenewalRequiresLaterPackageExpiry() throws {
        let dir = tmp.appendingPathComponent("Widget")
        try FileManager.default.copyItem(at: widgetDir, to: dir)
        let widget = try Discovery.read(dir.appendingPathComponent("WidgetProbe.xcodeproj"), selectedTeam: sample.team)
        mock.inputName = "ProbeWidget.swift"
        file = dir.appendingPathComponent(mock.inputName)
        report = try engine.check(library: Library(projects: [Project(source: widget)]), command: .check)
        try install()
        let original = try XCTUnwrap(project.current)
        XCTAssertEqual(original.snapshot.source.extensions, widget.extensions)
        XCTAssertEqual(original.expires, mock.expires)
        try modify()
        XCTAssertEqual(state.actions, [.renew, .update])
        report = try engine.check(library: repo.load(), command: .scheduled)
        XCTAssertEqual(mock.installations, 1)
        XCTAssertEqual(project.current, original)
        XCTAssertEqual(project.history.first?.status, .failed)
        mock.expires.addTimeInterval(5 * 86400)
        try runCheck(.scheduled)
        XCTAssertEqual(mock.installations, 2)
        XCTAssertEqual(mock.built.first?.1, mock.built.last?.1)
        XCTAssertEqual(project.current?.snapshot, original.snapshot)
        XCTAssertEqual(project.history.first?.expires, mock.expires)
        XCTAssertFalse(state.shouldRenew(now: Date()))
        mock.expires.addTimeInterval(-3600)
        try runCheck(command(.update))
        XCTAssertEqual(mock.installations, 2)
        XCTAssertEqual(project.current?.snapshot, original.snapshot)
        mock.expires.addTimeInterval(3600)
        try runCheck(command(.update))
        XCTAssertEqual(mock.installations, 3)
        XCTAssertEqual(mock.built.last?.1, "// new")
        XCTAssertNotEqual(project.current?.snapshot.digest, original.snapshot.digest)
        mock.expires.addTimeInterval(3600)
        try runCheck(command(.renew))
        XCTAssertEqual(mock.installations, 4)
        XCTAssertEqual(mock.built.last?.1, "// new")
        XCTAssertEqual(try repo.load().projects.first?.current?.expires, mock.expires)
    }
    func testNoAutomaticInstallOrUpdate() throws {
        try runCheck(.scheduled)
        XCTAssertTrue(mock.built.isEmpty)
        try install()
        try modify()
        mock.expires.addTimeInterval(86400)
        try runCheck(.scheduled)
        XCTAssertEqual(mock.installations, 2)
        XCTAssertEqual(mock.built.first?.1, mock.built.last?.1)
        XCTAssertTrue(project.history.first!.automatic)
    }
    func testWindowAndPaused() throws {
        try install()
        let date = project.current!.expires.addingTimeInterval(-72 * 3600)
        XCTAssertFalse(state.shouldRenew(now: date.addingTimeInterval(-1)))
        XCTAssertTrue(state.shouldRenew(now: date))
        report.library.projects[0].automatic = false
        try runCheck(.scheduled)
        XCTAssertEqual(mock.installations, 1)
        XCTAssertEqual(state.actions, [.renew])
    }
    func testManualOutsideWindowAndUnavailableSource() throws {
        mock.expires.addTimeInterval(6 * 86400)
        try install()
        try FileManager.default.removeItem(at: source.directory)
        try runCheck(.scheduled)
        XCTAssertEqual(mock.installations, 1)
        XCTAssertEqual(state.actions, [.renew])
        mock.expires.addTimeInterval(600)
        try runCheck(command(.renew))
        XCTAssertNotNil(project.renewed)
    }
    func testReusedProfileDoesNotOverwrite() throws {
        try install()
        let old = project.current
        try runCheck(command(.renew))
        XCTAssertEqual(project.current, old)
        XCTAssertEqual(mock.installations, 1)
        XCTAssertNil(project.renewed)
        XCTAssertEqual(project.history.first?.status, .failed)
    }
    func testFailedUpdateRetainsSnapshot() throws {
        try install()
        let old = project.current
        try modify()
        mock.failBuild = true
        try runCheck(command(.update))
        XCTAssertEqual(project.current, old)
        XCTAssertEqual(mock.installations, 1)
        XCTAssertEqual(project.history.first?.status, .failed)
    }
    func testConcurrentSourceEditRefused() throws {
        let stale = command(.install)
        try modify()
        try runCheck(stale)
        XCTAssertEqual(report.issue, .changed)
        XCTAssertTrue(mock.built.isEmpty)
    }
    func testPhoneChangeAndOfflineAreNotAbsence() throws {
        try install()
        mock.offline = true
        try runCheck(.scheduled)
        XCTAssertEqual(state.actions, [])
        mock.offline = false
        mock.devices = [Phone(id: "OTHER", name: "iPhone", transport: "wired", available: true, developer: true)]
        try runCheck(.scheduled)
        XCTAssertNil(report.active)
        XCTAssertEqual(state.actions, [])
        XCTAssertEqual(mock.installations, 1)
    }
    func testExternalSourceRequiresAcknowledgement() throws {
        mock.apps[source.bundle] = Installed(release: source.release, location: "file:///external", developer: true)
        try runCheck(.scheduled)
        XCTAssertTrue(state.external)
        XCTAssertTrue(state.actions.isEmpty)
        try runCheck(command(.update))
        XCTAssertTrue(mock.built.isEmpty)
        try runCheck(command(.update, adopt: true))
        XCTAssertEqual(state.actions, [.renew])
    }
    func testStoreAppAndDowngradeBlocked() throws {
        mock.apps[source.bundle] = Installed(release: source.release, location: "file:///store", developer: false)
        try runCheck()
        XCTAssertFalse(state.mayUpdate)
        mock.apps[source.bundle] = Installed(release: Release(version: "2.0", build: "1"), location: "file:///dev", developer: true)
        try runCheck()
        XCTAssertFalse(state.mayUpdate)
    }
    func testSameVersionChangedOnDeviceDuringBuild() throws {
        try install()
        mock.expires.addTimeInterval(86400)
        mock.changeDuringBuild = true
        try runCheck(command(.renew))
        XCTAssertEqual(report.issue, .conflict)
        XCTAssertEqual(mock.installations, 1)
    }
    func testNoReceiptCannotReplayEvenAfterRestart() throws {
        mock.missingReceipt = true
        try runCheck(command(.install))
        XCTAssertNotNil(project.pending)
        report = try engine.check(library: repo.load(), command: .scheduled)
        XCTAssertTrue(state.actions.isEmpty)
        XCTAssertNil(project.current)
        XCTAssertEqual(mock.installations, 1)
    }
    func testRecoveryAfterLostConnection() throws {
        mock.loseConnection = true
        try runCheck(command(.install))
        XCTAssertNotNil(project.pending)
        mock.offline = false
        report = try engine.check(library: repo.load(), command: .check)
        XCTAssertNil(project.pending)
        XCTAssertNotNil(project.current)
        XCTAssertEqual(mock.installations, 1)
        XCTAssertEqual(project.history.first?.status, .success)
    }
    func testTamperedSnapshotNeverUsed() throws {
        try install()
        let target = repo.snapshots.folder(project.id, project.current!.snapshot.digest)
        try "wrong".write(to: target.appendingPathComponent("SignOnceProbe.swift"), atomically: true, encoding: .utf8)
        try runCheck(.scheduled)
        XCTAssertFalse(state.actions.contains(.renew))
        XCTAssertEqual(mock.installations, 1)
    }
    func testTwoProjectsAndExclusiveLock() throws {
        XCTAssertThrowsError(try Repository(root: repo.root))
        let secondDir = tmp.appendingPathComponent("second")
        try FileManager.default.copyItem(at: source.directory, to: secondDir)
        let url = secondDir.appendingPathComponent("SignOnceProbe.xcodeproj/project.pbxproj")
        let text = try String(contentsOf: url, encoding: .utf8)
        try text.replacingOccurrences(of: source.bundle, with: "local.test.second").write(to: url, atomically: true, encoding: .utf8)
        let second = Project(source: try Discovery.read(url.deletingLastPathComponent()))
        report.library.projects.append(second)
        try install()
        let seen = report.observations[second.id]!
        try runCheck(.run(Request(projectID: second.id, action: .install, observed: seen.device, digest: seen.digest!, phoneID: testPhone.id)))
        report.library.projects[0].automatic = false
        mock.expires.addTimeInterval(1000)
        try runCheck(.scheduled)
        XCTAssertNil(project.renewed)
        XCTAssertNotNil(report.library.projects[1].renewed)
        XCTAssertEqual(mock.installations, 3)
    }
    func testSymlinkRejected() throws {
        try FileManager.default.createSymbolicLink(at: source.directory.appendingPathComponent("redirect"), withDestinationURL: tmp)
        try runCheck()
        XCTAssertNil(state.seen.digest)
    }
    func testMovingInstallationAfterReceiptBlocksRecovery() throws {
        mock.loseConnection = true
        try runCheck(command(.install))
        mock.offline = false
        mock.apps[source.bundle] = Installed(release: source.release, location: "file:///external", developer: true)
        try runCheck(.scheduled)
        XCTAssertNotNil(project.pending)
        XCTAssertTrue(state.actions.isEmpty)
        XCTAssertNil(project.current)
        XCTAssertEqual(mock.installations, 1)
    }
    func testScheduledInstallRejectedEvenWithValidDigest() throws {
        let request = Request(projectID: project.id, action: .install, observed: .absent,
                              digest: state.seen.digest!, phoneID: testPhone.id, automatic: true)
        try runCheck(.run(request))
        XCTAssertEqual(report.issue, .conflict)
        XCTAssertTrue(mock.built.isEmpty)
    }
    func testExternalReplacementWithSameVersionStopsSchedule() throws {
        try install()
        mock.apps[source.bundle] = Installed(release: source.release, location: "file:///changed", developer: true)
        mock.expires.addTimeInterval(8000)
        try runCheck(.scheduled)
        XCTAssertTrue(state.external)
        XCTAssertNil(state.confirmed)
        XCTAssertEqual(mock.installations, 1)
    }
    func testChangedTeamCannotUpdate() throws {
        try install()
        let file = source.url.appendingPathComponent("project.pbxproj")
        let config = try String(contentsOf: file, encoding: .utf8)
        try config.replacingOccurrences(of: source.team, with: "OTHER12345").write(to: file, atomically: true, encoding: .utf8)
        try runCheck()
        XCTAssertNil(state.seen.local)
        XCTAssertEqual(state.actions, [.renew])
    }
    func testDeclaredTeamIsNotReusedAsImplicitSelectionWhenRemoved() throws {
        let saved = try repo.load()
        XCTAssertNil(saved.projects[0].source.selectedTeam)
        let pbx = source.url.appendingPathComponent("project.pbxproj")
        let config = try String(contentsOf: pbx, encoding: .utf8)
        try config.replacingOccurrences(of: source.team, with: "\"\"").write(to: pbx, atomically: true, encoding: .utf8)
        report = try engine.check(library: saved, command: .check)
        XCTAssertNil(state.seen.local)
        XCTAssertTrue(state.actions.isEmpty)
    }
    func testSelectedTeamAndConfigurationSurviveSnapshotRenewalAndUpdate() throws {
        let config = try configureProbe(source.url)
        let choice = try Discovery.read(source.url, selectedTeam: "TEST123456")
        report = try engine.check(library: Library(projects: [Project(source: choice)]), command: .check)
        try install()
        let original = try XCTUnwrap(project.current?.snapshot)
        XCTAssertEqual(original.source.selectedTeam, "TEST123456")
        let text = try String(contentsOf: config, encoding: .utf8)
        try (text + "\nCURRENT_PROJECT_VERSION = 30").write(to: config, atomically: true, encoding: .utf8)
        mock.expires.addTimeInterval(3600)
        report = try engine.check(library: repo.load(), command: .scheduled)
        XCTAssertEqual(mock.built.map { $0.0.release.build }, ["29", "29"])
        XCTAssertEqual(project.current?.snapshot, original)
        XCTAssertEqual(state.actions, [.renew, .update])
        try runCheck(command(.update))
        XCTAssertEqual(project.current?.snapshot.source.release.build, "30")
        try (text + "\nDEVELOPMENT_TEAM = OTHER12345").write(to: config, atomically: true, encoding: .utf8)
        try runCheck()
        XCTAssertNil(state.seen.local)
        XCTAssertEqual(state.actions, [.renew])
        mock.expires.addTimeInterval(3600)
        try runCheck(command(.renew))
        XCTAssertEqual(mock.built.map { $0.0.release.build }, ["29", "29", "30", "30"])
        XCTAssertEqual(Set(mock.built.map { $0.0.team }), ["TEST123456"])
        XCTAssertEqual(project.current?.snapshot.source.selectedTeam, "TEST123456")
    }
    func testCorruptLibraryFailsClosed() throws {
        try Data("invalid".utf8).write(to: repo.file)
        XCTAssertThrowsError(try repo.load())
        XCTAssertEqual(try Data(contentsOf: repo.file), Data("invalid".utf8))
    }
    func testIgnoredChangesAndDependencyLock() throws {
        let original = state.seen.digest
        let settings = source.url.appendingPathComponent("xcuserdata")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try Data("state".utf8).write(to: settings.appendingPathComponent("user"))
        try runCheck()
        XCTAssertEqual(original, state.seen.digest)
        try Data("resolution".utf8).write(to: source.directory.appendingPathComponent("Package.resolved"))
        try runCheck()
        XCTAssertNotEqual(original, state.seen.digest)
    }
}
