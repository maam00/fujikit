import Foundation

/// Interpretation of the PC connection mode. A card reader can expose only
/// standard PTP object operations, without the vendor's D16E property.
public enum USBMode: Sendable, Equatable {
    case rawConversion, tether, webcam, cardReader, unknown
}

public struct CameraModeProbe: Sendable, Equatable {
    public let deviceInfo: PTPDeviceInfo
    /// Nil unless the camera acknowledged an exact two-byte mode value.
    public let usbModeCode: UInt16?
    public let usbMode: USBMode

    fileprivate init(deviceInfo: PTPDeviceInfo, reply: PTPResult) {
        self.deviceInfo = deviceInfo
        usbModeCode = reply.isOK && !reply.responseMissing && reply.data.count == 2
            ? LE.u16([UInt8](reply.data), 0) : nil
        switch usbModeCode {
        case 5: usbMode = .tether
        case 6: usbMode = .rawConversion
        case 8: usbMode = .webcam
        default:
            // Infer card access only from a standard object interface. Busy,
            // malformed and missing replies are never evidence of card mode.
            let unsupported = !reply.responseMissing &&
                [PTP.Response.devicePropNotSupported, PTP.Response.operationNotSupported].contains(reply.code)
            let objectAccess = deviceInfo.operations.contains(PTP.Op.getObjectHandles)
                && deviceInfo.operations.contains(PTP.Op.getObjectInfo)
            usbMode = (usbModeCode == 0 || unsupported) && objectAccess
                && !deviceInfo.properties.contains(FujiProp.slot) ? .cardReader : .unknown
        }
    }
}

/// ImageCaptureCore can lose the selected device without an active command.
protocol CatalogOpeningTransport: PTPTransport {
    var hasOpenSession: Bool { get async }
    func open(timeout: Duration, catalogTimeout: Duration?) async throws
}

extension ImageCaptureTransport: CatalogOpeningTransport {}

public enum SharedCameraSessionError: Error, LocalizedError, Sendable, Equatable {
    case closed, nestedWorkflow, expiredClient, identityChanged, concurrentCommand, alreadyHandedOff

    public var errorDescription: String? {
        switch self {
        case .closed: "The shared USB session ended. Create a fresh session to reconnect."
        case .nestedWorkflow: "Finish the current camera workflow before starting another one."
        case .expiredClient: "Use this camera client only inside its workflow."
        case .identityChanged: "The camera identity changed. Check the connection before continuing."
        case .concurrentCommand: "Await every camera operation in order before returning."
        case .alreadyHandedOff: "This session already handed off to a card reader."
        }
    }
}

