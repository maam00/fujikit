import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import FujiKit
import Testing
@testable import Darkroom

private func scratch() throws -> URL {
    try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "DarkroomTest")
}

private func syntheticJPEG(_ red: CGFloat = 0.9) throws -> Data {
    let buffer = NSMutableData()
    let ctx = try #require(CGContext(data: nil, width: 90, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.setFillColor(red: red, green: 0.6, blue: 0.1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 90, height: 60))
    let dest = try #require(CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Synthetic only"]] as CFDictionary)
    try #require(CGImageDestinationFinalize(dest))
    return buffer as Data
}

@Test func layoutsProtectOriginalsAndKeepSequence() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Original.jpg")
    let jpeg = try syntheticJPEG()
    try jpeg.write(to: file)
    let second = folder.appendingPathComponent("Second.jpg")
    try syntheticJPEG(0.1).write(to: second)
    for style in PrintStyle.allCases {
        let result = try style.export([file, second, file], parent: folder)
        if style == .spread {
            let pdf = try #require(CGPDFDocument(result.appendingPathComponent("Spreads.pdf") as CFURL))
            #expect(pdf.numberOfPages == 2)
            #expect(pdf.page(at: 1)?.getBoxRect(.mediaBox).size == style.size)
        } else {
            for name in ["01", "02", "03"] {
                let url = result.appendingPathComponent(name + ".jpg")
                let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
                let metadata = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
                #expect(metadata[kCGImagePropertyGPSDictionary as String] == nil)
                #expect(!String(describing: metadata).contains("Synthetic only"))
                let image = try PrintStyle.thumbnail(url, pixels: 64)
                let sample = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                sample.draw(image, in: CGRect(x: -32, y: -32, width: 64, height: 64))
                let value = try #require(sample.data).load(as: UInt8.self)
                #expect(name == "02" ? value < 80 : value > 160)
                let size = try #require(JPEGSize.of(Data(contentsOf: url)))
                #expect(size.width == Int(style.size.width) && size.height == Int(style.size.height))
            }
        }
    }
    #expect(try Data(contentsOf: file) == jpeg)
    #expect(throws: Failure.self) { _ = try PrintStyle.post.export([], parent: folder) }
    let box = CGRect(x: 0, y: 0, width: 1080, height: 1920)
    let photo = CGSize(width: 300, height: 200)
    #expect(PrintStyle.fill.imageRect(photo, in: box).contains(box))
    #expect(box.contains(PrintStyle.matte.imageRect(photo, in: box)))
}

@Test func singleUploadNamedVariants() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let raf = folder.appendingPathComponent("Mock.raf")
    try FakeRawConvCamera.tinyRAF().write(to: raf)
    var config = FakeRawConvCamera.Config()
    let bytes = try syntheticJPEG()
    config.renderBytes = bytes
    config.pollsUntilReady = 0
    let camera = FakeRawConvCamera(config: config)
    let output = try Session.newFolder(in: folder, prefix: "Output")
    let results = try await Session.render(raf, variants: Session.defaults, into: output,
                                           via: camera) { _ in }
    #expect(results.count == 4)
    #expect(await camera.commands.filter { $0.op == 0x900d }.count == 1)
    #expect(await camera.startValues == [1, 1, 1, 1])
    #expect(await camera.closed)
    let receipt = try JSONDecoder().decode(RenderManifest.self, from: Data(contentsOf: output.appendingPathComponent("renders.json")))
    #expect(receipt.rehearsal)
    #expect(receipt.variants.count == 4)
    #expect(receipt.source.raf == "Mock.raf")
    #expect(receipt.variants.allSatisfy { $0.bytes == bytes.count })
    for frame in results { #expect(try Data(contentsOf: frame.url) == bytes) }
}

@Test func wrongSourceOrCameraStopsBeforeUpload() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let raf = folder.appendingPathComponent("Input.RAF")
    try FakeRawConvCamera.tinyRAF(model: "X-T4").write(to: raf)
    #expect(throws: Failure.self) { try Session.checkRAF(raf) }
    try FakeRawConvCamera.tinyRAF().write(to: raf)
    var config = FakeRawConvCamera.Config()
    config.model = "X-T4"
    let camera = FakeRawConvCamera(config: config)
    await #expect(throws: Failure.self) {
        _ = try await Session.render(raf, variants: Session.defaults, into: folder,
                                     via: camera) { _ in }
    }
    #expect(await camera.uploadedRAF == nil)
    #expect(await camera.closed)
}

@Test func badImageDoesNotBecomeAPick() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let raf = folder.appendingPathComponent("Input.RAF")
    try FakeRawConvCamera.tinyRAF().write(to: raf)
    var config = FakeRawConvCamera.Config()
    config.renderBytes = Data([1,2,3])
    let camera = FakeRawConvCamera(config: config)
    await #expect(throws: (any Error).self) {
        _ = try await Session.render(raf, variants: Session.defaults, into: folder,
                                     via: camera) { _ in }
    }
    #expect(await camera.closed)
    let receipt = try JSONDecoder().decode(RenderManifest.self, from: Data(contentsOf: folder.appendingPathComponent("renders.json")))
    #expect(receipt.aborted != nil && receipt.variants.isEmpty)
}

@Test func importValidatesRealExchangeVectorsBeforeConnecting() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let triple = try Session.recipes(from: root.appendingPathComponent("examples/recipes/classic-chrome-day.json"))
    #expect(triple.count == 3)
    #expect(Set(triple.map(\.name)).count == 3)
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bad = folder.appendingPathComponent("empty.json")
    try Data("[]".utf8).write(to: bad)
    #expect(throws: (any Error).self) { _ = try Session.recipes(from: bad) }
}

@Test func existingOutputPreventsCleanup() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let raf = folder.appendingPathComponent("Mock.raf")
    try FakeRawConvCamera.tinyRAF().write(to: raf)
    let existing = folder.appendingPathComponent("01-unchanged.jpg")
    try Data([9, 8, 7]).write(to: existing)
    let camera = FakeRawConvCamera()
    await #expect(throws: (any Error).self) {
        _ = try await Session.render(raf, variants: [.unchanged], into: folder, via: camera) { _ in }
    }
    #expect(await camera.deletedHandles.isEmpty)
    #expect(try Data(contentsOf: existing) == Data([9, 8, 7]))
}
