import AVFoundation
import ImageIO
import XCTest
@testable import LightViewCore

final class MotionPhotoTests: XCTestCase {
    private let identifier = "1C00B50F-5084-42D8-A188-BABF01234567"
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures")

    private func photoURL(_ name: String = "test.jpg") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent(name)
    }

    private func applePhoto(_ url: URL, id: String) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(
            fixtures.appendingPathComponent("Static/alpha.png") as CFURL, nil
        ))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let type = url.pathExtension == "heic" ? "public.heic" : "public.jpeg"
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyMakerAppleDictionary: ["17": id]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    func testApplePairRequiresSameIdentifierAndPreservesOriginalMovie() throws {
        for name in ["test.jpg", "test.heic"] {
            let url = try photoURL(name)
            try applePhoto(url, id: identifier)
            XCTAssertNil(MotionPhoto.discover(url))
            let movie = url.deletingPathExtension().appendingPathExtension("MOV")
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent("Motion/paired.mov"), to: movie)
            XCTAssertEqual(MotionPhoto.discover(url)?.url, movie)
            XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
            try applePhoto(url, id: UUID().uuidString)
            XCTAssertNil(MotionPhoto.discover(url))
        }
    }

    func testUnrelatedSameNameMovieDoesNotTurnAStillIntoALivePhoto() throws {
        let url = try photoURL()
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("Static/oriented-6.jpg"), to: url)
        let movie = url.deletingPathExtension().appendingPathExtension("mov")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("Motion/paired.mov"), to: movie)
        XCTAssertNil(MotionPhoto.discover(url))
    }

    private func embeddedPhoto() throws -> URL {
        let url = try photoURL()
        var data = try Data(contentsOf: fixtures.appendingPathComponent("Static/oriented-6.jpg"))
        data.append(Data(repeating: 0, count: 24))
        data.append(try Data(contentsOf: fixtures.appendingPathComponent("Motion/embedded.mp4")))
        data.append(Data("LIVE_3919".utf8))
        try data.write(to: url)
        return url
    }

    func testHuaweiExtractsOnlyVideoAndCleansUpTemporaryFile() throws {
        let url = try embeddedPhoto()
        let original = try Data(contentsOf: url)
        var clip = MotionPhoto.discover(url)
        let video = try XCTUnwrap(clip?.url)
        XCTAssertEqual(try Data(contentsOf: video), try Data(contentsOf: fixtures.appendingPathComponent("Motion/embedded.mp4")))
        clip = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: video.path))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testHEICSkipsOuterContainerAndRequiresLiveTrailer() throws {
        let url = try photoURL("photo.heic")
        var bytes = try Data(contentsOf: fixtures.appendingPathComponent("Static/exif.heic"))
        let movie = try Data(contentsOf: fixtures.appendingPathComponent("Motion/embedded.mp4"))
        bytes.append(movie)
        try bytes.write(to: url)
        XCTAssertNil(MotionPhoto.discover(url))
        bytes.append(Data("LIVE_3919".utf8))
        try bytes.write(to: url)
        let clip = try XCTUnwrap(MotionPhoto.discover(url))
        XCTAssertEqual(try Data(contentsOf: clip.url), movie)
    }

    func testStaticAndMalformedFilesStayStatic() throws {
        XCTAssertNil(MotionPhoto.discover(fixtures.appendingPathComponent("Static/oriented-6.jpg")))
        XCTAssertNil(MotionPhoto.discover(fixtures.appendingPathComponent("Static/exif.heic")))
        let movie = try Data(contentsOf: fixtures.appendingPathComponent("Motion/embedded.mp4"))
        XCTAssertNil(MotionPhoto.videoRange(in: movie.dropLast()))
        XCTAssertNil(MotionPhoto.videoRange(in: Data([255,255,255,255]) + movie.dropFirst(4)))
        XCTAssertNil(MotionPhoto.videoRange(in: Data("ftyp".utf8)))
        let url = try photoURL()
        var bytes = try Data(contentsOf: fixtures.appendingPathComponent("Static/oriented-6.jpg"))
        bytes.append(movie.prefix(16))
        for box in ["moov", "mdat"] {
            bytes.append(contentsOf: [0, 0, 0, 9])
            bytes.append(Data(box.utf8))
            bytes.append(0)
        }
        try bytes.write(to: url)
        XCTAssertNil(MotionPhoto.discover(url))
    }

    @MainActor
    func testSwitchStopsAndControlsSubsequentMotionPhotos() async throws {
        let playback = MotionPlayback()
        playback.isWindowActive = true
        var starts = 0
        playback.onPlaybackStart = { _ in starts += 1 }
        func selectNext() async throws {
            playback.select(try embeddedPhoto())
            for _ in 0..<100 where !playback.isAvailable {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertTrue(playback.isAvailable)
        }

        try await selectNext()
        XCTAssertEqual(starts, 1)
        let layer = try XCTUnwrap(playback.videoLayer)
        playback.isEnabled = false
        XCTAssertNil(layer.player)
        XCTAssertNil(playback.videoLayer)

        try await selectNext()
        playback.beginPress()
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(starts, 1)
        XCTAssertNil(playback.videoLayer)

        playback.isEnabled = true
        XCTAssertEqual(starts, 2)
        try await selectNext()
        XCTAssertEqual(starts, 3)
        playback.isWindowActive = false
        XCTAssertNil(playback.videoLayer)
        playback.isWindowActive = true
        XCTAssertEqual(starts, 3)
        playback.select(nil)
    }

    @MainActor
    func testSwitchCancelsPendingPressAndPreventsBackgroundPlayback() async throws {
        let playback = MotionPlayback()
        playback.select(try embeddedPhoto())
        for _ in 0..<100 where !playback.isAvailable {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(playback.isAvailable)
        XCTAssertNil(playback.videoLayer)
        playback.isWindowActive = true
        XCTAssertNotNil(playback.videoLayer)
        playback.beginPress()
        playback.isEnabled = false
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(playback.videoLayer)
    }

    @MainActor
    func testPlaybackEndsAndRestoresStill() async throws {
        let playback = MotionPlayback()
        playback.select(try embeddedPhoto())
        for _ in 0..<100 where !playback.isAvailable {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        var started = false
        playback.onPlaybackStart = { _ in started = true }
        playback.beginPress()
        for _ in 0..<140 {
            if started && playback.videoLayer == nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(started)
        XCTAssertNil(playback.videoLayer)
    }

    @MainActor
    func testReleaseAndNavigationCancelPlayback() async throws {
        let url = try embeddedPhoto()
        let playback = MotionPlayback()
        playback.select(url)
        for _ in 0..<100 where !playback.isAvailable {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(playback.isAvailable)
        playback.beginPress()
        playback.stop()
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(playback.videoLayer)
        playback.beginPress()
        for _ in 0..<100 where playback.videoLayer?.isReadyForDisplay != true {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let layer = try XCTUnwrap(playback.videoLayer)
        XCTAssertTrue(layer.isReadyForDisplay)
        playback.stop()
        XCTAssertNil(layer.player)
        XCTAssertNil(playback.videoLayer)
        playback.beginPress()
        playback.select(nil)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(playback.videoLayer)
        XCTAssertFalse(playback.isAvailable)
    }
}
