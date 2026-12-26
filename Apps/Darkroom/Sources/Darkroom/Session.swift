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

    static func render(_ raf: URL, variants: [RenderVariant], into folder: URL, via transport: any PTPTransport,
                       progress: @Sendable (String) async -> Void) async throws -> [Frame] {
        let result = try await run([raf], variants: variants, into: folder, separateFolders: false,
                                   via: transport, progress: progress)
        return result[0]
    }

    /// One connection, one upload per input, one private directory and receipt per source.
    /// Numbering preserves input order even when two cards contain identically named photos.
    static func batch(_ rafs: [URL], variants: [RenderVariant], into folder: URL, via transport: any PTPTransport,
                      progress: @Sendable (String) async -> Void) async throws -> [[Frame]] {
        try await run(rafs, variants: variants, into: folder, separateFolders: true,
                      via: transport, progress: progress)
    }

    private static func run(_ rafs: [URL], variants: [RenderVariant], into folder: URL, separateFolders: Bool,
                            via transport: any PTPTransport,
                            progress: @Sendable (String) async -> Void) async throws -> [[Frame]] {
        guard !rafs.isEmpty else { throw Failure("Choose at least one X100VI RAF.") }
        guard !variants.isEmpty else { throw Failure("Select at least one look.") }
        for v in variants { try v.settings.validate() }
        for raf in rafs {
            try Task.checkCancellation()
            try checkRAF(raf)
        }
        let converter = FujiRawConverter(transport: transport)
        var results = [[Frame]]()
        var camera: FujiRawConverter.CameraInfo?
        do {
            for (index, raf) in rafs.enumerated() {
                try Task.checkCancellation()
                let prefix = String(format: "%04d", index + 1) + "-" + RenderVariant.slug(raf.deletingPathExtension().lastPathComponent)
                let output = separateFolders ? try newFolder(in: folder, prefix: prefix) : folder
                let position = separateFolders ? "Photo \(index + 1) of \(rafs.count)  ·  " : ""
                let frames = try await convert(raf, variants: variants, into: output, converter: converter,
                                               camera: &camera, simulation: transport is FakeRawConvCamera,
                                               position: position, progress: progress)
                results.append(frames)
            }
            await converter.disconnect()
            return results
        } catch {
            await converter.disconnect()
            throw error
        }
    }

    private static func convert(_ raf: URL, variants: [RenderVariant], into folder: URL, converter: FujiRawConverter,
                                camera: inout FujiRawConverter.CameraInfo?, simulation: Bool, position: String,
                                progress: @Sendable (String) async -> Void) async throws -> [Frame] {
        var manifest = RenderManifest(createdAt: Date.now.ISO8601Format(), renderedBy: simulation ? "Simulation" : "X100VI in-camera RAW conversion",
                                      rehearsal: simulation, dryRun: false,
                                      source: .init(name: raf.deletingPathExtension().lastPathComponent, raf: raf.lastPathComponent,
                                                    rafBytes: try raf.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, photo: nil))
        let receipt = folder.appendingPathComponent("renders.json")
        // Claim a new receipt before contacting the camera. Never replace a previous run.
        try manifest.jsonData().write(to: receipt, options: .withoutOverwriting)
        var frames = [Frame]()
        do {
            if camera == nil {
                await progress("Connecting to X100VI…")
                try Task.checkCancellation()
                let info = try await converter.connect()
                guard info.model.uppercased() == "X100VI", info.usbMode == 6 else {
                    throw Failure("Connect an X100VI in USB RAW CONV./BACKUP RESTORE mode.")
                }
                camera = info
            }
            manifest.camera = camera
            try Task.checkCancellation()
            await progress(position + "Sending \(raf.lastPathComponent) over USB…")
            try Task.checkCancellation()
            try checkRAF(raf)
            // Once a transfer starts, finish the protocol exchange before honoring cancellation.
            // loadRaf clears the cached profile and reads the new RAF's own D185.
            let loaded = try await Task { try await converter.loadRaf(url: raf) }.value
            manifest.upload = loaded.steps
            manifest.source.rafBytes = loaded.rafBytes
            for (i, v) in variants.enumerated() {
                try Task.checkCancellation()
                let title = v.label ?? v.name
                await progress(position + "Rendering \(i + 1) of \(variants.count)  ·  \(title)")
                try Task.checkCancellation()
                let url = folder.appendingPathComponent(String(format: "%02d", i + 1) + "-" + RenderVariant.slug(v.name) + ".jpg")
                // An unstructured task shields only this render, local verification and cleanup.
                // Always await it before disconnecting, including when the caller cancels.
                let (result, patch) = try await Task {
                    try await converter.render(v.settings, start: .one, beforeCleanup: { bytes in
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
                }.value
                guard let dimensions = JPEGSize.of(result.data) else { throw Failure("Invalid JPEG size.") }
                var rec = RenderManifest.Record(variant: v, pass: 1, thumbnail: false, startValue: 1)
                rec.file = url.lastPathComponent
                rec.changes = patch.changes
                rec.notes = patch.notes
                if !result.steps.contains(where: { $0.name == "delete" }) {
                    rec.error = "Temporary JPEG cleanup was not confirmed. The local copy is saved. Check the camera before continuing."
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
                if let error = rec.error { throw Failure(error) }
                frames.append(Frame(url: url, label: title, note: ([rec.summary] + rec.notes).joined(separator: "\n")))
            }
            try Task.checkCancellation()
            return frames
        } catch {
            manifest.aborted = error is CancellationError ? "Cancelled after the last safe step." : String(describing: error)
            try? manifest.jsonData().write(to: receipt, options: .atomic)
            throw error
        }
    }
}
