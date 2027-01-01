import Foundation

enum USBAccessStatus: Sendable {
    case allowed, denied, needsPrompt
}

struct USBDeviceIdentity {
    let location: Int32
    let serial: String?

    func matches(_ other: Self) -> Bool {
        let a = serial?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let b = other.serial?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !a.isEmpty && !b.isEmpty { return a == b }
        return location != 0 && location == other.location
    }
}

/// A new ImageCaptureCore object never inherits the previous object's session.
@MainActor
final class USBDeviceLifecycle<Device: AnyObject> {
    private var devices: [Device] = []
    private var pending: [UUID: (any Error) -> Void] = [:]
    private(set) var generation: UInt64 = 0
    // iOS suspends communication without closing the camera's session.
    var suspended = false
    var unexpectedDisconnect: (@Sendable () -> Void)?
    var selected: Device? { devices.first }
    var requestPending: Bool { !pending.isEmpty }

    func contains(_ device: Device) -> Bool {
        devices.contains { $0 === device }
    }

    /// File imports keep arrival order. PTP can follow a mode switch before
    /// the old removal arrives, but a different body must wait during a session.
    func add(_ device: Device, sessionActive: Bool = true,
             identity: ((Device) -> USBDeviceIdentity)? = nil,
             onReplacement: (Device) -> Void = { _ in }) -> Bool {
        guard !contains(device) else { return false }
        if let current = selected, let identity,
           !sessionActive || identity(device).matches(identity(current)) {
            // Retire the old object even if mode switching hid its identifiers.
            // It must never become a fallback selection before its late removal.
            onReplacement(current)
            devices[0] = device
            invalidate()
            return true
        }
        devices.append(device)
        return devices.count == 1
    }

    /// True only when the previous selection was lost. A second notification
    /// (device and browser delegates can both report removal) has no effect.
    func remove(_ device: Device, sessionOpen: Bool = false) -> Bool {
        guard let index = devices.firstIndex(where: { $0 === device }) else { return false }
        devices.remove(at: index)
        guard index == 0 else { return false }
        invalidate()
        if sessionOpen { unexpectedDisconnect?() }
        return true
    }

    func reset() {
        devices.removeAll()
        suspended = false
        invalidate()
    }

    func invalidate() {
        generation &+= 1
        let interrupted = pending
        pending.removeAll()
        for fail in interrupted.values { fail(CameraError.disconnected("the USB session ended during a request")) }
    }

    func check(_ device: Device, _ generation: UInt64) throws {
        guard selected === device, generation == self.generation else {
            throw CameraError.disconnected("the USB camera or session changed")
        }
    }

    private func fail(_ id: UUID, _ error: any Error) {
        pending.removeValue(forKey: id)?(error)
    }

    /// ICPrefManager can block even a status read. Bound both phases by one
    /// deadline using the same checked continuations as camera requests. A late
    /// status reply cannot prompt for a removed or replaced camera.
    func authorize(_ device: Device, timeout: Duration,
                   status: @escaping @Sendable () -> USBAccessStatus,
                   prompt: (@escaping @Sendable (Bool) -> Void) -> Void) async throws {
        let token = generation
        let deadline = ContinuousClock.now + timeout
        let step = "authorizing camera access"
        func remaining() throws -> Duration {
            try Task.checkCancellation()
            try check(device, token)
            let time = deadline - .now
            guard time > .zero else { throw CameraError.timeout(step) }
            return time
        }
        let state: USBAccessStatus = try await request(timeout: remaining(), description: step) { reply in
            DispatchQueue.global(qos: .userInitiated).async { reply(.success(status())) }
        }
        let time = try remaining()
        switch state {
        case .allowed: return
        case .denied: throw CameraError.notAuthorized
        case .needsPrompt:
            let allowed: Bool = try await request(timeout: time, description: step) { reply in
                prompt { reply(.success($0)) }
            }
            _ = try remaining()
            guard allowed else { throw CameraError.notAuthorized }
        }
    }

    /// Completion, cancellation, removal, close and timeout compete for each request independently.
    /// File previews may overlap. PTP callers serialize whole transactions.
    /// Removing the ID on the main actor is the sole right to resume the continuation.
    func request<T: Sendable>(
        timeout: Duration, description: String,
        start: (@escaping @Sendable (Result<T, CameraError>) -> Void) -> Void
    ) async throws -> T {
        guard !suspended else { throw CameraError.disconnected("USB communication is suspended") }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.fail(id, CameraError.timeout(description))
                }
                pending[id] = { error in
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
                start { [weak self] result in
                    Task { @MainActor in
                        guard self?.pending.removeValue(forKey: id) != nil else { return }
                        timer.cancel()
                        continuation.resume(with: result)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fail(id, CancellationError()) }
        }
    }
}
