// FIFO-serialized wrapper around one `PTPTransport` session so multiple FujiKit clients (for example `CameraLink` and
// `FujiRawConverter`) can share a single USB RAW CONV./BACKUP RESTORE session without opening duplicate sessions or
// tearing down each other's link on disconnect.
import Foundation

public actor SharedPTPTransport: PTPTransport {
    private let base: any PTPTransport
    private let ownsBaseClose: Bool
    public private(set) var isOpen: Bool
    private var wireBusy = false
    private var wireWaiters: [(id: UUID, cont: CheckedContinuation<Void, any Error>)] = []

    /// - Parameters:
    ///   - base: The underlying `PTPTransport` (e.g., `ImageCaptureTransport`).
    ///   - alreadyOpen: Set `true` if `base.open(timeout:)` was already completed before wrapping.
    ///   - ownsBaseClose: When `true` (default), `closeSession()` closes `base`. Set `false` if the caller manages
    ///     `base.close()` itself.
    public init(wrapping base: any PTPTransport, alreadyOpen: Bool = false, ownsBaseClose: Bool = true) {
        self.base = base
        self.isOpen = alreadyOpen
        self.ownsBaseClose = ownsBaseClose
    }

    /// Idempotent open: opens `base` once and reuses the open session for subsequent clients.
    public func open(timeout: Duration) async throws {
        try await acquireWire()
        defer { releaseWire() }
        try Task.checkCancellation()
        guard !isOpen else { return }
        try await base.open(timeout: timeout)
        isOpen = true
    }

    /// Safe no-op for individual client `disconnect()` calls (`CameraLink.disconnect()`, `FujiRawConverter.disconnect()`).
    /// Call `closeSession()` explicitly when tearing down the shared USB session.
    public func close() async {}

    /// Explicitly tear down the shared session, fail any queued waiters, and close `base` if `ownsBaseClose` is true.
    public func closeSession() async {
        isOpen = false
        failAllWaiters(CameraError.disconnected("shared PTP session closed"))
        if ownsBaseClose {
            await base.close()
        }
    }

    public func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        try await acquireWire()
        defer { releaseWire() }
        try Task.checkCancellation()
        guard isOpen else { throw CameraError.disconnected("shared PTP session is not open") }
        do {
            return try await base.transact(operation, params: params, dataOut: dataOut, timeout: timeout)
        } catch let error as CameraError {
            if case .disconnected = error { isOpen = false }
            throw error
        }
    }

    private func acquireWire() async throws {
        try Task.checkCancellation()
        if !wireBusy {
            wireBusy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                wireWaiters.append((id, cont))
            }
        } onCancel: {
            Task { await self.cancelWireWaiter(id) }
        }
    }

    private func cancelWireWaiter(_ id: UUID) {
        if let idx = wireWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = wireWaiters.remove(at: idx)
            waiter.cont.resume(throwing: CancellationError())
        }
    }

    private func releaseWire() {
        while !wireWaiters.isEmpty {
            let next = wireWaiters.removeFirst()
            next.cont.resume()
            return
        }
        wireBusy = false
    }

    private func failAllWaiters(_ error: any Error) {
        let pending = wireWaiters
        wireWaiters.removeAll()
        for waiter in pending {
            waiter.cont.resume(throwing: error)
        }
    }
}
