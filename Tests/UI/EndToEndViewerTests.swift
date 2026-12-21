import Foundation
import XCTest

final class EndToEndViewerTests: XCTestCase {
    @MainActor
    func testFolderNavigationTransformsAndSeparateWindowState() throws {
        let folder = try makeTwoImageFolder()
        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-LightViewUITestOpenPath", folder.path,
        ]
        app.launch()

        XCTAssertTrue(app.groups["viewer.canvas"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.title.contains("01.png"))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title.contains("02.png") })

        for key in ["1", "f", "h", "v"] { app.typeKey(key, modifierFlags: []) }
        app.typeKey(.rightArrow, modifierFlags: .shift)
        XCTAssertTrue(app.groups["viewer.canvas"].exists)

        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(app.windows.count, 2)
        XCTAssertTrue(app.buttons["welcome.openButton"].exists)
        XCTAssertTrue(app.windows.element(boundBy: 0).title.contains("02.png") || app.windows.element(boundBy: 1).title.contains("02.png"))
    }

    @MainActor
    func testRefreshKeepsImageAndJumpCanNavigatePastDamagedFile() throws {
        let folder = try makeTwoImageFolder()
        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)",
            "-LightViewUITestOpenPath", folder.path,
        ]
        app.launch()
        let viewer = app.windows.firstMatch
        XCTAssertTrue(waitUntil { viewer.title.contains("1/2 · 01.png") && viewer.title.contains("100%") })
        app.typeKey("+", modifierFlags: [])
        XCTAssertTrue(waitUntil { viewer.title.contains("120%") })

        try Data("damaged".utf8).write(to: folder.appendingPathComponent("03-damaged.png"))
        try FileManager.default.copyItem(at: folder.appendingPathComponent("01.png"),
                                         to: folder.appendingPathComponent("04-new.png"))
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitUntil { viewer.title.contains("1/4 · 01.png") && viewer.title.contains("120%") })

        app.typeKey("f", modifierFlags: .command)
        let search = app.searchFields["browser.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.typeText("03-damaged")
        search.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil { viewer.title.contains("3/4 · 03-damaged.png") })
        XCTAssertTrue(app.staticTexts["viewer.message"].exists)
        XCTAssertTrue(app.groups["viewer.canvas"].exists)
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { viewer.title.contains("4/4 · 04-new.png") })
    }

    @MainActor
    func testSlideshowSkipsDamagedImageAndListsItAtEnd() throws {
        let folder = try makeTwoImageFolder()
        try Data("damaged".utf8).write(to: folder.appendingPathComponent("01a-damaged.png"))
        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)",
            "-LightViewUITestOpenPath", folder.path, "-playback.slideshowInterval", "1",
        ]
        app.launch()
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title.contains("1/3 · 01.png") })
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title.contains("3/3 · 02.png") })
        XCTAssertTrue(app.staticTexts["Images Skipped in Slideshow"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textViews.containing(NSPredicate(format: "value CONTAINS %@", "01a-damaged.png")).firstMatch.exists)
    }

    @MainActor
    func testOpenEventGroupsFilesAcrossFolders() throws {
        let firstFolder = try makeTwoImageFolder()
        let secondFolder = try makeTwoImageFolder()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-LightViewUITestEmptyWindow", "YES"]
        app.launch()
        let products = Bundle(for: Self.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let appURL = products.appendingPathComponent("LightView.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: appURL.path))
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-a", appURL.path, firstFolder.appendingPathComponent("02.png").path,
                          secondFolder.appendingPathComponent("01.png").path]
        try open.run()
        open.waitUntilExit()
        XCTAssertEqual(open.terminationStatus, 0)

        let viewer = app.windows.firstMatch
        XCTAssertTrue(waitUntil { viewer.title.contains("1/2 ·") })
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { viewer.title.contains("2/2 ·") })
        XCTAssertEqual(app.windows.count, 1)
    }

    @MainActor
    func testFinderFocusesAlreadyOpenImage() throws {
        let folder = try makeTwoImageFolder()
        let app = XCUIApplication()
        let first = folder.appendingPathComponent("01.png")
        let second = folder.appendingPathComponent("02.png")
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-LightViewUITestOpenPath", first.path]
        app.launch()
        XCTAssertTrue(waitUntil(timeout: 8) { app.windows.firstMatch.exists && app.windows.firstMatch.title.contains("01.png") })
        XCTAssertEqual(app.windows.count, 1)
        try sendOpenEvent(second)
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title.contains("02.png") })
        XCTAssertEqual(app.windows.count, 2)
        try sendOpenEvent(first)
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title.contains("01.png") })
        XCTAssertEqual(app.windows.count, 2)
    }

    @MainActor
    func testOpenPanelReusesCurrentViewerAndNewWindowAllowsComparison() throws {
        let folder = try makeTwoImageFolder()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES",
                               "-LightViewUITestOpenPath", folder.appendingPathComponent("01.png").path]
        app.launch()
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title.contains("01.png") })
        let second = folder.appendingPathComponent("02.png")
        chooseFile(second, in: app)
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title.contains("02.png") })
        XCTAssertEqual(app.windows.count, 1)

        app.typeKey("n", modifierFlags: .command)
        chooseFile(second, in: app)
        XCTAssertTrue(waitUntil { app.windows.matching(NSPredicate(format: "title CONTAINS %@", "02.png")).count == 2 })
    }

    @MainActor
    func testDoubleClickZoomAndImageContextMenu() throws {
        let folder = try makeTwoImageFolder()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)",
                               "-viewer.allowsFitUpscaling", "NO", "-viewer.initialZoomMode", "fit",
                               "-LightViewUITestOpenPath", folder.appendingPathComponent("01.png").path]
        app.launch()
        let viewer = app.windows.firstMatch
        XCTAssertTrue(waitUntil { viewer.title.contains(" · 100% · ") })
        let canvas = app.groups["viewer.canvas"]
        let center = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.doubleClick()
        XCTAssertTrue(waitUntil { viewer.title.contains(" · 200% · ") })
        center.doubleClick()
        XCTAssertTrue(waitUntil { viewer.title.contains(" · 100% · ") })
        center.rightClick()
        for title in ["Fit to Window", "Actual Size", "Get Info", "Reveal in Finder", "Copy Current File"] {
            XCTAssertTrue(app.menuItems[title].exists, title)
        }
    }

    private func sendOpenEvent(_ url: URL) throws {
        let products = Bundle(for: Self.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", products.appendingPathComponent("LightView.app").path, url.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    @MainActor
    private func chooseFile(_ url: URL, in app: XCUIApplication) {
        app.typeKey("o", modifierFlags: .command)
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(url.path)
        app.typeKey(.return, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
    }

    @MainActor
    func testHelpReopensWelcomeAndAnimationCanPause() {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Animation/disposal.gif")
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-LightViewUITestOpenPath", fixture.path]
        app.launch()

        XCTAssertTrue(app.groups["viewer.canvas"].waitForExistence(timeout: 5))
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.groups["viewer.canvas"].exists)
        app.menuBars.menuBarItems["Help"].click()
        app.menuItems["LightView Keyboard & Gestures"].click()
        XCTAssertTrue(app.buttons["welcome.openButton"].waitForExistence(timeout: 3))
    }

    private func makeTwoImageFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightView-E2E-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M/wHwAF/gL+AvwNkwAAAABJRU5ErkJggg==")!
        try png.write(to: folder.appendingPathComponent("01.png"), options: .atomic)
        try png.write(to: folder.appendingPathComponent("02.png"), options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 3, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }
}
