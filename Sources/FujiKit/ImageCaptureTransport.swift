// PTP over USB through ImageCaptureCore, on iPhone/iPad (USB-C) and on the Mac.
//
// Pattern from Th0rgal/fuji-bridge FujiBridge/USBLink.swift (MIT, Copyright (c) 2026 Thomas Marchand), built and
// run against an X100VI: ICDeviceBrowser → (iOS) requestControlAuthorization → requestOpenSession → wait for the
// content catalog → requestSendPTPCommand with a 12-byte command container; the response code is at bytes 6–7 of
// the response container ImageCaptureCore hands back.
//
// On macOS this goes through ptpcamerad, so unlike libusb it doesn't fight the system for the device: do NOT
// `killall ptpcamerad` before using it.
import Foundation
@preconcurrency import ImageCaptureCore

#if os(iOS)
extension USBAccessStatus {
    init(_ status: ICAuthorizationStatus) {
        switch status {
        case .authorized: self = .allowed
        case .notDetermined: self = .needsPrompt
        default: self = .denied
        }
    }
}
#endif

@MainActor
public final class ImageCaptureTransport: PTPTransport {
    /// How long to let ImageCaptureCore finish listing the camera before sending commands. In USB RAW CONV. mode
    /// the card is hidden, so this should be quick; fuji-bridge waited up to 60 s in card mode (1771 files ≈ 32 s).
    public var catalogTimeout: Duration
    /// Default per-command timeout.
    public var commandTimeout: Duration
    /// Every step and PTP transaction, for debugging (`fuji --verbose`).
    public var trace: (@Sendable (String) -> Void)?

    /// Called after a Fujifilm arrival or departure, with selection state updated.
    public var onChange: (@MainActor () -> Void)?
    /// Advances for each new selection, including a USB mode change on the same body.
    public private(set) var arrival: Int = 0
    public private(set) var cameraName: String?
    public private(set) var usbProductID: Int?
    public var hasCamera: Bool { camera != nil }
    var hasOpenSession: Bool { sessionOpen && !devices.suspended }

    private let browser = ICDeviceBrowser()
    private var proxy: ICCDelegateProxy?
    private var deviceProxy: ICCDelegateProxy?
    private let devices = USBDeviceLifecycle<ICCameraDevice>()
    private var opening = false
    private var transacting = false
    private var closing = false
    private var camera: ICCameraDevice?
    private var sessionOpen = false
    // A failed operation retires this session, but it can still need an ICC close.
    private var closeRequired = false
    private var catalogReady = false
    private var started = false
    private let deviceSignal = MainSignal()
    private let readySignal = MainSignal()
    private var transactionID: UInt32 = 0

    public init(catalogTimeout: Duration = .seconds(15), commandTimeout: Duration = .seconds(10)) {
        self.catalogTimeout = catalogTimeout
        self.commandTimeout = commandTimeout
    }

    /// Called once if the selected camera is removed while its session is open.
    public func setUnexpectedDisconnectHandler(_ handler: (@Sendable () -> Void)?) {
        devices.unexpectedDisconnect = handler
    }

    /// ICDeviceBrowser keeps a suspension timer running after its owner goes away and then messages freed
    /// memory (EXC_BAD_ACCESS in -[ICCameraDeviceBrowser notifySuspension:]), and both ICDeviceBrowser.delegate
    /// and ICDevice.delegate are unsafe-unretained (assign). Detach both and stop the browser on the main
    /// thread before releasing them; the box keeps them alive until then.
    deinit {
        let cam = camera
        if !started, cam == nil { return }
        let box = UncheckedBox((browser, cam, proxy, deviceProxy))
        DispatchQueue.main.async {
            if box.value.1?.delegate === box.value.3 { box.value.1?.delegate = nil }
            box.value.0.delegate = nil
            box.value.0.stop()
            withExtendedLifetime(box) {}
        }
    }

    /// Start listening for cameras (also done by `open`). Call early so the UI can show "camera found".
    public func startBrowsing() {
        guard !started else { return }
        started = true
        let proxy = ICCDelegateProxy(owner: self)
        self.proxy = proxy
        browser.delegate = proxy
        let mask = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .camera
        browser.start()
        emit("browsing for USB cameras (vendor 0x04CB)")
    }

    // MARK: PTPTransport

