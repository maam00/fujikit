import Foundation
import FujiKit

/// Own one import after the network connection is ready. Use a fresh camera per run.
/// Callers must also check the returned summary for interruption and per-file failures.
enum WirelessImport {
    static func run(
        camera: FujiWifiCamera,
        into folder: URL,
        options: ImportOptions,
        events: @escaping @Sendable (ImportEvent) -> Void = { _ in }
    ) async throws -> ImportSummary {
        let library = ImportLibrary(root: folder)
        let summary: ImportSummary
        do {
            // Listing opens the gallery. The SDK owns retries and staging of partial files.
            summary = try await PhotoImporter.run(
                source: camera, library: library, options: options, events: events
            )
        } catch {
            await camera.close()
            throw error
        }
        await camera.close()
        try Task.checkCancellation()
        return summary
    }
}
