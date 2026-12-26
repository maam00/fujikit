import Foundation
import FujiKit

@main
enum Demo {
    static func main() async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        // The fake hangs up halfway through the second 1 MiB transfer window.
        behavior.dropAfterPartialBytes = 1 << 20
        try await Loopback.withCamera(behavior: behavior) { fixture in
            print("Loopback only. Importing one synthetic JPEG with a simulated disconnect.")
            let first = try await WirelessImport.run(
                camera: fixture.camera(), into: fixture.folder, options: Loopback.options
            )
            guard !first.interrupted, first.failures.isEmpty, first.saved.count == 1,
                  let entry = first.saved.first, let day = first.folders.first,
                  let original = fixture.server.frames.first,
                  try Data(contentsOf: day.appendingPathComponent(entry.file)) == original.data else {
                throw ImportError.incomplete("Could not verify the recovered file.")
            }
            let record = fixture.server.record
            let offsets = record.partials.map(\.offset)
            guard record.drops == 1, record.connections == 2,
                  offsets.starts(with: [0, 1 << 20, 1 << 20]) else {
                throw ImportError.invalid("Expected one reconnect and a retry of the interrupted window.")
            }
            print("Resumed at byte \(offsets[2]). Verified all \(entry.size) bytes.")

            // Reopen the library from disk. A complete import needs no second file transfer.
            let second = try await WirelessImport.run(
                camera: fixture.camera(), into: fixture.folder, options: Loopback.options
            )
            guard !second.interrupted, second.failures.isEmpty, second.saved.isEmpty,
                  second.plan.already == 1, fixture.server.record.partials == record.partials else {
                throw ImportError.invalid("Expected the saved file to be skipped.")
            }
            print("Reopened the library. Skipped 1 existing file with no new download.")
        }
    }
}
