#if os(macOS)
import Foundation
import FujiKit

@MainActor
enum TetherInspection {
    static func run(_ args: [String]) async throws {
        guard args == ["shoot", "--inspect"] || args == ["shoot", "--inspect", "--json"]
                || args == ["shoot", "--json", "--inspect"] else {
            throw CameraError.invalid("Use fuji shoot --inspect [--json] by itself. No camera was opened.")
        }
        let report = try await TetherProbe.inspect(transport: ImageCaptureTransport())
        if args.contains("--json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
            return
        }
        print("\(report.model) \(report.firmware) · USB inspection only. \(report.summary)")
        print("Advertised by the camera")
        for (field, present) in [("InitiateCapture 100E", report.advertisesCapture),
                                 ("Control D207", report.advertisesControl),
                                 ("Release D208", report.advertisesRelease),
                                 ("Focus D209", report.advertisesFocusStatus)] {
            print("  \(field)  \(present ? "yes" : "unlisted")")
        }
        print("No control requested or shutter fired. This report cannot verify capture support.")
    }
}
#endif
