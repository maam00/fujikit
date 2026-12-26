import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import Testing
@testable import Darkroom

@Suite("Photo editions")
struct EditionTests {
    private func fixture(_ number: Int, in folder: URL) throws -> URL {
        let w = number == 0 ? 180 : 120, h = number == 0 ? 120 : 180
        let file = folder.appendingPathComponent("PrivateOriginal-\(number).jpg")
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: number == 0 ? 1 : 0, green: number == 1 ? 1 : 0, blue: number == 2 ? 1 : 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let dest = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let meta: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "PrivateArtist"]
        ]
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), meta as CFDictionary)
        try #require(CGImageDestinationFinalize(dest))
        return file
    }

    @Test func preservesEveryEditInOrder() {
        for n in 1...20 {
            for ratio in [0.66, 1, 1.5] as [CGFloat] {
                let pages = Edition.sequence(Array(repeating: ratio, count: n))
                #expect(pages.flatMap { $0 } == Array(0..<n))
                #expect(pages.first?.count == 1 && pages.last?.count == 1)
                #expect(pages.allSatisfy { (1...2).contains($0.count) })
            }
        }
        #expect(Edition.sequence([1.5, 0.66, 0.66, 1.5]) == [0..<1, 1..<3, 3..<4])
    }

    @Test func rendersMagazineAndBothSocialFormatsPrivately() async throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "EditionTest")
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = try (0...2).map { try fixture($0, in: root) }
        let original = try Data(contentsOf: photos[0])
        #expect(original.range(of: Data("PrivateArtist".utf8)) != nil)
        let output = try Session.newFolder(in: root, prefix: "Print")
        try await Edition.export(photos, title: "Late Light", into: output) { _ in }
        let data = try Data(contentsOf: output.appendingPathComponent("Magazine.pdf"))
        let book = try #require(PDFDocument(data: data))
        #expect(book.pageCount == 3)
        #expect(book.page(at: 0)?.string?.contains("Late Light") == true)
        #expect(data.range(of: Data("PrivateOriginal".utf8)) == nil)
        #expect(data.range(of: Data("PrivateArtist".utf8)) == nil)
        for (name, height) in [("Stories", 1920), ("Carousel", 1350)] {
            for i in 0...2 {
                let file = output.appendingPathComponent(name).appendingPathComponent("0\(i+1).jpg")
                let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
                let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                #expect(props[kCGImagePropertyPixelWidth] as? Int == 1080)
                #expect(props[kCGImagePropertyPixelHeight] as? Int == height)
                #expect(props[kCGImagePropertyGPSDictionary] == nil)
                // ImageIO adds color space and pixel dimensions to newly encoded JPEGs.
                let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
                let generated: Set<CFString> = [kCGImagePropertyExifColorSpace, kCGImagePropertyExifPixelXDimension,
                                                kCGImagePropertyExifPixelYDimension]
                #expect(Set(exif.keys).isSubset(of: generated))
                #expect(try Data(contentsOf: file).range(of: Data("PrivateArtist".utf8)) == nil)
                #expect(try Data(contentsOf: file).range(of: Data("PrivateOriginal".utf8)) == nil)
                let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                let ctx = try #require(CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 40,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 10, height: 10))
                let pixels = try #require(ctx.data?.assumingMemoryBound(to: UInt8.self))
                #expect(pixels[55*4+i] > 200)
                #expect(pixels[55*4+(i+1)%3] < 60)
            }
        }
        await #expect(throws: Failure.self) {
            try await Edition.export(photos, title: "Replacement", into: output) { _ in }
        }
        #expect(try Data(contentsOf: photos[0]) == original)
        #expect(try Data(contentsOf: output.appendingPathComponent("Magazine.pdf")) == data)
    }

    @Test(arguments: [1, 19])
    func rendersShortAndLongEdits(count: Int) async throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "LengthTest")
        defer { try? FileManager.default.removeItem(at: root) }
        let originals = try (0...2).map { try fixture($0, in: root) }
        let photos = (0..<count).map { originals[$0 % 3] }
        let title = "Small Hours"
        try await Edition.export(photos, title: title, into: root) { _ in }
        let doc = try #require(PDFDocument(url: root.appendingPathComponent("Magazine.pdf")))
        let sequence = Edition.sequence((0..<count).map { $0 % 3 == 0 ? 1.5 : 0.66 })
        #expect(doc.pageCount == sequence.count)
        for name in ["Carousel", "Stories"] {
            let contents = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(name).path)
            #expect(contents.count == count)
        }
    }

    @Test func cancellationDiscardsOnlyStagedFiles() async throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "CancelEdition")
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = try fixture(0, in: root)
        let job = Task {
            try await Edition.export([photo], title: "Solo", into: root) { message in
                if message.contains("Preparing") { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [photo.lastPathComponent])
    }
}
