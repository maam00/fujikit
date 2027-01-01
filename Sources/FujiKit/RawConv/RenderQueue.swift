import Foundation

public enum RenderQueueError: Error, LocalizedError, Sendable, Equatable {
    case superseded, nestedRequest

    public var errorDescription: String? {
        switch self {
        case .superseded: "A newer request replaced this render before it started."
        case .nestedRequest: "Finish the current operation before requesting another turn on this render queue."
        }
    }
}

/// Schedule complete camera operations on one connection. Submit all work for that
/// connection to the same queue and await each camera command inside the operation.
/// The caller owns the connection. Scheduling never opens, retries or closes it.
public actor RenderQueue {
    public enum Kind: Sendable, Equatable {
        /// User actions such as disconnect. Always first, in arrival order.
        case control
        /// Only the latest waiting preview and the latest waiting sample are kept.
        case preview, sample
        /// Keep every export in arrival order, even as new previews arrive.
        case export
    }

    private struct Waiter {
        let token: UUID
        let kind: Kind
        let turn: CheckedContinuation<Void, any Error>
    }

    @TaskLocal private static var owners: [UUID] = []
    private var active: UUID?
    private var pending: [Waiter] = []
    private var interactiveTurns = 0

    public init() {}

    /// Waiting operations, excluding the current owner.
    public var queuedCount: Int { pending.count }

    /// A replacement throws RenderQueueError.superseded in the displaced caller.
    /// Cancellation before starting throws CancellationError without running the body.
    /// Once started, the body runs to completion and returns its own result or error
    /// even if the caller cancels. This protects uploads, saves and camera cleanup.
    public func run<T: Sendable>(
        _ kind: Kind, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if let active, Self.owners.contains(active) { throw RenderQueueError.nestedRequest }
        let token = UUID()
        try await acquire(token, kind)
        defer { release() }
        // A cancellation can race the handoff from the previous owner.
        try Task.checkCancellation()
        switch kind {
        case .control: break
        case .preview, .sample:
            if pending.contains(where: { $0.kind == .export }) { interactiveTurns += 1 }
        case .export: interactiveTurns = 0
        }

        // Inherit priority and task locals, but keep cancellation of a UI task
        // from interrupting an active transaction and retiring the USB session.
        return try await Self.$owners.withValue(Self.owners + [token]) {
            try await Task { try await operation() }.value
        }
    }

    /// Keep the upload, render and save inside this turn. The converter expires on return.
    public func withRAW<T: Sendable>(
        _ kind: Kind, on session: SharedCameraSession,
        _ operation: @escaping @Sendable (FujiRawConverter, FujiRawConverter.CameraInfo) async throws -> T
    ) async throws -> T {
        try await run(kind) { try await session.withRAW(operation) }
    }

    private func acquire(_ token: UUID, _ kind: Kind) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    turn.resume(throwing: CancellationError())
                    return
                }
                guard active != nil else {
                    active = token
                    turn.resume()
                    return
                }
                if kind == .preview || kind == .sample, let i = pending.firstIndex(where: { $0.kind == kind }) {
                    pending.remove(at: i).turn.resume(throwing: RenderQueueError.superseded)
                }
                pending.append(Waiter(token: token, kind: kind, turn: turn))
            }
        } onCancel: {
            Task { await self.cancel(token) }
        }
    }

    private func cancel(_ token: UUID) {
        guard let i = pending.firstIndex(where: { $0.token == token }) else { return }
        let waiter = pending.remove(at: i)
        if waiter.kind == .export && !pending.contains(where: { $0.kind == .export }) { interactiveTurns = 0 }
        waiter.turn.resume(throwing: CancellationError())
    }

    private func release() {
        guard !pending.isEmpty else {
            active = nil
            interactiveTurns = 0
            return
        }
        // Controls always go first. Give a waiting export a turn after at most
        // two interactive renders, even if the user keeps dragging a slider.
        let priority: [Kind] = interactiveTurns >= 2
            ? [.control, .export, .preview, .sample]
            : [.control, .preview, .sample, .export]
        for kind in priority {
            if let i = pending.firstIndex(where: { $0.kind == kind }) {
                let next = pending.remove(at: i)
                active = next.token
                next.turn.resume()
                return
            }
        }
    }
}
