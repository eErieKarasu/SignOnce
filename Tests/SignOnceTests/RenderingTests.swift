import SwiftUI
import XCTest
@testable import SignOnce

final class RenderingTests: XCTestCase {
    @MainActor
    func testRetryHidesPreviousErrorUntilNewResultArrives() throws {
        let model = AppModel()
        let project = Project(source: sample)
        let oldIssue = Issue("无法解析签名权限，数据格式无效。")
        model.report = Report(library: Library(projects: [project]), active: testPhone, issue: oldIssue)
        model.report.observations[project.id] = ObservationState(device: .absent, local: sample, digest: "a")
        XCTAssertEqual(model.panelMessage, oldIssue.text)
        model.start(.install, project: project)
        XCTAssertNil(model.panelMessage)
        model.navigate(.home)
        model.busy = "正在构建并验证 Harbor"
        XCTAssertNil(model.panelMessage)
        model.report.issue = Issue("描述文件已过期，请在 Xcode 更新签名。")
        model.busy = nil
        XCTAssertEqual(model.panelMessage, model.report.issue?.text)
    }

    @MainActor
    func testMenuBarTemplates() throws {
        let normal = SignOnceIcon.menuImage(attention: false)
        let alert = SignOnceIcon.menuImage(attention: true)
        XCTAssertTrue(normal.isTemplate && alert.isTemplate)
        XCTAssertEqual(normal.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(alert.size, normal.size)
        XCTAssertEqual(normal.accessibilityDescription, "SignOnce")
        XCTAssertEqual(alert.accessibilityDescription, "SignOnce 需要处理")

        func raster(_ image: NSImage, scale: Int) throws -> Data {
            let side = Int(image.size.width) * scale
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            XCTAssertEqual(rep.colorAt(x: 0, y: 0)?.alphaComponent, 0)
            XCTAssertGreaterThan(try XCTUnwrap(rep.colorAt(x: 9 * scale, y: 16 * scale)).alphaComponent, 0.5)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        for scale in [1, 2] {
            XCTAssertNotEqual(try raster(normal, scale: scale), try raster(alert, scale: scale))
        }
    }

    @MainActor
    func testRenderPanels() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["SIGNONCE_RENDER"] == "1")
        _ = NSApplication.shared
        let base = sampleDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/Previews")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let model = AppModel()
        model.report = Report(library: Library(phone: testPhone, lastCheck: Date()), phones: [testPhone], active: testPhone, toolchain: "Xcode 27.2")
        func save(_ name: String, _ dark: Bool = false, _ large: Bool = false) throws {
            let frame = NSRect(x: 0, y: 0, width: 394, height: model.panelHeight)
            let view = Panel(model: model).environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.dynamicTypeSize, large ? .xxxLarge : .large)
                .frame(width: 394, height: frame.height)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : (large ? .accessibilityHighContrastAqua : .aqua))
            let hosting = NSHostingView(rootView: view)
            window.contentView = hosting
            hosting.frame = frame
            window.displayIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: frame))
            hosting.cacheDisplay(in: frame, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: base.appendingPathComponent(name + ".png"))
        }
        try save("Welcome")
        try save("WelcomeDark", true)
        var candidate = sample
        candidate.schemes.append("Harbor Release")
        let unsupported = UnavailableProject(path: "/Projects/Maps/Maps.xcodeproj",
                                             name: "Maps", bundle: "local.example.maps",
                                             schemes: ["Maps"], reason: "暂不支持解析 Release 的版本号（MARKETING_VERSION），请检查条件设置或变量引用。")
        let unconfigured = Source(path: "/Projects/Examples/SignOnceProbe/SignOnceProbe.xcodeproj",
                                  name: "SignOnceProbe", scheme: "SignOnceProbe", team: "",
                                  bundle: "local.signonce.fixture.check", release: Release(version: "1.0", build: "1"),
                                  schemes: ["SignOnceProbe"], scripts: false)
        model.search.result = Discovery(unavailable: [unsupported])
        try save("WelcomeUnavailable")
        model.search.result.sources = [candidate]
        try save("WelcomeFound")
        model.page = .discovery
        model.search.result.sources = [unconfigured]
        model.report.library.projects = [Project(source: candidate)]
        try save("Discovery")
        try save("DiscoveryDark", true)
        var withWidget = sample
        withWidget.embeddedExtensions = [BundleTarget(name: "HarborWidget", bundle: sample.bundle + ".widget", release: sample.release)]
        model.report.library.projects = []
        model.search.result = Discovery(sources: [withWidget])
        try save("DiscoveryExtensions")
        model.page = .home
        for n in 0...1 {
            let source = n == 0 ? sample : Source(path: "/Projects/Leaf/Leaf.xcodeproj", name: "晨间日记", scheme: "Leaf", team: "ABCDE12345",
                                                 bundle: "local.example.leaf", release: Release(version: "1.5", build: "9"), schemes: ["Leaf"], scripts: false)
            let installed = Installed(release: source.release, location: "file:///Demo", developer: true)
            let date = Date().addingTimeInterval(-86400 * (n == 0 ? 1 : 5))
            let snapshot = Snapshot(source: source, digest: "a", toolchain: "Xcode 27.2")
            let project = Project(source: source, current: Confirmation(snapshot: snapshot, phoneID: testPhone.id, installed: installed,
                                                                      expires: date.addingTimeInterval(7 * 86400), date: date), renewed: date)
            model.report.library.projects.append(project)
            model.report.observations[project.id] = ObservationState(device: .present(installed), local: source, digest: n == 0 ? "b" : "a", snapshotOK: true)
        }
        model.search.result = Discovery(sources: [Source(path: "/Projects/Cloud/Cloud.xcodeproj", name: "Cloud", scheme: "Cloud",
                                                        team: sample.team, bundle: "local.demo.cloud", release: sample.release,
                                                        schemes: ["Cloud"], scripts: false)])
        try save("Projects")
        try save("ProjectsDark", true)
        try save("Contrast", false, true)
        model.page = .settings
        try save("Settings")
        model.start(.update, project: model.projects[0])
        try save("Review")
        model.report.observations[model.projects[0].id]?.local = withWidget
        model.start(.update, project: model.projects[0])
        try save("ReviewExtensions")
        model.page = .selection
        model.selection = Discovery(sources: [sample])
        try save("Selection")
    }
}
