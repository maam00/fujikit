import CoreGraphics
import CryptoKit
import Foundation
import FujiKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Darkroom

/// Exercise the production copy, selection, render and export pipeline with local card
/// files and a simulated converter. Four distinct colors expose repeated or swapped looks.
@Test func cardToVerifiedPicksAndThreeMagazines() async throws {
    func jpeg(_ red: Int) throws -> Data {
        guard let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure("Unable to create the synthetic photo.")
        }
        let value = CGFloat(red) / 255
        ctx.setFillColor(red: value, green: 0.35, blue: 1 - value, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        let buffer = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(ctx.makeImage()), nil)
        try #require(CGImageDestinationFinalize(writer))
        return buffer as Data
    }

    let fm = FileManager.default
    let root = try Session.newFolder(in: fm.temporaryDirectory, prefix: "CardToMagazine")
    defer { try? fm.removeItem(at: root) }
    let card = try Session.newFolder(in: root, prefix: "DCIM")
    let output = try Session.newFolder(in: root, prefix: "Trip")
    let imports = output.appendingPathComponent("Imports", isDirectory: true)
    try fm.createDirectory(at: imports, withIntermediateDirectories: false)
    var originals = [String: Data]()
    // First photo is from an earlier day. The latest two are visually distinct.
    for (index, color) in [128, 0, 255].enumerated() {
        let preview = try jpeg(color)
        var raf = FakeRawConvCamera.tinyRAF(size: 128)
        raf[0x57] = 128
        var length = UInt32(preview.count).bigEndian
        withUnsafeBytes(of: &length) { raf.replaceSubrange(0x58..<0x5c, with: $0) }
        raf.append(preview)
        let name = "DSCF000\(index).RAF"
        originals[name] = raf
        let file = card.appendingPathComponent(name)
        try raf.write(to: file)
        let date = try #require(Calendar.current.date(from: DateComponents(year: 2025, month: 6, day: index == 0 ? 9 : 10, hour: 9 + index)))
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
    let copied = try await Card.copy(from: FolderSource(root: card), raw: true, into: imports) { _ in }
    #expect(copied.map(\.lastPathComponent) == ["DSCF0002.RAF", "DSCF0001.RAF"])
    let markers = [24, 90, 160, 230]
    let renders = try markers.map(jpeg)
    var config = FakeRawConvCamera.Config()
    config.pollsUntilReady = 0
    config.listUploadedRAF = true
    let camera = FakeRawConvCamera(config: config)
    let looks = Array(Session.defaults.prefix(2))
    let result = try await Trip.run(source: imports, raw: true, looks: looks, limit: 2, title: "Rehearsal",
                                    into: output, rehearsal: camera) { _ in
        let index = await camera.startValues.count
        if index < renders.count { await camera.configure { $0.renderBytes = renders[index] } }
    }
    let uploads = await camera.commands.filter { $0.op == FujiRawConverter.Op.sendObject2 }.compactMap(\.dataOut)
    let inputs = try copied.map { try Data(contentsOf: $0) }
    #expect(uploads.count == 2 && Set(uploads) == Set(inputs))
    #expect(await camera.closed)
    #expect(await camera.deletedHandles.count == 4)
    #expect(await !camera.deletedHandles.contains(1)) // Uploaded RAF remains untouched.
    for (name, data) in originals { #expect(try Data(contentsOf: card.appendingPathComponent(name)) == data) }
    for url in copied { #expect(try Data(contentsOf: url) == originals[url.lastPathComponent]) }
    let folders = try fm.contentsOfDirectory(at: output.appendingPathComponent("Renders"), includingPropertiesForKeys: nil)
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    try #require(folders.count == 2 && uploads.count == 2)
    for (i, folder) in folders.enumerated() {
        let receipt = try JSONDecoder().decode(RenderManifest.self, from: Data(contentsOf: folder.appendingPathComponent("renders.json")))
        #expect(receipt.rehearsal && receipt.aborted == nil)
        #expect(originals[receipt.source.raf] == uploads[i])
        try #require(receipt.variants.map(\.name) == looks.map(\.name))
        for (j, variant) in receipt.variants.enumerated() {
            let file = folder.appendingPathComponent(try #require(variant.file))
            #expect(try Data(contentsOf: file) == renders[i * 2 + j])
            #expect(try Trip.digest(file) == variant.sha256)
        }
    }

    struct Receipt: Decodable {
        struct Pick: Decodable { let source, file, sha256: String }
        let route: String
        let picks: [Pick]
    }
    let edit = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: output.appendingPathComponent("edit.json")))
    #expect(edit.route == "simulation")
    try #require(edit.picks.count == 2 && result.picks.count == 2)
    var mixed = [Int]()
    for (i, pick) in edit.picks.enumerated() {
        let file = output.appendingPathComponent("Picks").appendingPathComponent(pick.file)
        let data = try Data(contentsOf: file)
        #expect(try data == Data(contentsOf: output.appendingPathComponent(pick.source)))
        #expect(try data == Data(contentsOf: result.picks[i]))
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == pick.sha256)
        let index = try #require(renders.firstIndex(of: data))
        #expect(index / 2 == i)
        mixed.append(markers[index])
    }
    // Draw each actual PDF page and sample inside the photo, away from the title and margins.
    for (name, expected) in [("Look 01", [markers[0], markers[2]]), ("Look 02", [markers[1], markers[3]]), ("Edition", mixed)] {
        let folder = output.appendingPathComponent(name)
        let pdf = try #require(CGPDFDocument(folder.appendingPathComponent("Magazine.pdf") as CFURL))
        #expect(pdf.numberOfPages == 2)
        for (i, red) in expected.enumerated() {
            let page = try #require(pdf.page(at: i + 1))
            let box = page.getBoxRect(.mediaBox)
            let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.translateBy(x: -box.width * 0.70, y: -box.midY)
            ctx.drawPDFPage(page)
            let actual = Int(try #require(ctx.data).load(as: UInt8.self))
            #expect(abs(actual - red) < 20, "\(name) page \(i + 1) has the wrong render")
            for format in ["Stories", "Carousel"] {
                #expect(JPEGCheck.isComplete(folder.appendingPathComponent("\(format)/0\(i + 1).jpg")))
            }
        }
    }
}
