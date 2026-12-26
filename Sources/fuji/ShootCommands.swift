// Rehearsal-only adaptation of kostanye/fujikit d16c8a0, MIT.
#if os(macOS)
import Foundation
import FujiKit

@MainActor
enum ShootCLI {
    static let commands: Set<String> = ["shoot"]
    static let usage = """
        fuji shoot --rehearse [--dest DIR] [--json]
            Simulate one tethered frame. Physical shutter control is disabled.
            Save a synthetic RAF and JPEG in a new REHEARSAL subfolder.
            Without --dest the output goes under the system temporary folder.
            --json prints one receipt on success.
        fuji shoot --inspect [--json]
            Read tether capabilities over USB. No shutter release or settings changes.
        """

    private struct Receipt: Encodable {
        struct File: Encodable {
            let path: String
            let bytes: Int
        }
        let rehearsal = true
        let frames: Int
        let existingObjects: Int
        let files: [File]
    }

    static func run(_ argv: [String]) async throws {
        if argv == ["shoot", "--help"] || argv == ["shoot", "-h"] { print(usage); return }
        var dest: String?
        var json = false
        var rehearse = false
        var it = argv.makeIterator()
        guard it.next() == "shoot" else { throw CameraError.invalid(usage) }
        while let option = it.next() {
            switch option {
            case "--rehearse" where !rehearse: rehearse = true
            case "--json" where !json: json = true
            case "--dest" where dest == nil:
                guard let path = it.next(), !path.isEmpty, !path.hasPrefix("-") else {
                    throw CameraError.invalid("--dest requires a directory.\n\(usage)")
                }
                dest = path
            default: throw CameraError.invalid("Unsupported or repeated option.\n\(usage)")
            }
        }
        guard rehearse else { throw CameraError.invalid("Physical capture is disabled.\n\(usage)") }
        let folder = dest.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let camera = FakeTetherCamera()
        let frame = try await FujiTether.rehearse(into: folder, using: camera)
        let receipt = Receipt(
            frames: await camera.framesShot, existingObjects: frame.alreadyThere,
            files: frame.saved.map { .init(path: $0.url.path, bytes: $0.bytes) }
        )
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(receipt), as: UTF8.self))
        } else {
            print("REHEARSAL only. One simulated frame. No physical camera contacted.")
            for file in receipt.files { print("Verified \(file.bytes) bytes at \(file.path)") }
            print("The RAF is a synthetic test header. The JPEG contains synthetic pixels.")
        }
    }
}
#endif
