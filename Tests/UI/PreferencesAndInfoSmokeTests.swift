import Foundation
import XCTest

final class PreferencesAndInfoSmokeTests: XCTestCase {
    @MainActor
    func testPreferencesWindowExposesNativeControls() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-LightViewUITestShowPreferences", "YES",
        ]
        app.launch()

        XCTAssertTrue(app.windows["preferences.window"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.popUpButtons["preferences.appearance"].exists)
        XCTAssertTrue(app.popUpButtons["preferences.background"].exists)
        XCTAssertTrue(app.checkBoxes["preferences.navigationWraps"].exists)
    }

    @MainActor
    func testInformationPanelFollowsNavigation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Static/alpha.png")
        let first = folder.appendingPathComponent("01.png")
        let second = folder.appendingPathComponent("02.png")
        try FileManager.default.copyItem(at: fixture, to: first)
        try FileManager.default.copyItem(at: fixture, to: second)
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-LightViewUITestShowInfoPath", first.path]
        app.launch()

        let informationWindow = app.windows["information.window"]
        XCTAssertTrue(informationWindow.staticTexts["01.png"].waitForExistence(timeout: 5))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(informationWindow.staticTexts["02.png"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testInformationWindowShowsCurrentFilename() throws {
        let fixtureURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LightView-Info-Fixture.png")
        let onePixelPNG = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M/wHwAF/gL+AvwNkwAAAABJRU5ErkJggg=="
        )!
        try onePixelPNG.write(to: fixtureURL, options: .atomic)

        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-LightViewUITestShowInfoPath", fixtureURL.path,
            "-interface.showsViewerToolbar", "YES",
        ]
        app.launch()

        XCTAssertTrue(app.windows["information.window"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[fixtureURL.lastPathComponent].exists)
        XCTAssertFalse(app.staticTexts["information.avifRequirement"].exists)
        XCTAssertTrue(app.buttons["info.copyName"].exists)
        XCTAssertTrue(app.buttons["info.copySize"].exists)

        let informationWindow = app.windows["information.window"]
        app.typeKey("i", modifierFlags: .command)
        XCTAssertTrue(informationWindow.waitForNonExistence(timeout: 3))

        app.typeKey("i", modifierFlags: .command)
        XCTAssertTrue(informationWindow.waitForExistence(timeout: 3))
        let informationButton = app.buttons["viewer.toolbar.information"]
        XCTAssertTrue(informationButton.exists)
        informationButton.click()
        XCTAssertTrue(informationWindow.waitForNonExistence(timeout: 3))
    }
}
