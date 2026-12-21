import Foundation
import XCTest
@testable import LightViewCore

final class FolderCatalogTests: XCTestCase {
    func testEnumeratesSupportedVisibleFilesInNaturalOrder() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data().write(to: directory.appendingPathComponent("img10.png"))
        try Data().write(to: directory.appendingPathComponent("img2.png"))
        try Data().write(to: directory.appendingPathComponent("animated.apng"))
        try Data().write(to: directory.appendingPathComponent(".hidden.png"))
        try Data().write(to: directory.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("nested"),
            withIntermediateDirectories: false
        )
        try Data().write(to: directory.appendingPathComponent("nested/inside.jpg"))

        let catalog = try FolderCatalog(directoryURL: directory)

        XCTAssertEqual(catalog.entries.map(\.name), ["animated.apng", "img2.png", "img10.png"])
    }

    func testNeighborHonorsBoundariesAndWrapping() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("1.jpg")
        let second = directory.appendingPathComponent("2.jpg")
        try Data().write(to: first)
        try Data().write(to: second)
        let catalog = try FolderCatalog(directoryURL: directory)

        XCTAssertNil(catalog.neighbor(from: first, direction: .previous, wraps: false))
        XCTAssertEqual(catalog.neighbor(from: first, direction: .previous, wraps: true)?.url, second)
        XCTAssertNil(catalog.neighbor(from: second, direction: .next, wraps: false))
        XCTAssertEqual(catalog.neighbor(from: second, direction: .next, wraps: true)?.url, first)
        XCTAssertNil(catalog.neighbor(from: directory.appendingPathComponent("removed.jpg"), direction: .next, wraps: true))
    }

    func testEmptyDirectoryHasNoEntriesOrNeighbors() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = try FolderCatalog(directoryURL: directory)

        XCTAssertTrue(catalog.entries.isEmpty)
        XCTAssertNil(catalog.neighbor(from: directory.appendingPathComponent("none.png"), direction: .next, wraps: true))
    }

    func testTemporarySelectionUsesOnlySelectedFilesAcrossFolders() {
        let first = URL(fileURLWithPath: "/tmp/folder-b/02.png")
        let second = URL(fileURLWithPath: "/tmp/folder-a/01.png")
        let catalog = FolderCatalog(selection: [first, second, first])
        XCTAssertNil(catalog.directoryURL)
        XCTAssertEqual(catalog.entries.map(\.url), [first, second])
        XCTAssertEqual(catalog.neighbor(from: first, direction: .next, wraps: false)?.url, second)
    }

    func testRefreshRetainsOpenImageWhenItDisappearsFromFolder() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = directory.appendingPathComponent("02.png")
        try Data().write(to: directory.appendingPathComponent("01.png"))
        try Data().write(to: directory.appendingPathComponent("03.png"))
        let refreshed = try FolderCatalog(directoryURL: directory).retaining(current, at: 1)
        XCTAssertEqual(refreshed.index(of: current), 1)
        XCTAssertEqual(refreshed.neighbor(from: current, direction: .next, wraps: false)?.name, "03.png")
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LightViewTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
