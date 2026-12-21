import AVFoundation
import ImageIO

/// Owns only extracted clips. A paired MOV always belongs to the user.
final class MotionPhoto: Sendable {
    let url: URL
    private let temporary: Bool

    private init(url: URL, temporary: Bool) {
        self.url = url
        self.temporary = temporary
    }

    deinit {
        if temporary { try? FileManager.default.removeItem(at: url) }
    }

    /// Called on a background queue after the still is visible.
    static func discover(_ photo: URL) -> MotionPhoto? {
        guard photo.isFileURL, ["jpg", "jpeg", "heic", "heif"].contains(photo.pathExtension.lowercased()),
              let file = try? FileHandle(forReadingFrom: photo) else { return nil }
        defer { try? file.close() }
        do {
            let header = file.readData(ofLength: 64)
            let format = FileSignatureDetector.detect(header)
            guard format == .jpeg || format == .heif else { return nil }
            if let movie = pairedMovie(for: photo) {
                return MotionPhoto(url: movie, temporary: false)
            }

            let attributes = try FileManager.default.attributesOfItem(atPath: photo.path)
            guard let length = (attributes[.size] as? NSNumber)?.uint64Value, length > 64 else { return nil }

            try file.seek(toOffset: length - min(length, 512))
            let tail = file.readData(ofLength: 512)
            if format == .jpeg {
                guard tail.suffix(2) != Data([0xff, 0xd9]) else { return nil }
            } else {
                guard tail.range(of: Data("LIVE_".utf8)) != nil else { return nil }
            }

            // Bound the scan even for very large files. Skip the HEIF container's own ftyp.
            let count = min(length - 2, 64 * 1024 * 1024)
            try file.seek(toOffset: length - count)
            let bytes = file.readData(ofLength: Int(count))
            guard let range = videoRange(in: bytes) else { return nil }
            if format == .jpeg, count == length - 2,
               bytes[..<range.lowerBound].range(of: Data([0xff, 0xd9]), options: .backwards) == nil {
                return nil
            }
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
            try bytes[range].write(to: output, options: .withoutOverwriting)
            let clip = MotionPhoto(url: output, temporary: true)
            return playable(AVURLAsset(url: output)) ? clip : nil
        } catch {
            return nil
        }
    }

    private static func pairedMovie(for photo: URL) -> URL? {
        let candidates = ["MOV", "mov"].map { photo.deletingPathExtension().appendingPathExtension($0) }
        let movies = candidates.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        guard !movies.isEmpty, let source = CGImageSourceCreateWithURL(photo as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let maker = info[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              let stillID = maker["17"] as? String, !stillID.isEmpty else { return nil }
        return movies.first { movie in
            let asset = AVURLAsset(url: movie)
            let id = asset.metadata(forFormat: .quickTimeMetadata)
                .first { $0.identifier == .quickTimeMetadataContentIdentifier }?.stringValue
            return id?.caseInsensitiveCompare(stillID) == .orderedSame && playable(asset)
        }
    }

    private static func playable(_ asset: AVURLAsset) -> Bool {
        asset.isPlayable && !asset.tracks(withMediaType: .video).isEmpty
    }

    // Huawei files can have padding before the movie and a vendor trailer after it.
    // Walk complete top-level ISO BMFF boxes so neither is handed to the player.
    static func videoRange(in data: Data) -> Range<Int>? {
        let marker = Data("ftyp".utf8)
        var cursor = data.startIndex + 4
        var budget = 4096
        while cursor < data.endIndex, budget > 0,
              let match = data.range(of: marker, in: cursor..<data.endIndex) {
            cursor = match.upperBound
            let start = match.lowerBound - 4
            var offset = start
            var movie = false
            var media = false
            while data.endIndex - offset >= 8, budget > 0 {
                budget -= 1
                let size = data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
                guard size >= 8, size <= data.endIndex - offset else { break }
                let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
                if offset == start && size < 16 { break }
                if type == "moov" { movie = size > 8 }
                if type == "mdat" { media = size > 8 }
                offset += size
                if movie && media { return start..<offset }
            }
        }
        return nil
    }
}