    public func open(timeout: Duration) async throws {
        try await open(timeout: timeout, catalogTimeout: nil)
    }

    /// Override the catalog wait for this open only. Zero or less skips enumeration.
    public func open(timeout: Duration, catalogTimeout: Duration?) async throws {
        let effectiveCatalogTimeout = catalogTimeout ?? self.catalogTimeout
        guard !opening, !closing, !transacting else {
            throw CameraError.invalid("Wait for the current USB operation to finish.")
        }
        guard sessionOpen || !closeRequired else {
            throw CameraError.disconnected("close the previous USB session before reconnecting")
        }
        opening = true
        defer { opening = false }
        try Task.checkCancellation()
        startBrowsing()
        let generation = devices.generation
        if camera == nil {
            emit("waiting up to \(timeout) for a Fujifilm camera")
            _ = await deviceSignal.wait(timeout: timeout)
        }
        try Task.checkCancellation()
        guard let camera else { throw CameraError.noCamera }
        try devices.check(camera, generation)
        #if os(iOS)
        let box = UncheckedBox(browser)
        try await devices.authorize(camera, timeout: timeout, status: {
            USBAccessStatus(box.value.controlAuthorizationStatus)
        }) { reply in
            emit("requesting camera control authorization")
            browser.requestControlAuthorization { @Sendable status in reply(status == .authorized) }
        }
        try devices.check(camera, generation)
        #endif
        if !sessionOpen {
            let started = ContinuousClock.now
            // A delayed close/catalog event from the last open has a different proxy.
            attachDelegate(to: camera)
            let _: Void = try await devices.request(timeout: .seconds(20), description: "opening the USB session") { reply in
                closeRequired = true
                camera.requestOpenSession(options: [:]) { @Sendable error in
                    if let error {
                        reply(.failure(.transport("Couldn't open a USB session: \(error.localizedDescription)")))
                    } else {
                        reply(.success(()))
                    }
                }
            }
            try devices.check(camera, generation)
            sessionOpen = true
            emit("session open on \(camera.name ?? "camera") in \(ContinuousClock.now - started)")
        }
        if !catalogReady, effectiveCatalogTimeout > .zero {
            let ready = await readySignal.wait(timeout: effectiveCatalogTimeout)
            try devices.check(camera, generation)
            try Task.checkCancellation()
            emit(ready ? "catalog ready" : "catalog still loading after \(effectiveCatalogTimeout); going ahead")
        }
    }

