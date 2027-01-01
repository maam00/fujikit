// USB import, camera in CONNECTION MODE › USB CARD READER: ImageCaptureCore's own file catalog and download (the path
// Photos and Image Capture.app use). macOS and iPhone/iPad with USB-C.
//
// The X100VI in card-reader mode is a PTP camera whose catalog is the SD card; ImageCaptureCore lists it first
// (~32 s for 1771 files on an X100VI, fuji-bridge docs/DEVELOPMENT.md "USB import"), then serves each file.
// Alternative on the same cable: `PTPCardSource` over `ImageCaptureTransport` (raw GetObjectHandles/GetPartialObject,
// what fuji-bridge measured at ~22 MB/s on the Mac with an X100VI); `fuji import-usb --ptp`.
//
// iOS: an app must call requestContentsAuthorization (iOS 14+) before reading a camera's files; the system asks the
// user once. Compiled for iOS, not yet run on a phone.
#if canImport(ImageCaptureCore)
import Foundation
@preconcurrency import ImageCaptureCore

@MainActor
public final class ImageCaptureFileSource: PhotoSource {
    public nonisolated let route = ImportRoute.usb
    /// How long to wait for the camera to show up.
    public var deviceTimeout: Duration
    /// How long to let ImageCaptureCore finish listing the card (go ahead with what's listed after that).
    public var catalogTimeout: Duration
    public var trace: (@Sendable (String) -> Void)?
    public private(set) var cameraName: String?
    /// Counts physical removal notifications for the selected device. Closing a session alone does not advance it.
    public private(set) var removalCount = 0
    /// False when `catalogTimeout` ran out first: the listing may be missing files (ImageCaptureCore's order isn't
    /// promised, so today's could be among them). `PTPCardSource` over `ImageCaptureTransport` asks the camera directly.
    public var catalogComplete: Bool { catalogReady }

    private let browser = ICDeviceBrowser()
    private var proxy: FileSourceProxy?
    private var deviceProxy: FileSourceProxy?
    private let devices = USBDeviceLifecycle<ICCameraDevice>()
    var importGeneration: UInt64 { devices.generation }
    private var opening = false
    private var closing = false
    private var closeRequired = false
    private var camera: ICCameraDevice?
    private var files: [String: ICCameraFile] = [:]
    private var started = false
    private var sessionOpen = false
    private var catalogReady = false
    private let deviceSignal = MainSignal()
    private let readySignal = MainSignal()
    private var others: [String] = []

