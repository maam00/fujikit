import Foundation
import FujiKit

/// All connections and files in the demo belong to one synthetic camera.
struct Loopback {
    static let day = "2026-10-09"
    static let options = ImportOptions(since: day, thumbnails: false)
    let server: FakeFujiWifiCamera
    let folder: URL
    let port: UInt16

    static func withCamera(
        behavior: FakeFujiWifiCamera.Behavior,
        run: @Sendable (Loopback) async throws -> Void
    ) async throws {
        let frames = FakeFujiWifiCamera.sampleCard(
            day: day, todayCount: 1, olderCount: 0, jpegBytes: 2_500_000
        )
        let server = FakeFujiWifiCamera(frames: frames, behavior: behavior)
        defer { server.stop() }
        let port = try await server.start()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        try await run(Loopback(server: server, folder: folder, port: port))
    }

    func camera(retry: Bool = true) -> FujiWifiCamera {
        let transport = FujiPTPIPTransport.Config(
            host: "127.0.0.1", port: port, clientName: "Starter",
            initAttempts: 1, settle: .zero, localIP: "127.0.0.1"
        )
        return FujiWifiCamera(config: .init(transport: transport, reconnectPauses: retry ? [.zero] : []))
    }
}