    public func close() async {
        guard !closing else { return }
        closing = true
        defer { closing = false }
        let wasOpen = closeRequired
        closeRequired = false
        invalidateSession()
        guard let camera, wasOpen else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let once = OnceFlag()
            camera.requestCloseSession(options: [:]) { @Sendable _ in
                if once.claim() { cont.resume() }
            }
            Task {
                try? await Task.sleep(for: .seconds(5))
                if once.claim() { cont.resume() }
            }
        }
        emit("session closed")
    }

    // Terminal teardown for SharedCameraSession. Ordinary close() intentionally keeps
    // browsing. An import opens its own browser and must not compete for the delegate.
    func retireBrowser() {
        guard started else { return }
        started = false
        closeRequired = false
        invalidateSession()
        devices.reset()
        if camera?.delegate === deviceProxy { camera?.delegate = nil }
        deviceProxy = nil
        browser.delegate = nil
        browser.stop()
        proxy = nil
        camera = nil
        cameraName = nil
        usbProductID = nil
    }

    public func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        guard let camera else { throw CameraError.disconnected("camera unplugged") }
        guard sessionOpen, !opening, !closing else { throw CameraError.disconnected("no open session") }
        guard !devices.suspended else { throw CameraError.disconnected("USB communication is suspended") }
        guard !transacting else { throw CameraError.invalid("Await the current USB command.") }
        try Task.checkCancellation()
        transacting = true
        defer { transacting = false }
        let generation = devices.generation
        transactionID &+= 1
        let currentID = transactionID
        let command = PTPContainer.command(operation, transactionID: currentID, params: params).pack()
        let limit = timeout ?? commandTimeout
        let opName = String(format: "0x%04X", operation)
        let data: Data
        let result: PTPResult
        do {
            let response: Data
            (data, response) = try await devices.request(timeout: limit, description: "PTP \(opName) after \(limit)") { reply in
                camera.requestSendPTPCommand(command, outData: dataOut) { @Sendable data, response, error in
                    if let error {
                        reply(.failure(.transport("PTP \(opName) failed: \(error.localizedDescription)")))
                    } else {
                        reply(.success((data, response)))
                    }
                }
            }
            try devices.check(camera, generation)
            result = try Self.decodeResponse(response, data: data, transactionID: currentID)
            if result.code == PTP.Response.sessionNotOpen { invalidateSession() }
        } catch {
            if devices.generation == generation { invalidateSession() }
            throw error
        }
        if let trace {
            let p = params.map { String(format: "%X", $0) }.joined(separator: ",")
            trace("PTP \(opName)(\(p))" + (dataOut.map { " out \($0.count)B \($0.prefix(24).hexString)" } ?? "")
                + " → \(PTP.Response.name(result.code))" + (data.isEmpty ? "" : " in \(data.count)B \(data.prefix(24).hexString)"))
        }
        return result
    }

    /// An absent response retains the legacy assumed-OK label. A malformed
    /// response container is never accepted as an acknowledgment.
    ///
    /// Hardware note (VERIFIED-HW 2026-12-27, X100VI + macOS ImageCaptureCore):
    /// `ptpcamerad` owns the underlying USB PTP session and rewrites the wire
    /// `transactionID` to its own session counter (e.g. replying with `tid = 6`
    /// to our first command sent with `tid = 1`). Request correlation is enforced
    /// by `USBDeviceLifecycle` request IDs, `OnceFlag`, and `transacting` serialization,
    /// not by matching the local `transactionID` against `ptpcamerad`'s wire counter.
    nonisolated static func decodeResponse(_ response: Data, data: Data, transactionID _: UInt32 = 0) throws -> PTPResult {
        if response.isEmpty { return PTPResult(code: PTP.Response.ok, data: data, responseMissing: true) }
        guard response.count <= PTPContainer.headerSize + 20, response.count.isMultiple(of: 4),
              PTPContainer.length(of: response) == response.count,
              let packet = try? PTPContainer.unpack(response), packet.type == PTP.ContainerType.response else {
            throw CameraError.transport("Malformed USB response. Reconnect and inspect the camera before continuing.")
        }
        return PTPResult(code: packet.code, params: packet.params, data: data)
    }

    // MARK: Delegate events (hopped to the main actor by the proxy)

    nonisolated static func enqueueDelegateEvent(_ body: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
    }

    fileprivate func accepts(_ source: ICCDelegateProxy) -> Bool {
        started && (source === proxy || source === deviceProxy)
    }

    #if os(iOS)
    fileprivate func suspendOperations(_ suspended: Bool) {
        devices.suspended = suspended
        emit(suspended ? "browser suspending" : "browser resumed")
    }
    #endif

    private func attachDelegate(to device: ICCameraDevice) {
        let fresh = ICCDelegateProxy(owner: self)
        device.delegate = fresh
        deviceProxy = fresh
    }

    private func select(_ found: ICCameraDevice) {
        arrival += 1
        camera = found
        cameraName = found.name
        usbProductID = Int(found.usbProductID)
        attachDelegate(to: found)
        emit("found \(found.name ?? "Fujifilm") (PID 0x\(String(found.usbProductID, radix: 16)), transport \(found.transportType ?? "?"))")
        deviceSignal.fireAll()
    }

    private func invalidateSession() {
        devices.invalidate()
        clearSession()
    }

    private func clearSession() {
        sessionOpen = false
        catalogReady = false
        deviceSignal.fireAll()
        readySignal.fireAll()
    }

    private static func identity(_ device: ICCameraDevice) -> USBDeviceIdentity {
        #if os(macOS)
        let serial = device.serialNumberString
        #else
        let serial: String? = nil
        #endif
        return USBDeviceIdentity(location: device.usbLocationID, serial: serial)
    }

    // The lifecycle has already invalidated pending requests for the old object.
    private func deselect(_ old: ICCameraDevice) {
        if old.delegate === deviceProxy { old.delegate = nil }
        deviceProxy = nil
        camera = nil
        cameraName = nil
        usbProductID = nil
        closeRequired = false
        clearSession()
    }

    fileprivate func deviceAdded(_ device: ICDevice) {
        guard started, let found = device as? ICCameraDevice,
              FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: Int(found.usbVendorID), name: found.name),
              !devices.contains(found) else { return }
        // A timed-out open may still have acquired an ICC session. Its
        // close completion must never affect the replacement device.
        let changed = devices.add(found, sessionActive: sessionOpen || opening || transacting,
                                  identity: Self.identity, onReplacement: { old in
            if self.closeRequired { old.requestCloseSession(options: [:]) { @Sendable _ in } }
        })
        if changed {
            if let camera { deselect(camera) }
            select(found)
        }
        onChange?()
    }

    fileprivate func deviceRemoved(_ device: ICDevice) {
        guard started, let removed = device as? ICCameraDevice, devices.contains(removed) else { return }
        if devices.remove(removed, sessionOpen: sessionOpen) {
            emit("camera removed")
            deselect(removed)
            if let next = devices.selected { select(next) }
        }
        onChange?()
    }

    fileprivate func sessionClosed(_ device: ICDevice, _ error: (any Error)?) {
        guard device === camera else { return }
        closeRequired = false
        invalidateSession()
        emit("session closed by ImageCaptureCore" + (error.map { " (\($0.localizedDescription))" } ?? ""))
    }

    fileprivate func catalogComplete(_ device: ICDevice) {
        guard device === camera, !closing, closeRequired else { return }
        catalogReady = true
        readySignal.fireAll()
    }

    private func emit(_ line: String) { trace?("usb: " + line) }
}