/// One USB connection with FIFO access for complete workflows in the camera's current mode.
/// Own the transport exclusively. Await client calls sequentially and call close() when done.
/// Never transfer a client to another task or keep it for a later workflow.
public actor SharedCameraSession {
    private enum Phase { case accepting, closing, retiring, closed }
    @TaskLocal private static var owners: [UUID] = []
    private let transport: any PTPTransport
    private let searchTimeout: Duration
    private let slotTiming: FujiCamera.Timing
    private let rawTiming: FujiRawConverter.Timing
    private var phase = Phase.accepting
    private var attemptedOpen = false
    private var identity: [String]?
    private var active: UUID?
    private var failure: (any Error)?
    private var failedOperation: UInt16?
    private var returningAfterLostDelete = false
    private enum ClientStage { case commands, validatingInput, expired }
    private var clientStage = ClientStage.expired
    private var inFlight = false
    private var drain: CheckedContinuation<Void, Never>?
    private var waiters: [(UUID, CheckedContinuation<Void, any Error>)] = []
    private var closing: [CheckedContinuation<Void, Never>] = []
    private var handedOff = false

    // Children inherit the task-local stack. An old child's scope must not be
    // mistaken for the owner of a later workflow, or skip closing an idle session.
    private var ownsTurn: Bool {
        guard let active else { return false }
        return Self.owners.contains(active)
    }

    /// Waiting workflows only. The current workflow is excluded.
    public var queuedCount: Int { waiters.count }

    /// Pass a fresh, unopened transport. Do not also open or close it elsewhere.
    public init(transport: any PTPTransport, searchTimeout: Duration = .seconds(30),
                slotTiming: FujiCamera.Timing = .camera, rawTiming: FujiRawConverter.Timing = .camera) {
        self.transport = transport
        self.searchTimeout = searchTimeout
        self.slotTiming = slotTiming
        self.rawTiming = rawTiming
    }

    /// Creates an idle session. The first workflow starts USB discovery.
    @MainActor public static func usb(searchTimeout: Duration = .seconds(30)) -> SharedCameraSession {
        SharedCameraSession(transport: ImageCaptureTransport(), searchTimeout: searchTimeout)
    }

    /// Skip the ImageCapture catalog. Only GetDeviceInfo and a D16E read go on the wire.
    public func identifyMode() async throws -> CameraModeProbe {
        try await run(skipCatalog: true) { client in
            try await probe(ReadOnlyPTP.guarding(client))
        }
    }

    /// Browse the card on this connection, without opening another browser.
    /// As with the other workflows, the source's wire access expires on return.
    public func withCardReader<T: Sendable>(_ body: @Sendable (PTPCardSource) async throws -> T) async throws -> T {
        try await run(skipCatalog: true) { client in
            let reader = ReadOnlyPTP.guarding(client)
            let info = try await probe(reader)
            if info.usbMode != .unknown { clientStage = .validatingInput }
            guard info.usbMode == .cardReader else {
                if let code = info.usbModeCode, let label = LiveUSBMode.label(Int(code)) {
                    throw CameraError.invalid("The camera reports \(label). Select USB CARD READER and reconnect to import photos.")
                }
                throw CameraError.invalid("Select USB CARD READER and reconnect before importing photos.")
            }
            return try await body(PTPCardSource(transport: reader, layout: .standard, route: .usb))
        }
    }

    private func probe(_ reader: ReadOnlyPTP) async throws -> CameraModeProbe {
        let reply = try await reader.command(PTP.Op.getDeviceInfo)
        guard reply.isOK, !reply.responseMissing else {
            throw CameraError.refused("GetDeviceInfo", code: reply.code)
        }
        let info = try PTPDeviceInfo(parsing: reply.data)
        try Task.checkCancellation()
        let mode = try await reader.command(PTP.Op.getDevicePropValue, [UInt32(FujiProp.usbMode)])
        try Task.checkCancellation()
        return CameraModeProbe(deviceInfo: info, reply: mode)
    }

    /// The link is connected. The normal CameraLink compatibility and backup rules apply.
    public func withSlots<T: Sendable>(_ body: @Sendable (CameraLink) async throws -> T) async throws -> T {
        try await run { client in
            let link = CameraLink(transport: client, timing: slotTiming, searchTimeout: searchTimeout)
            try await link.connect()
            // CameraLink probes slot support. Sharing with RAW also requires explicit D16E = 6.
            let mode = try await client.command(PTP.Op.getDevicePropValue, [UInt32(FujiProp.usbMode)])
            guard mode.isOK, !mode.responseMissing, mode.data == PTPPack.u16(6) else {
                throw CameraError.needsUSBMode("Shared workflows require USB RAW CONV./BACKUP RESTORE.")
            }
            try Task.checkCancellation()
            clientStage = .validatingInput
            return try await body(link)
        }
    }

    /// The converter is connected and has confirmed RAW mode. Keep upload and render together.
    public func withRAW<T: Sendable>(
        _ body: @Sendable (FujiRawConverter, FujiRawConverter.CameraInfo) async throws -> T
    ) async throws -> T {
        try await run { client in
            let converter = FujiRawConverter(transport: client, timing: rawTiming)
            let info = try await converter.connect(timeout: searchTimeout)
            // The converter tolerates missing optional identity tags. A lost session
            // during that probe must still stop this workflow before the callback.
            try validate(client.token)
            try Task.checkCancellation()
            clientStage = .validatingInput
            let result = try await body(converter, info)
            // Preserve a saved image when cleanup went unconfirmed, but reject any
            // queued work that could misattribute a late result to a different RAF.
            if await converter.hadUncertainOutcome {
                stopAccepting()
                // Only the converter's post-persistence DeleteObject can lose
                // its reply without invalidating a successfully returned image.
                if failedOperation == FujiRawConverter.Op.deleteObject {
                    returningAfterLostDelete = true
                }
            }
            return result
        }
    }

    /// Terminal and idempotent. Reject queued work, drain the active workflow, then close once.
    /// Inside a workflow this requests closure on exit instead of waiting for itself.
    public func close() async {
        stopAccepting()
        if ownsTurn { return }
        await retireIfIdle()
        if phase != .closed {
            await withCheckedContinuation { closing.append($0) }
        }
    }

    /// End sharing and return a fresh, unopened import source once. The owner must change
    /// the camera to USB CARD READER and reconnect before using the returned source.
    public func handoffToCardReader() async throws -> ImageCaptureFileSource {
        try await prepareCardReader()
        return await ImageCaptureFileSource()
    }

    func prepareCardReader() async throws {
        guard !ownsTurn else { throw SharedCameraSessionError.nestedWorkflow }
        try requireDedicatedTransport()
        try Task.checkCancellation()
        await close()
        try Task.checkCancellation()
        guard !handedOff else { throw SharedCameraSessionError.alreadyHandedOff }
        handedOff = true
    }

    private func requireDedicatedTransport() throws {
        if transport is SharedPTPTransport || transport is Client {
            throw CameraError.invalid("Pass an unopened transport, not a shared connection or a borrowed client.")
        }
    }

    private func run<T: Sendable>(skipCatalog: Bool = false, _ operation: (Client) async throws -> T) async throws -> T {
        guard !ownsTurn else { throw SharedCameraSessionError.nestedWorkflow }
        try requireDedicatedTransport()
        let token = try await acquire()
        // The previous owner may have granted the turn just as a waiter was cancelled.
        if Task.isCancelled || phase != .accepting {
            await finish()
            try Task.checkCancellation()
            throw SharedCameraSessionError.closed
        }
        return try await Self.$owners.withValue(Self.owners + [token]) {
            clientStage = .commands
            do {
                if !attemptedOpen {
                    attemptedOpen = true
                    if skipCatalog, let usb = transport as? any CatalogOpeningTransport {
                        try await usb.open(timeout: searchTimeout, catalogTimeout: .zero)
                    } else {
                        try await transport.open(timeout: searchTimeout)
                    }
                }
                try Task.checkCancellation()
                let result = try await operation(Client(owner: self, token: token))
                if let failure, !returningAfterLostDelete { throw failure }
                guard !inFlight else { throw SharedCameraSessionError.concurrentCommand }
                // A successful operation may already have committed a write. Preserve its result.
                if Task.isCancelled { stopAccepting() }
                await finish()
                return result
            } catch {
                // An invalid input can also be reported after a missing reply or
                // a partial write. Reuse only between completed connection probes
                // and the first client command. Cancellation stays terminal.
                if !(await canReuse(after: error)) { stopAccepting() }
                let cause = failure ?? error
                await finish()
                throw cause
            }
        }
    }

    private func canReuse(after error: any Error) async -> Bool {
        guard clientStage == .validatingInput, failure == nil, !inFlight else { return false }
        switch error {
        case CameraError.invalid, RawConvError.wrongModel, RawConvError.notRAF, RawConvError.invalidSettings,
             RawConvError.noRafLoaded, RawConvError.profileSizeChanged:
            break
        default: return false
        }
        // Revoke the client before hopping to the main actor. Keep the FIFO
        // turn reserved until the health check finishes.
        clientStage = .expired
        if let usb = transport as? any CatalogOpeningTransport, !(await usb.hasOpenSession) { return false }
        return !Task.isCancelled && phase == .accepting
    }

    private func acquire() async throws -> UUID {
        try Task.checkCancellation()
        guard phase == .accepting else { throw SharedCameraSessionError.closed }
        let token = UUID()
        if active == nil {
            active = token
            return token
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) }
                else { waiters.append((token, c)) }
            }
        } onCancel: {
            Task { await self.cancelWaiter(token) }
        }
        return token
    }

    private func cancelWaiter(_ token: UUID) {
        guard let index = waiters.firstIndex(where: { $0.0 == token }) else { return }
        waiters.remove(at: index).1.resume(throwing: CancellationError())
    }

    private func stopAccepting() {
        guard phase == .accepting else { return }
        phase = .closing
        let pending = waiters
        waiters.removeAll()
        for (_, continuation) in pending { continuation.resume(throwing: SharedCameraSessionError.closed) }
    }

    private func finish() async {
        // Revoke first. Even a leaked client cannot send commands during teardown or the next turn.
        active = nil
        if inFlight { await withCheckedContinuation { drain = $0 } }
        if phase == .accepting, !waiters.isEmpty {
            let (token, next) = waiters.removeFirst()
            active = token
            next.resume()
        } else {
            await retireIfIdle()
        }
    }

    private func retireIfIdle() async {
        guard phase == .closing, active == nil, !inFlight else { return }
        phase = .retiring
        if attemptedOpen { await transport.close() }
        if let usb = transport as? ImageCaptureTransport { await usb.retireBrowser() }
        phase = .closed
        for continuation in closing { continuation.resume() }
        closing.removeAll()
    }

    private func validate(_ token: UUID) throws {
        guard token == active, clientStage != .expired, Self.owners.contains(token) else { throw SharedCameraSessionError.expiredClient }
        if let failure { throw failure }
    }

    private func transact(_ token: UUID, operation: UInt16, params: [UInt32], dataOut: Data?,
                          timeout: Duration?) async throws -> PTPResult {
        try validate(token)
        clientStage = .commands
        guard !inFlight else {
            failure = SharedCameraSessionError.concurrentCommand
            stopAccepting()
            throw SharedCameraSessionError.concurrentCommand
        }
        inFlight = true
        defer {
            inFlight = false
            drain?.resume()
            drain = nil
        }
        do {
            let result = try await transport.transact(operation, params: params, dataOut: dataOut, timeout: timeout)
            if result.code == PTP.Response.sessionNotOpen {
                throw CameraError.disconnected("USB session ended.")
            }
            if operation == PTP.Op.getDeviceInfo, result.isOK {
                guard !result.responseMissing, let info = try? PTPDeviceInfo(parsing: result.data),
                      !info.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CameraError.disconnected("Could not confirm the USB camera identity.")
                }
                let observed = [info.manufacturer, info.model, info.deviceVersion, info.serialNumber]
                if let identity, identity != observed { throw SharedCameraSessionError.identityChanged }
                identity = observed
            }
            return result
        } catch {
            // SDK methods may wrap a disconnection or ignore a failed optional probe.
            // Never admit more work or silently reconnect to a different body.
            if failure == nil {
                failure = error
                failedOperation = operation
            }
            stopAccepting()
            throw error
        }
    }

    /// Clients may open/close their own logical session but never the physical resource.
    private final class Client: USBTransportWrapper {
        let owner: SharedCameraSession
        let token: UUID
        var wrapsPhysicalUSB: Bool { owner.transport.requiresRAFPayload }

        init(owner: SharedCameraSession, token: UUID) {
            self.owner = owner
            self.token = token
        }

        func open(timeout: Duration) async throws { try await owner.validate(token) }
        func close() async {}

        func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
            try await owner.transact(token, operation: operation, params: params, dataOut: dataOut, timeout: timeout)
        }
    }
}
