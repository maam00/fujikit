import CoreGraphics
import Foundation
import FujiKit
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A local first edit. Only scalar measurements and small fingerprints survive each decode.
/// The original files stay in place, including RAFs whose embedded camera JPEG we review.
enum Curator {
    private struct Sample {
        let url: URL
        let time: TimeInterval?
        let hash: UInt64
        let palette: [UInt8]
        let scene: VNFeaturePrintObservation?
        let quality: Double
        let usedVision: Bool

        /// Inspired by Dial In's burst hints. Stronger evidence is needed outside a burst.
        func distance(to other: Self) -> Double {
            let bits = (hash ^ other.hash).nonzeroBitCount
            var total = 0
            for i in palette.indices { total += abs(Int(palette[i]) - Int(other.palette[i])) }
            let color = Double(total) / Double(palette.count)
            let seconds: Double
            if let a = time, let b = other.time { seconds = abs(a-b) } else { seconds = .infinity }
            if (bits <= 4 && color <= 7) ||
                (seconds <= 2 && bits <= 12 && color <= 20) ||
                (seconds <= 30 && bits <= 8 && color <= 12) { return 0 }
            let appearance = min(1, Double(bits) / 48 + color / 100)
            // Similar scenes compete even if zoom or composition changed. Semantic similarity
            // alone never eliminates a frame, especially two portraits of the same person.
            if let scene, let otherScene = other.scene {
                var distance: Float = 0
                if (try? scene.computeDistance(&distance, to: otherScene)) != nil, distance.isFinite {
                    return 0.4 * appearance + 0.6 * min(1, max(0, Double(distance)))
                }
            }
            return appearance
        }
    }

    static func select(_ urls: [URL], limit: Int, taste: Taste.Profile? = nil, progress: @Sendable (String) async -> Void) async throws -> [URL] {
        try Task.checkCancellation()
        guard limit > 0 else { throw Failure("Choose a positive number of photographs.") }
        var frames: [Sample] = []
        for (i, url) in urls.enumerated() {
            try Task.checkCancellation()
            await progress("Reviewing photo \(i + 1) of \(urls.count)…")
            try Task.checkCancellation()
            if let sample = autoreleasepool(invoking: { try? measure(url, compareScenes: true, taste: taste) }) {
                frames.append(sample)
            }
        }
        try Task.checkCancellation()
        guard !frames.isEmpty else { throw Failure("No readable JPEGs, PNGs or X100VI RAF previews were found.") }
        if frames.count < urls.count { await progress("Skipped \(urls.count - frames.count) unreadable photos.") }
        if frames.contains(where: { !$0.usedVision }) {
            await progress("Used local detail and exposure checks where Vision was unavailable.")
        }
        // A photo with no capture time keeps its supplied position. Never use file modification dates.
        let dated = frames.indices.compactMap { i in frames[i].time.map { (time: $0, index: i) } }
        let ordered = dated.sorted { ($0.time, $0.index) < ($1.time, $1.index) }.map { frames[$0.index] }
        for (position, frame) in zip(dated, ordered) { frames[position.index] = frame }
        await progress("Choosing distinct moments…")
        return try sequence(frames, limit: limit)
    }

    /// Compare looks on the same capture. No diversity bonus or preference for a particular recipe.
    static func best(_ urls: [URL], taste: Taste.Profile? = nil) throws -> URL {
        var winner: Sample?
        for url in urls {
            try Task.checkCancellation()
            guard let sample = autoreleasepool(invoking: { try? measure(url, compareScenes: false, taste: taste) }) else { continue }
            if sample.quality > (winner?.quality ?? -.infinity) { winner = sample }
        }
        try Task.checkCancellation()
        guard let winner else { throw Failure("None of the rendered looks could be read.") }
        return winner.url
    }

    private static func sequence(_ frames: [Sample], limit: Int) throws -> [URL] {
        // Group by pauses in the camera clock, adapting to both bursts and slow walks.
        let times = frames.compactMap(\.time)
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }.sorted()
        let threshold = gaps.isEmpty ? 180 : min(1800, max(180, 3 * gaps[gaps.count / 2]))
        var last: TimeInterval?, moment = 0
        let moments = frames.map { frame -> Int in
            if let t = frame.time {
                if let last, t - last > threshold { moment += 1 }
                last = t
            }
            return moment
        }