/// ImageCaptureCore delegate callbacks, forwarded to the transport on the main actor. A separate NSObject so the
/// transport can stay a plain @MainActor class, and so a callback on an unexpected thread can't trip Swift 6's
/// isolation checks.
private final class ICCDelegateProxy: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, @unchecked Sendable {
    weak var owner: ImageCaptureTransport?

    init(owner: ImageCaptureTransport) { self.owner = owner }

    private func hop(_ device: ICDevice, _ body: @escaping @MainActor (ImageCaptureTransport, ICDevice) -> Void) {
        let box = UncheckedBox(device)
        let owner = owner
        ImageCaptureTransport.enqueueDelegateEvent {
            guard let owner, owner.accepts(self) else { return }
            body(owner, box.value)
        }
    }

    // ICDeviceBrowserDelegate
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        hop(device) { $0.deviceAdded($1) }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        hop(device) { $0.deviceRemoved($1) }
    }

    #if os(iOS)
    private func suspend(_ suspended: Bool) {
        ImageCaptureTransport.enqueueDelegateEvent { [weak self] in
            guard let self, let owner = self.owner, owner.accepts(self) else { return }
            owner.suspendOperations(suspended)
        }
    }

    func deviceBrowserWillSuspendOperations(_ browser: ICDeviceBrowser) { suspend(true) }
    func deviceBrowserDidSuspendOperations(_ browser: ICDeviceBrowser) { suspend(true) }
    func deviceBrowserDidCancelSuspendOperations(_ browser: ICDeviceBrowser) { suspend(false) }
    func deviceBrowserDidResumeOperations(_ browser: ICDeviceBrowser) { suspend(false) }
    #endif

    // ICDeviceDelegate
    func didRemove(_ device: ICDevice) { hop(device) { $0.deviceRemoved($1) } }
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        let message = error.map { UncheckedBox($0 as any Error) }
        hop(device) { owner, dev in owner.sessionClosed(dev, message?.value) }
    }

    // ICCameraDeviceDelegate
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { hop(device) { $0.catalogComplete($1) } }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

/// Retains ICC objects across a queue hop. Only the iOS authorization status
/// getters run off the main actor. Delegate and session state stay on it.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// One-shot waiters on the main actor: `wait` returns true when fired, false on timeout.
@MainActor
final class MainSignal {
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    func wait(timeout: Duration) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                guard !Task.isCancelled else { cont.resume(returning: false); return }
                waiters[id] = cont
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.resume(id, false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resume(id, false) }
        }
    }

    func fireAll() {
        let all = waiters
        waiters.removeAll()
        for c in all.values { c.resume(returning: true) }
    }

    private func resume(_ id: UUID, _ value: Bool) {
        waiters.removeValue(forKey: id)?.resume(returning: value)
    }
}