    public init(deviceTimeout: Duration = .seconds(60), catalogTimeout: Duration = .seconds(120)) {
        self.deviceTimeout = deviceTimeout
        self.catalogTimeout = catalogTimeout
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

    /// Find the Fujifilm camera, open a session, wait for the catalog.
    public func connect() async throws {
        guard !opening, !closing, sessionOpen || !closeRequired else {
            throw ImportError.link("Finish closing the previous USB session before connecting.")
        }
        opening = true
        defer { opening = false }
        try Task.checkCancellation()
        if !started {
            started = true
            let p = FileSourceProxy(owner: self)
            proxy = p
            browser.delegate = p
            let mask = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
            browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .camera
            browser.start()
            emit("browsing for USB cameras")
        }
        let generation = devices.generation
        if camera == nil { _ = await deviceSignal.wait(timeout: deviceTimeout) }
        try Task.checkCancellation()
        guard let camera else {
            let seen = others.isEmpty ? "" : " (saw only: \(others.joined(separator: ", ")))"
            throw ImportError.noCamera(
                "No Fujifilm camera on USB\(seen). Camera on, CONNECTION MODE › USB CARD READER, USB POWER SUPPLY/COMM SETTING › AUTO, and a data cable (not charge-only).")
        }
        try checkSession(generation)
        #if os(iOS)
        let box = UncheckedBox(browser)
        do {
            try await devices.authorize(camera, timeout: deviceTimeout, status: {
                USBAccessStatus(box.value.contentsAuthorizationStatus)
            }) { reply in
                browser.requestContentsAuthorization { @Sendable status in reply(status == .authorized) }
            }
            try checkSession(generation)
        } catch CameraError.notAuthorized {
            throw ImportError.notAuthorized("Allow this app to read the camera’s photos in Settings.")
        } catch CameraError.timeout(let what) {
            throw ImportError.timeout(what)
        } catch let error as CameraError {
            throw ImportError.link(error.description)
        }
        #endif
        if !sessionOpen {
            attachDelegate(to: camera)
            let _: Void = try await request(timeout: .seconds(20), description: "opening the USB session") { reply in
                closeRequired = true
                camera.requestOpenSession(options: [:]) { @Sendable error in
                    if let error {
                        reply(.failure(.transport("couldn't open a USB session: \(error.localizedDescription)")))
                    } else {
                        reply(.success(()))
                    }
                }
            }
            try checkSession(generation)
            sessionOpen = true
            emit("session open on \(camera.name ?? "camera")")
        }
        if !catalogReady {
            let t0 = ContinuousClock.now
            let progress = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, let cam = self.camera, !self.catalogReady else { return }
                    self.emit("camera still listing its card: \(cam.contentCatalogPercentCompleted)% (\(cam.mediaFiles?.count ?? 0) files so far)")
                }
            }
            let ready = await readySignal.wait(timeout: catalogTimeout)
            progress.cancel()
            try checkSession(generation)
            try Task.checkCancellation()
            emit(ready ? "card listed in \(ContinuousClock.now - t0)" : "card still listing after \(catalogTimeout); going ahead with \(camera.mediaFiles?.count ?? 0) files")
        }
    }

    // MARK: PhotoSource

    public func list(hint: ListHint) async throws -> [ImportItem] {
        if camera == nil || !sessionOpen { try await connect() }
        guard let camera, sessionOpen else { throw ImportError.noCamera("The camera went away.") }
        var out: [ImportItem] = []
        var seen = Set<ObjectIdentifier>()
        func add(_ f: ICCameraFile) {
            guard seen.insert(ObjectIdentifier(f)).inserted, let name = f.name, !name.isEmpty else { return }
            let id = "icc:\(f.ptpObjectHandle):\(name)"
            files[id] = f
            let date = f.exifCreationDate ?? f.creationDate ?? f.fileCreationDate
            out.append(ImportItem(id: id, name: name, size: f.fileSize > 0 ? Int(f.fileSize) : nil,
                                  captured: date.map { CaptureTime(date: $0) }, camera: cameraName))
        }
        for item in camera.mediaFiles ?? [] {
            guard let f = item as? ICCameraFile else { continue }
            add(f)
            // A RAF shot with a JPEG may hang off the JPEG instead of being listed on its own.
            if let raw = f.pairedRawImage { add(raw) }
        }
        emit("ImageCaptureCore lists \(out.count) files")
        return out
    }

    public func thumbnail(for item: ImportItem) async throws -> Data? {
        let f = try file(item)
        return try await request(timeout: .seconds(60), description: "reading a USB thumbnail") { reply in
            // A missing preview never stops the import.
            f.requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: 320]) { @Sendable data, error in
                reply(.success(error == nil ? data : nil))
            }
        }
    }

    public func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? {
        try SourceDownload.checkRange(offset: offset, length: length)
        let f = try file(item)
        return try await request(timeout: .seconds(60), description: "reading USB photo data") { reply in
            f.requestReadData(atOffset: off_t(offset), length: off_t(length)) { @Sendable data, error in
                reply(.success(error == nil ? data : nil))
            }
        }
    }

    public func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        let f = try file(item)
        let staged = try SourceDownload(destination: destination)
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: staged.directory,
            .saveAsFilename: staged.file.lastPathComponent,
            .overwrite: false,
            // Copy only: never let ImageCaptureCore remove the photo from the card after the download.
            .deleteAfterSuccessfulDownload: false,
        ]
        // Generous: 25 MB JPEGs / 50 MB RAFs at USB speeds take a second or two; a stuck request shouldn't hang forever.
        let limit = Duration.seconds(60 + (item.size ?? 0) / 1_000_000)
        let generation = devices.generation
        var transfer: Progress?
        let saved: String?
        do {
            let failure: String?
            (saved, failure) = try await request(timeout: limit, description: "downloading \(item.name) over USB") { reply in
                transfer = f.requestDownload(options: options) { @Sendable filename, error in
                    reply(.success((filename, error?.localizedDescription)))
                }
            }
            try checkSession(generation)
            if let failure { throw ImportError.incomplete("download of \(item.name) failed: \(failure)") }
        } catch {
            transfer?.cancel()
            throw error
        }
        let size = try staged.publish(savedAs: saved, expectedSize: item.size)
        progress(size, item.size)
        return size
    }

    public func close() async {
        guard !closing else { return }
        closing = true
        defer { closing = false }
        let wasOpen = closeRequired
        devices.invalidate()
        clearSession()
        guard let camera, wasOpen else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let once = OnceFlag()
            camera.requestCloseSession(options: [:]) { @Sendable _ in if once.claim() { cont.resume() } }
            Task {
                try? await Task.sleep(for: .seconds(5))
                if once.claim() { cont.resume() }
            }
        }
        emit("USB session closed")
    }

    // MARK: Internals

    private func checkSession(_ generation: UInt64) throws {
        guard camera != nil, generation == devices.generation else {
            throw ImportError.link("USB camera or session changed. Reopen and refresh the card listing.")
        }
    }

    private func request<T: Sendable>(
        timeout: Duration, description: String,
        start: (@escaping @Sendable (Result<T, CameraError>) -> Void) -> Void
    ) async throws -> T {
        let generation = devices.generation
        do {
            let value = try await devices.request(timeout: timeout, description: description, start: start)
            try checkSession(generation)
            return value
        } catch CameraError.timeout(let what) {
            throw ImportError.timeout(what)
        } catch let error as CameraError {
            throw ImportError.link(error.description)
        }
    }

    private func file(_ item: ImportItem) throws -> ICCameraFile {
        guard sessionOpen else { throw ImportError.link("Reopen and refresh the card listing.") }
        guard let f = files[item.id] else { throw ImportError.invalid("\(item.name) isn't on this camera's list") }
        return f
    }

    fileprivate func deviceAdded(_ device: ICDevice) {
        guard started, let found = device as? ICCameraDevice else { return }
        let name = found.name ?? "camera"
        guard FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: Int(found.usbVendorID), name: found.name) else {
            // Never import from an iPhone or another camera that happens to be plugged in.
            others.append(name)
            emit("ignoring \(name) (vendor 0x\(String(found.usbVendorID, radix: 16)))")
            return
        }
        if devices.add(found) { select(found) }
    }

    fileprivate func accepts(_ source: FileSourceProxy) -> Bool {
        started && (source === proxy || source === deviceProxy)
    }

    #if os(iOS)
    fileprivate func suspendOperations(_ suspended: Bool) {
        devices.suspended = suspended
        emit(suspended ? "browser suspending" : "browser resumed")
    }
    #endif

    private func attachDelegate(to device: ICCameraDevice) {
        let fresh = FileSourceProxy(owner: self)
        device.delegate = fresh
        deviceProxy = fresh
    }

    private func select(_ found: ICCameraDevice) {
        let name = found.name ?? "camera"
        camera = found
        cameraName = found.name
        attachDelegate(to: found)
        emit("found \(name) (vendor 0x\(String(found.usbVendorID, radix: 16)) product 0x\(String(found.usbProductID, radix: 16)))")
        deviceSignal.fireAll()
    }

    private func clearSession() {
        closeRequired = false
        sessionOpen = false
        catalogReady = false
        files.removeAll()
        deviceSignal.fireAll()
        readySignal.fireAll()
    }

    fileprivate func deviceRemoved(_ device: ICDevice) {
        guard let removed = device as? ICCameraDevice, devices.remove(removed, sessionOpen: sessionOpen) else { return }
        removalCount += 1
        emit("camera unplugged")
        if removed.delegate === deviceProxy { removed.delegate = nil }
        deviceProxy = nil
        camera = nil
        cameraName = nil
        clearSession()
        if let next = devices.selected { select(next) }
    }

    fileprivate func sessionClosed(_ device: ICDevice) {
        guard device === camera else { return }
        devices.invalidate()
        clearSession()
    }

    fileprivate func catalogComplete(_ device: ICDevice) {
        guard device === camera, !closing, closeRequired else { return }
        catalogReady = true
        readySignal.fireAll()
    }

    private func emit(_ s: String) { trace?("usb: " + s) }
}

private final class FileSourceProxy: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, @unchecked Sendable {
    weak var owner: ImageCaptureFileSource?

    init(owner: ImageCaptureFileSource) { self.owner = owner }

    private func hop(_ device: ICDevice, _ body: @escaping @MainActor (ImageCaptureFileSource, ICDevice) -> Void) {
        let box = UncheckedBox(device)
        let owner = owner
        ImageCaptureTransport.enqueueDelegateEvent {
            guard let owner, owner.accepts(self) else { return }
            body(owner, box.value)
        }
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

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) { hop(device) { $0.deviceAdded($1) } }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { hop(device) { $0.deviceRemoved($1) } }
    func didRemove(_ device: ICDevice) { hop(device) { $0.deviceRemoved($1) } }
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) { hop(device) { $0.sessionClosed($1) } }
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
#endif
