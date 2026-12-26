import CoreGraphics
import Foundation
import FujiKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Darkroom

@Suite("Trip selection")
struct CuratorTests {
    private func fixture(red: CGFloat, time: String? = nil, png: Bool = false) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: red, green: 0.25, blue: 1-red, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        ctx.setFillColor(gray: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 45, y: 65, width: 100, height: 80))
        let data = NSMutableData()
        let type: UTType = png ? .png : .jpeg
        let writer = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = time.map { [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: $0]] } ?? [:]
        CGImageDestinationAddImage(writer, try #require(ctx.makeImage()), properties as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
        return data as Data
    }

    @Test func captureTimesAndDuplicates() async throws {
        let dir = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Timeline")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("last.jpg")
        let b = dir.appendingPathComponent("first.jpg")
        let c = dir.appendingPathComponent("copy.jpg")
        let d = dir.appendingPathComponent("bad.png")
        let early = try fixture(red: 0.05, time: "2025:01:01 10:00:00")
        try early.write(to: b)
        try early.write(to: c)
        try fixture(red: 0.92, time: "2025:01:01 12:00:00").write(to: a)
        try Data([0]).write(to: d)
        let picks = try await Curator.select([a,b,d,c], limit: 7) { _ in }
        #expect(picks == [b, a])
        #expect(try Data(contentsOf: b) == early)
        #expect(try Curator.best([d, b, c]) == b)
        let one = try await Curator.select([b, a], limit: 1) { _ in }
        #expect(one == [try Curator.best([b, a])])
    }

    @Test func burstStaysTogetherAndLaterMomentSurvives() async throws {
        let dir = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Burst")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("one.jpg")
        let b = dir.appendingPathComponent("two.jpg")
        let c = dir.appendingPathComponent("three.jpg")
        try fixture(red: 0.40, time: "2025:01:01 08:00:00").write(to: a)
        try fixture(red: 0.46, time: "2025:01:01 08:00:01").write(to: b)
        try fixture(red: 0.92, time: "2025:01:01 13:00:00").write(to: c)
        let picks = try await Curator.select([a, b, c], limit: 3) { _ in }
        #expect(picks == [a, c] || picks == [b, c])
    }

    @Test func rafPreviewAndPNG() async throws {
        let dir = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Previews")
        defer { try? FileManager.default.removeItem(at: dir) }
        let raf = dir.appendingPathComponent("camera.RAF")
        let png = dir.appendingPathComponent("render.PNG")
        let jpeg = try fixture(red: 0.0)
        var data = FakeRawConvCamera.tinyRAF(size: 128)
        data[0x57] = 128
        var count = UInt32(jpeg.count).bigEndian
        withUnsafeBytes(of: &count) { data.replaceSubrange(0x58..<0x5c, with: $0) }
        data.append(jpeg)
        try data.write(to: raf)
        try fixture(red: 1.0, png: true).write(to: png)
        #expect(try Curator.thumbnail(raf, pixels: 160).width == 160)
        let picks = try await Curator.select([png, raf], limit: 2) { _ in }
        #expect(picks == [png, raf])
        data[0x58] = 255
        try data.write(to: raf)
        #expect(throws: Failure.self) { try Curator.best([raf]) }
        await #expect(throws: Failure.self) { try await Curator.select([raf], limit: 2) { _ in } }
    }

    @Test func cancellation() async {
        let task = Task {
            try await Curator.select([URL(fileURLWithPath: "/")], limit: 2) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
