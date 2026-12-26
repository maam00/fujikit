import Foundation
import FujiKit
import CryptoKit
import ImageIO

struct Failure: LocalizedError, CustomStringConvertible {
    var description: String { message }
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Frame: Identifiable, Sendable {
    var id: URL { url }
    let url: URL
    let label: String
    let note: String
}

enum Session {
    static let defaults: [RenderVariant] = [
        .unchanged,
        .init(name: "silver", label: "Acros + R", settings:
            .init(filmSim: .acrosR, highlight: 0, shadow: 1.5, sharpness: 0, noiseReduction: -4, grain: .weakSmall)),
        .init(name: "chrome", label: "Soft Chrome", settings:
            .init(filmSim: .classicChrome, whiteBalance: .mode(.auto), wbShiftR: 1, wbShiftB: -2,
                  highlight: -1, shadow: -0.5, color: 2, sharpness: -1, noiseReduction: -4, grain: .weakSmall,
                  colorChrome: .strong, colorChromeFxBlue: .weak)),
        .init(name: "reala", label: "Reala Ace", settings:
            .init(filmSim: .realaAce, whiteBalance: .mode(.auto), wbShiftR: 1, wbShiftB: -1,
                  highlight: -1, shadow: 0.5, color: 2, sharpness: 0, noiseReduction: -4, grain: .weakSmall,
                  colorChrome: .weak))
    ]

    static func recipes(from url: URL) throws -> [RenderVariant] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: RecipeExchange.maximumBytes + 1) ?? Data()
        let doc = try RecipeExchange.decode(data, model: "X100VI")
        return try doc.document.recipes.enumerated().map { i, recipe in
            let settings = RenderSettings(recipe: recipe)
            try settings.validate()
            return RenderVariant(name: "look-\(i+1)", label: recipe.name, kind: "recipe", settings: settings)
        }
    }

    static func newFolder(in parent: URL, prefix: String) throws -> URL {
        let dir = parent.appendingPathComponent("\(prefix) \(UUID().uuidString.prefix(10))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func checkRAF(_ url: URL) throws {
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attrs.isRegularFile == true, let bytes = attrs.fileSize, (64...512 * 1024 * 1024).contains(bytes) else {
            throw Failure("Choose a local RAF file up to 512 MiB.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard url.pathExtension.lowercased() == "raf", let head = try file.read(upToCount: 64),
              RAFHeader.model(head)?.uppercased() == "X100VI" else {
            throw Failure("Choose a Fujifilm X100VI RAF. You can review JPEGs from any camera.")
        }
    }

    // A new folder for every run. Persist a partial manifest after each completed download.
    static func render(_ raf: URL, variants: [RenderVariant], into folder: URL, via transport: any PTPTransport,
                       progress: @Sendable (String) async -> Void) async throws -> [Frame] {
        try checkRAF(raf)
        guard !variants.isEmpty else { throw Failure("Select at least one look.") }
        for v in variants { try v.settings.validate() }
        let converter = FujiRawConverter(transport: transport)
        let simulation = transport is FakeRawConvCamera
        var manifest = RenderManifest(createdAt: Date.now.ISO8601Format(), renderedBy: simulation ? "Simulation" : "X100VI in-camera RAW conversion",
                                      rehearsal: simulation, dryRun: false,
                                      source: .init(name: raf.deletingPathExtension().lastPathComponent, raf: raf.lastPathComponent,
                                                    rafBytes: try raf.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, photo: nil))
        let receipt = folder.appendingPathComponent("renders.json")
        var frames = [Frame]()
        do {
            await progress("Connecting to X100VI…")
            let camera = try await converter.connect()
            guard camera.model.uppercased() == "X100VI", camera.usbMode == 6 else {
                throw Failure("Connect an X100VI in USB RAW CONV./BACKUP RESTORE mode.")
            }
            manifest.camera = camera
            await progress("Sending one RAF over USB…")
            let loaded = try await converter.loadRaf(url: raf)
            manifest.upload = loaded.steps
            for (i, v) in variants.enumerated() {
                try Task.checkCancellation()
                let title = v.label ?? v.name
                await progress("Rendering \(i + 1) of \(variants.count)  ·  \(title)")
                let url = folder.appendingPathComponent(String(format: "%02d", i + 1) + "-" + RenderVariant.slug(v.name) + ".jpg")
                let (result, patch) = try await converter.render(v.settings, start: .one, beforeCleanup: { bytes in
                    guard RenderedImageKind(sniffing: bytes) == .jpeg, JPEGSize.of(bytes) != nil else {
                        throw Failure("The camera did not return a JPEG for \(title). No cleanup requested.")
                    }
                    try bytes.write(to: url, options: .withoutOverwriting)
                    let file = try FileHandle(forWritingTo: url)
                    defer { try? file.close() }
                    try file.synchronize()
                    guard try Data(contentsOf: url, options: .mappedIfSafe) == bytes else {
                        throw Failure("Could not verify the saved image. No cleanup requested.")
                    }
                })
                guard let dimensions = JPEGSize.of(result.data) else { throw Failure("Invalid JPEG size.") }
                var rec = RenderManifest.Record(variant: v, pass: 1, thumbnail: false, startValue: 1)
                rec.file = url.lastPathComponent
                rec.changes = patch.changes
                rec.notes = patch.notes
                if !result.steps.contains(where: { $0.name == "delete" }) {
                    rec.notes.append("The camera did not confirm removal of the temporary JPEG.")
                }
                rec.width = dimensions.width
                rec.height = dimensions.height
                rec.imageKind = result.kind
                rec.totalMs = result.totalMs
                rec.steps = result.steps
                rec.bytes = result.data.count
                rec.sha256 = SHA256.hash(data: result.data).map { String(format: "%02x", $0) }.joined()
                manifest.variants.append(rec)
                manifest.timing = .from(upload: manifest.upload, records: manifest.variants)
                try manifest.jsonData().write(to: receipt, options: .atomic)
                frames.append(Frame(url: url, label: title, note: ([rec.summary] + rec.notes).joined(separator: "\n")))
            }
            await converter.disconnect()
            return frames
        } catch {
            manifest.aborted = String(describing: error)
            try? manifest.jsonData().write(to: receipt, options: .atomic)
            await converter.disconnect()
            throw error
        }
    }
}