        // Greedy selection with diminishing returns for scenes and time spans already represented.
        // Update just the nearest chosen neighbour for each candidate, never a pairwise image matrix.
        var chosen = [Int](), covered = Set<Int>()
        var visual = Array(repeating: 1.0, count: frames.count)
        var temporal = visual
        let targetSpacing = max(1, Double(frames.count) / Double(limit))
        while chosen.count < min(limit, frames.count) {
            try Task.checkCancellation()
            var next: Int?, high = -Double.infinity
            for i in frames.indices where visual[i] > 0 {
                if i % 128 == 0 { try Task.checkCancellation() }
                if let j = chosen.last {
                    visual[i] = min(visual[i], frames[i].distance(to: frames[j]))
                    temporal[i] = min(temporal[i], Double(abs(i - j)) / targetSpacing)
                    if visual[i] == 0 { continue }
                }
                let novelty = covered.contains(moments[i]) ? 0.0 : 0.19
                let score = frames[i].quality + 0.23 * visual[i] + 0.13 * temporal[i] + novelty
                if score > high { high = score; next = i }
            }
            guard let next else { break }
            visual[next] = 0
            covered.insert(moments[next])
            chosen.append(next)
        }
        return chosen.sorted().map { frames[$0].url }
    }

    /// Read only the bounded JPEG range of a RAF, never demosaic or buffer the entire original.
    private static func source(_ url: URL) throws -> CGImageSource {
        let error = Failure("Could not read a local JPEG, PNG or X100VI RAF preview.")
        guard url.isFileURL else { throw error }
        let attrs = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard attrs.isRegularFile == true, let size = attrs.fileSize, size > 0, size <= 512 * 1024 * 1024 else { throw error }
        let source: CGImageSource?
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if url.pathExtension.lowercased() == "raf" {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let header = try file.read(upToCount: 92), header.count == 92,
                  RAFHeader.model(header)?.uppercased() == "X100VI" else { throw error }
            func value(_ start: Int) -> Int {
                header[start..<(start+4)].reduce(0) { $0 * 256 + Int($1) }
            }
            let start = value(0x54), length = value(0x58)
            guard start >= 92, (2...32 * 1024 * 1024).contains(length), start + length <= size else { throw error }
            try file.seek(toOffset: UInt64(start))
            guard let jpeg = try file.read(upToCount: length), jpeg.count == length, jpeg.starts(with: [255, 216]) else { throw error }
            source = CGImageSourceCreateWithData(jpeg as CFData, options)
        } else {
            source = CGImageSourceCreateWithURL(url as CFURL, options)
        }
        guard let source, let type = CGImageSourceGetType(source) as String?,
              type == UTType.jpeg.identifier || type == UTType.png.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              width <= 120_000_000 / height else { throw error }
        return source
    }

    static func thumbnail(_ url: URL, pixels: Int) throws -> CGImage {
        try thumbnail(source(url), pixels: pixels)
    }

    private static func thumbnail(_ source: CGImageSource, pixels: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard pixels > 0, let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw Failure("The photograph is incomplete or unreadable.")
        }
        return photo
    }

    private static func captureTime(_ source: CGImageSource) -> TimeInterval? {
        guard let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String ?? ""
        if !offset.isEmpty { formatter.dateFormat += "XXX" }
        guard let date = formatter.date(from: text + offset) else { return nil }
        let digits = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String ?? ""
        let fraction = Double("0." + digits.prefix(9).prefix(while: { $0.isNumber })) ?? 0
        return date.timeIntervalSinceReferenceDate + fraction
    }

    private static func measure(_ url: URL, compareScenes: Bool, taste: Taste.Profile?) throws -> Sample {
        let source = try source(url)
        let image = try thumbnail(source, pixels: 768)
        let hashGray = try raster(image, width: 9, height: 8, color: false)
        var hash: UInt64 = 0
        for i in hashGray.indices where i % 9 != 8 {
            hash = (hash << 1) | (hashGray[i] > hashGray[i + 1] ? 1 : 0)
        }
        let rgba = try raster(image, width: 4, height: 4, color: true)
        let palette = rgba.indices.compactMap { $0 % 4 == 3 ? nil : rgba[$0] }
        let baseline = try quality(of: image)
        let quality = baseline.score + (try taste?.adjustment(for: image) ?? 0)
        var scene: VNFeaturePrintObservation?
        if compareScenes && !Task.isCancelled {
            let descriptor = VNGenerateImageFeaturePrintRequest()
            descriptor.revision = VNGenerateImageFeaturePrintRequestRevision2
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([descriptor])
            scene = descriptor.results?.first
        }
        return Sample(url: url, time: captureTime(source), hash: hash, palette: palette, scene: scene,
                      quality: quality, usedVision: baseline.usedVision)
    }

    static func quality(of image: CGImage) throws -> (score: Double, usedVision: Bool) {
        // Cap the detail bonus so grain and busy textures don't systematically win.
        // Use only luminance for this check, giving monochrome and color equal treatment.
        let gray = try raster(image, width: 128, height: 128, color: false)
        var clipped = 0, gradient = 0
        for i in gray.indices {
            let p = Int(gray[i])
            if p < 4 || p > 251 { clipped += 1 }
            if i % 128 != 0 { gradient += abs(p - Int(gray[i-1])) }
            if i >= 128 { gradient += abs(p - Int(gray[i-128])) }
        }
        let detail = min(1, Double(gradient) / (20 * Double(gray.count)))
        let loss = Double(clipped) / Double(gray.count)
        let request = VNCalculateImageAestheticsScoresRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        let score = request.results?.first?.overallScore
        let quality: Double
        if let score, score.isFinite {
            quality = 0.5 + 0.5 * Double(score) + 0.05 * (detail - 0.5) - 0.14 * loss
        } else {
            quality = 0.35 + 0.30 * detail - 0.3 * loss
        }
        return (quality, score?.isFinite == true)
    }

    static func raster(_ image: CGImage, width: Int, height: Int, color: Bool) throws -> [UInt8] {
        let bytes = color ? 4 : 1
        guard let space = CGColorSpace(name: color ? CGColorSpace.sRGB : CGColorSpace.genericGrayGamma2_2),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * bytes, space: space,
                                      bitmapInfo: color ? CGImageAlphaInfo.noneSkipLast.rawValue : 0),
              let buffer = context.data else { throw Failure("Unable to allocate a photo preview.") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Array(UnsafeRawBufferPointer(start: buffer, count: width * height * bytes))
    }
}
