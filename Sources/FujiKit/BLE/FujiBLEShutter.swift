import Foundation

/// Experimental, opt-in remote shutter. Use one instance per connected, registered GATT session.
/// ReadOnlyGATT deliberately refuses these writes. Call release() before disconnecting the link.
/// Packet values follow the Fujifilm shutter/focus table in the public protocol notes at
/// https://github.com/gkoh/furble/wiki/Protocol-Documentation#shutterfocus-control
public actor FujiBLEShutter {
    private let client: any GATTClient
    private var occupied = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var needsRelease = false

    public init(_ client: any GATTClient) { self.client = client }

    /// Hold focus until release() or trigger(). A failed or cancelled press releases immediately.
    public func halfPress() async throws { try await press(3, hold: true) }

    /// Hold focus for a bounded interval. Prefer this form if the caller may be cancelled
    /// while holding focus. Release is part of the same FIFO operation, including on cancellation.
    public func halfPress(for duration: Duration) async throws {
        try await press(3, hold: false, duration: duration)
    }

    /// Momentarily press the shutter, releasing before the next queued command can start.
    public func trigger() async throws { try await press(2, hold: false) }

    /// Select movie mode on the camera first. On bodies where the shutter starts/stops recording
    /// this toggles recording. In still mode it takes a photo. No separate movie control is written.
    public func toggleMovie() async throws { try await trigger() }

    /// Even a cancelled caller can release a held button. Await this before closing the connection.
    public func release() async throws {
        await acquire()
        defer { advance() }
        try await reset()
    }

    private func press(_ action: UInt8, hold: Bool, duration: Duration = .zero) async throws {
        await acquire()
        defer { advance() }
        try Task.checkCancellation()
        do {
            // A failed acknowledgement doesn't tell us whether the camera received the command.
            needsRelease = true
            try await client.write(FujiBLE.shutter, Data([1, 0]))
            try Task.checkCancellation()
            try await client.write(FujiBLE.shutter, Data([action, 0]))
            try Task.checkCancellation()
            if duration > .zero { try await Task.sleep(for: duration) }
            if !hold { try await reset() }
            try Task.checkCancellation()
        } catch {
            if needsRelease { try await reset() }
            throw error
        }
    }

    // A reentrant actor alone would let the next press run between the two GATT writes.
    private func acquire() async {
        if !occupied { occupied = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func advance() {
        if waiting.isEmpty { occupied = false }
        else { waiting.removeFirst().resume() }
    }

    private func reset() async throws {
        // The GATT implementation may check cancellation itself. Give cleanup its own task
        // but keep the queue occupied until the write has actually completed.
        try await Task { [client] in
            try await client.write(FujiBLE.shutter, Data([0, 0]))
        }.value
        needsRelease = false
    }

    deinit {
        if needsRelease {
            Task { [client] in try? await client.write(FujiBLE.shutter, Data([0, 0])) }
        }
    }
}
