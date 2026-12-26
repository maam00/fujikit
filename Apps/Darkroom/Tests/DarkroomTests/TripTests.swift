import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
import FujiKit
@testable import Darkroom

@Suite("Trip edit handoffs")
struct TripTests {
    private func image(_ red: CGFloat) throws -> Data {
        let c = try #require(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(red: red, green: 0.35, blue: 1-red, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        let data = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(c.makeImage()), nil)
        try #require(CGImageDestinationFinalize(writer))
        return data as Data
    }

    @Test func twoRAFsToThreeEditions() async throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Trip")
        defer { try? FileManager.default.removeItem(at: root) }
        let card = try Session.newFolder(in: root, prefix: "Source")
        for i in 0...1 {
            let jpeg = try image(CGFloat(i))
            var data = FakeRawConvCamera.tinyRAF(size: 128)
            data[0x57] = 128
            var length = UInt32(jpeg.count).bigEndian
            withUnsafeBytes(of: &length) { data.replaceSubrange(0x58..<0x5c, with: $0) }
            data.append(jpeg)
            try data.write(to: card.appendingPathComponent("frame\(i).RAF"))
        }
        let out = try Session.newFolder(in: root, prefix: "Edit")
        var config = FakeRawConvCamera.Config()
        config.renderBytes = try image(0.25)
        config.pollsUntilReady = 0
        let link = FakeRawConvCamera(config: config)
        let edit = try await Trip.run(source: card, raw: true, looks: Array(Session.defaults.prefix(2)), limit: 3,
                                      title: "Mock", into: out, rehearsal: link) { _ in }
        #expect(edit.frames.count == 4)
        #expect(edit.picks.count == 2)
        let starts = await link.startValues
        #expect(starts.count == 4)
        let json = try String(contentsOf: out.appendingPathComponent("edit.json"), encoding: .utf8)
        #expect(json.contains("simulation"))
        #expect(json.contains("Renders"))
        for dir in ["Edition", "Look 01", "Look 02"] {
            let path = out.appendingPathComponent(dir)
            let pdf = CGPDFDocument(path.appendingPathComponent("Magazine.pdf") as CFURL)
            #expect(pdf?.numberOfPages == 2)
            for folder in ["Carousel", "Stories"] {
                let names = try FileManager.default.contentsOfDirectory(atPath: path.appendingPathComponent(folder).path)
                #expect(names.sorted() == ["01.jpg", "02.jpg"])
            }
        }
        #expect(throws: Failure.self) { try Trip.input(out, raw: false) }
    }

    @Test func alternativesRemainAvailableWithoutCopying() async throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Alternatives")
        defer { try? FileManager.default.removeItem(at: root) }
        let input = try Session.newFolder(in: root, prefix: "Input")
        let out = try Session.newFolder(in: root, prefix: "Output")
        try image(0.9).write(to: input.appendingPathComponent("one.jpg"))
        try image(0.1).write(to: input.appendingPathComponent("two.jpg"))
        let edit = try await Trip.run(source: input, raw: false, looks: [], limit: 1, title: "A day", into: out) { _ in }
        #expect(edit.title == "A day")
        #expect(edit.frames.count == 2)
        #expect(edit.picks.count == 1)
        #expect(edit.frames.first?.url == edit.picks.first)
        let original = try #require(edit.frames.last?.url)
        #expect(try Trip.input(input, raw: false).files.contains(original))
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Picks").path).count == 1)
    }

    @Test func sequenceIsAuthoritative() async throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "DialIn")
        defer { try? FileManager.default.removeItem(at: root) }
        let finished = try Session.newFolder(in: root, prefix: "Finished")
        let directory = finished.appendingPathComponent("Sequence")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let receipt = finished.appendingPathComponent("results.json")
        let a = directory.appendingPathComponent("b.jpg"), b = directory.appendingPathComponent("a.jpg")
        try image(0.8).write(to: a)
        try image(0.1).write(to: b)
        let h1 = try Trip.digest(a), h2 = try Trip.digest(b)
        func write(_ path: String) throws {
            let files = [["file":path, "sha256":h1],["file":"Sequence/a.jpg","sha256":h2]]
            let seq: [String: Any] = ["kind":"sequence","title":"Seaside","files":files]
            try JSONSerialization.data(withJSONObject: ["schema_version":"dialin.photo-results.v1","proposals":[seq]]).write(to: receipt)
        }
        try write("Sequence/../b.jpg")
        #expect(throws: Failure.self) { try Trip.input(finished, raw: false) }
        try write("Sequence/b.jpg")
        let out = root.appendingPathComponent("New edit")
        let args = ["--input", finished.path, "--out", out.path, "--count", "1"]
        let result = try await Launcher.edition(args)
        #expect(String(decoding: result, as: UTF8.self).contains("dialin.edition.v1"))
        #expect(try Trip.digest(out.appendingPathComponent("Picks/01.jpg")) == h1)
        #expect(try Trip.digest(out.appendingPathComponent("Picks/02.jpg")) == h2)
        let report = try String(contentsOf: out.appendingPathComponent("edit.json"), encoding: .utf8)
        #expect(report.contains("Seaside"))
        await #expect(throws: Failure.self) { try await Launcher.edition(args) }
        await #expect(throws: Failure.self) { try await Launcher.edition(["--input", finished.path, "--out", finished.appendingPathComponent("sub").path]) }
        try image(0.55).write(to: a)
        #expect(throws: Failure.self) { try Trip.input(finished, raw: false) }
    }

    @Test func plannerSettingsOnly() throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Planner")
        defer { try? FileManager.default.removeItem(at: root) }
        let look = Recipe(name: "Evening", filmSim: .classicChrome)
        let data = try JSONEncoder().encode(look)
        var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["slot"] = 1
        fields["on_camera"] = ["User text"]
        let plan: [String: Any] = ["kind": "dialin.plan/1", "plan": ["looks": [fields]]]
        let url = root.appendingPathComponent("plan.json")
        try JSONSerialization.data(withJSONObject: ["schema_version":"dialin.planner.v1", "plan":plan]).write(to: url)
        let variants = try Trip.palette(url)
        #expect(variants.count == 1)
        #expect(variants.first?.label == "Evening")
        #expect(variants.first?.settings.filmSim == .classicChrome)
    }
}
