// In-camera RAW re-rendering: hand the X100VI one of its own RAFs, change only the RAW-conversion profile (D185), and
// get back a JPEG made by the camera's own processor. Never touches C1–C7.
//
// Wire sequence ported from FilmKit (https://github.com/eggricesoy/filmkit, MIT, Copyright (c) 2026 eggricesoy),
// src/ptp/session.ts:484-700 (`sendRaf`, `getProfile`, `setProfile`, `triggerConversion`, `waitForResult`), which runs
// on an X100VI; it agrees with libfuji lib/fuji_usb.c:330-400 (MIT):
//
//   900C SendObjectInfo [0,0,0]  ObjectInfo{format 0xF802, size = RAF bytes, "FUP_FILE.dat"}
//   900D SendObject2    []       the whole RAF
//   1015 GetDevicePropValue D185 → base profile (cached)
//   ── per look ──
//   1016 SetDevicePropValue D185 = patched profile (same length)
//   1016 SetDevicePropValue D183 = u16 0 or 1 (0 = preview conversion, 1 = full conversion; no other value is
//        known to be used)
//   1007 GetObjectHandles [0xFFFFFFFF,0,0] until a new handle appears (30 s cap)
//   1009 GetObject (or 100A GetThumb for a fast preview)
//   100B DeleteObject only for a validated full JPEG with one unambiguous new handle in confirmed RAW mode.
//
// Differences from FilmKit, on purpose: we wait for a handle that wasn't there before the trigger (FilmKit takes the
// first handle, which would return a stale object or the RAF itself if the camera listed it); a timeout is reported as
// a wedge with power-cycle instructions (rawji __main__.py:419-424 observes that retrying makes it worse).
import Foundation
import ImageIO

public enum RawConvError: Error, LocalizedError, CustomStringConvertible, Equatable, Sendable {
    case notRAF(String)
    case wrongModel(raf: String, camera: String)
    case badProfile(String)
    case noRafLoaded
    case profileSizeChanged(expected: Int, got: Int)
    case invalidSettings(String)
    case refused(String, code: UInt16, hint: String)
    /// The camera stopped answering mid-render. It needs a power cycle.
    case wedged(String)

    public var description: String {
        switch self {
        case .notRAF(let why): "Not a Fujifilm RAF: \(why)"
        case .wrongModel(let raf, let cam):
            "This RAF was shot on a \(raf), but the camera is a \(cam). The camera only converts its own model's RAFs."
        case .badProfile(let why): "The camera's RAW-conversion profile (D185) looks wrong: \(why)"
        case .noRafLoaded: "No RAF is loaded in the camera yet (loadRaf first)."
        case .profileSizeChanged(let e, let g): "Patched profile is \(g) bytes; the camera's is \(e). Refusing to send it."
        case .invalidSettings(let why): "Invalid render settings: \(why)"
        case .refused(let what, let code, let hint):
            "The camera refused \(what) (\(PTP.Response.name(code)))." + (hint.isEmpty ? "" : " \(hint)")
        case .wedged(let what):
            "The camera stopped answering while \(what). It has probably wedged: switch it OFF, wait 3 seconds, switch it ON "
                + "(it stays in USB RAW CONV./BACKUP RESTORE), then run again. Retrying without the power cycle makes it worse."
        }
    }

    public var isWedge: Bool { if case .wedged = self { true } else { false } }
    public var errorDescription: String? { description }
}

/// What the camera handed back.
public enum RenderedImageKind: String, Codable, Sendable {
    case jpeg, heif, tiff, unknown

    public init(sniffing d: Data) {
        let b = [UInt8](d.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { self = .jpeg; return }
        if b.count >= 12, b[4...7] == [0x66, 0x74, 0x79, 0x70] { self = .heif; return }   // "ftyp"
        if b.count >= 4, b[0...3] == [0x49, 0x49, 0x2A, 0x00] || b[0...3] == [0x4D, 0x4D, 0x00, 0x2A] { self = .tiff; return }
        self = .unknown
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .heif: "heif"
        case .tiff: "tif"
        case .unknown: "bin"
        }
    }
}

/// RAF identification and structural checks before upload.
public enum RAFHeader {
    public static let magic = Data("FUJIFILMCCD-RAW".utf8)

    /// Camera model at 0x1C (32 bytes, NUL-padded), e.g. "X100VI". Nil if this isn't a RAF.
    public static func model(_ d: Data) -> String? {
        guard d.count >= 0x3C, d.prefix(magic.count) == magic else { return nil }
        let raw = [UInt8](d[d.startIndex + 0x1C ..< d.startIndex + 0x3C]).prefix { $0 != 0 }
        return String(decoding: raw, as: UTF8.self)
    }

    /// The simulated camera creates a header followed by zero filler, with no sensor image.
    /// Keep those fixtures off physical devices even if someone moves or renames a sample.
    static func hasPayload(_ data: Data) -> Bool {
        // As in browser/src/raw-image.ts, require the three big-endian section
        // descriptors (preview, metadata, sensor data) to fit in the source.
        // This rejects filler and truncation. It cannot authenticate a photograph.
        guard data.count >= 108, data.count <= Int(UInt32.max), data.prefix(16) == magic + Data([32]) else { return false }
        let header = Array(data.prefix(108))
        func field(_ offset: Int) -> Int {
            header[offset ..< offset + 4].reduce(0) { ($0 << 8) | Int($1) }
        }
        var next = 108
        for index in [84, 92, 100] {
            let offset = field(index), size = field(index + 4)
            guard offset >= next, size >= 4, offset <= data.count, size <= data.count - offset else { return false }
            if index == 84, !data.dropFirst(offset).starts(with: [0xff, 0xd8]) { return false }
            next = offset + size
        }
        return true
    }

    /// The RAF's embedded JPEG (offset/length big-endian u32 at 0x54/0x58). Used by the rehearsal fake only.
    public static func embeddedJPEG(_ d: Data) -> Data? {
        guard d.count >= 0x5C, d.prefix(magic.count) == magic else { return nil }
        let b = [UInt8](d[d.startIndex + 0x54 ..< d.startIndex + 0x5C])
        let off = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
        let len = Int(b[4]) << 24 | Int(b[5]) << 16 | Int(b[6]) << 8 | Int(b[7])
        guard off > 0, len > 0, off + len <= d.count else { return nil }
        let jpg = d[d.startIndex + off ..< d.startIndex + off + len]
        return jpg.prefix(2) == Data([0xFF, 0xD8]) ? Data(jpg) : nil
    }
}

/// Pixel size from a JPEG's SOF marker (no decoding).
public enum JPEGSize {
    public static func of(_ d: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](d)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { i += 1; continue }
            let m = b[i + 1]
            if m == 0xFF { i += 1; continue }
            if m == 0xD8 || m == 0x01 || (0xD0...0xD7).contains(m) { i += 2; continue }
            let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
            if (0xC0...0xCF).contains(m) && m != 0xC4 && m != 0xC8 && m != 0xCC {
                let h = Int(b[i + 5]) << 8 | Int(b[i + 6])
                let w = Int(b[i + 7]) << 8 | Int(b[i + 8])
                return (w, h)
            }
            if m == 0xDA { return nil }
            i += 2 + len
        }
        return nil
    }
}

public actor FujiRawConverter {
    public struct Timing: Sendable {
        /// Between GetObjectHandles polls (FilmKit 1 s, rawji 50 ms).
        public var pollInterval: Duration
        /// Longest wait for a render to appear (FilmKit and rawji: 30 s).
        public var renderTimeout: Duration
        /// The RAF upload (40–50 MB; ~2–4 s at the ~22 MB/s measured over ImageCaptureCore).
        public var uploadTimeout: Duration
        /// Downloading one rendered JPEG.
        public var downloadTimeout: Duration
        /// Everything else.
        public var commandTimeout: Duration

        public init(pollInterval: Duration = .milliseconds(100), renderTimeout: Duration = .seconds(30),
                    uploadTimeout: Duration = .seconds(180), downloadTimeout: Duration = .seconds(60),
                    commandTimeout: Duration = .seconds(10)) {
            self.pollInterval = pollInterval
            self.renderTimeout = renderTimeout
            self.uploadTimeout = uploadTimeout
            self.downloadTimeout = downloadTimeout
            self.commandTimeout = commandTimeout
        }

        public static let camera = Timing()
    }

    /// The value written to D183 (UINT16) to start a conversion.
    public enum StartValue: Int, Codable, Sendable, CaseIterable {
        /// Preview conversion. Renders at the shot's own size; FilmKit and libfuji use it.
        case zero = 0
        /// Full conversion. Honours the D185 image size (index 3): L 3:2 = 7728 px, M 3:2 = 5472, S 3:2 = 3888.
        case one = 1
    }

    public enum Op {
        public static let getObjectHandles: UInt16 = 0x1007
        public static let getObject: UInt16 = 0x1009
        public static let getThumb: UInt16 = 0x100A
        public static let deleteObject: UInt16 = 0x100B
        public static let sendObjectInfo: UInt16 = 0x900C
        public static let sendObject2: UInt16 = 0x900D
    }

    public enum Prop {
        public static let startConversion: UInt16 = 0xD183
        public static let profile: UInt16 = 0xD185
    }

    public struct CameraInfo: Codable, Sendable, Equatable {
        public var model: String
        public var firmware: String
        public var usbMode: Int?
        /// D186/D187 identity strings (`<Model>_<fw>`), when readable.
        public var identity: [String: String]
        /// RAW-conversion ops/props DeviceInfo didn't list (macOS forwards unlisted codes anyway; iOS refuses them).
        public var notAdvertised: [String]

        enum CodingKeys: String, CodingKey {
            case model, firmware, usbMode = "usb_mode", identity, notAdvertised = "not_advertised"
        }
    }

    /// One timed step.
    public struct Step: Codable, Sendable, Equatable {
        public var name: String
        public var ms: Double
        public var bytes: Int?
        /// For polls: how many GetObjectHandles calls.
        public var count: Int?

        public init(name: String, ms: Double, bytes: Int? = nil, count: Int? = nil) {
            self.name = name
            self.ms = ms
            self.bytes = bytes
            self.count = count
        }

        /// "upload 2.31s 36.1MB (15.6 MB/s)".
        public var line: String {
            var s = "\(name) " + (ms >= 1000 ? String(format: "%.2fs", ms / 1000) : String(format: "%.0fms", ms))
            if let bytes {
                s += String(format: " %.1fMB", Double(bytes) / 1_048_576)
                if ms > 50 { s += String(format: " (%.1f MB/s)", Double(bytes) / 1_048_576 / (ms / 1000)) }
            }
            if let count { s += " (\(count) polls)" }
            return s
        }
    }

    public struct LoadResult: Sendable {
        public var rafBytes: Int
        public var rafModel: String
        public var profile: D185Profile
        public var steps: [Step]
    }

    public struct RenderResult: Sendable {
        public var data: Data
        public var kind: RenderedImageKind
        public var handle: UInt32
        /// True when the bytes came from GetThumb (small preview, still rendered by the camera).
        public var thumbnail: Bool
        public var steps: [Step]
        public var totalMs: Double
        /// Handles that were already listed before the trigger (logged; never downloaded or deleted).
        public var staleHandles: [UInt32]

        /// The image was retrieved, but the camera did not confirm removal of its temporary object.
        /// Preserve the result, inspect the camera and reconnect before any further operation.
        public let cleanupUnconfirmed: Bool
    }

    public let transport: any PTPTransport
    public let timing: Timing
    private let log: @Sendable (String) -> Void
    public private(set) var deviceInfo = PTPDeviceInfo()
    public private(set) var baseProfile: D185Profile?
    public private(set) var rafModel: String?
    private var session: UInt64 = 0
    private var confirmedRawMode = false
    // Sticky for a shared lease. The session must retire even when
    // the app consumes a result or catches an error before returning to its owner.
    private(set) var hadUncertainOutcome = false
    private var lastProfileRefusal: RawConvError?
    private var busy = false

    /// Do not infer retry safety from display text or from the response code
    /// alone. Only the converter knows if the refusal preceded the trigger.
    package func safelyRejectedProfile(_ error: any Error) -> Bool {
        guard let lastProfileRefusal, confirmedRawMode, !hadUncertainOutcome else { return false }
        return (error as? RawConvError) == lastProfileRefusal
    }

    public init(transport: any PTPTransport, timing: Timing = .camera, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.transport = transport
        self.timing = timing
        self.log = log
    }

    // MARK: Session

    /// Open the session, read DeviceInfo and the USB mode. Throws `CameraError.needsUSBMode` unless the camera is in
    /// USB RAW CONV./BACKUP RESTORE (D16E = 6). Missing RAW-conversion codes in DeviceInfo are reported, not fatal.
    @discardableResult
    public func connect(timeout: Duration = .seconds(30)) async throws -> CameraInfo {
        guard !hadUncertainOutcome else {
            throw CameraError.disconnected("Uncertain RAW result. Close the session and inspect the camera before starting a fresh session.")
        }
        guard !busy else { throw CameraError.invalid("A RAW conversion or upload is already in progress.") }
        busy = true
        defer { busy = false }
        confirmedRawMode = false
        baseProfile = nil
        rafModel = nil
        deviceInfo = PTPDeviceInfo()
        let opening = session
        try Task.checkCancellation()
        try await transport.open(timeout: timeout)
        guard session == opening else { throw CancellationError() }
        let info: PTPResult
        do {
            info = try await checked("reading camera identity", retryBusyRead: true) {
                try await transport.command(PTP.Op.getDeviceInfo, timeout: timing.commandTimeout)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CameraError.needsUSBMode("GetDeviceInfo failed: \(error)")
        }
        guard info.isOK, !info.responseMissing, let parsed = try? PTPDeviceInfo(parsing: info.data),
              !parsed.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CameraError.needsUSBMode("Cannot identify the camera for RAW conversion.")
        }
        deviceInfo = parsed
        let reply = try await checked("reading USB mode (D16E)", retryBusyRead: true) {
            try await transport.command(PTP.Op.getDevicePropValue, [UInt32(FujiProp.usbMode)], timeout: timing.commandTimeout)
        }
        guard reply.isOK, !reply.responseMissing, reply.data.count == 2 else {
            throw CameraError.needsUSBMode("Cannot confirm USB mode. Select USB RAW CONV./BACKUP RESTORE and reconnect.")
        }
        let mode = Int(LE.u16([UInt8](reply.data), 0))
        if mode != 6 {
            let label = [5: "USB TETHER SHOOTING", 8: "webcam"][mode] ?? "mode \(mode)"
            throw CameraError.needsUSBMode("the camera is in \(label); RAW conversion needs USB RAW CONV./BACKUP RESTORE")
        }
        var identity: [String: String] = [:]
        for id in [FujiProp.tetherCondition, FujiProp.compatibilityCode] {
            guard session == opening else { throw CancellationError() }
            let r = try await transport.command(PTP.Op.getDevicePropValue, [UInt32(id)], timeout: timing.commandTimeout)
            guard r.code != PTP.Response.sessionNotOpen else { throw CameraError.disconnected("USB session ended.") }
            if r.isOK, !r.responseMissing, !r.data.isEmpty {
                identity[String(format: "%04X", id)] = RawProp(id: id, bytes: r.data).stringValue ?? r.data.hexString
            }
        }
        var missing: [String] = []
        if !deviceInfo.operations.isEmpty {
            for op in [Op.sendObjectInfo, Op.sendObject2] where !deviceInfo.operations.contains(op) {
                missing.append(String(format: "op %04X", op))
            }
        }
        if !deviceInfo.properties.isEmpty {
            for p in [Prop.startConversion, Prop.profile] where !deviceInfo.properties.contains(p) {
                missing.append(String(format: "prop %04X", p))
            }
        }
        if !missing.isEmpty { log("DeviceInfo doesn't list \(missing.joined(separator: ", ")); trying anyway (macOS forwards unlisted codes)") }
        try Task.checkCancellation()
        guard session == opening else { throw CancellationError() }
        confirmedRawMode = true
        return CameraInfo(model: deviceInfo.model, firmware: deviceInfo.deviceVersion, usbMode: mode, identity: identity,
                          notAdvertised: missing)
    }

    public func disconnect() async {
        session &+= 1
        invalidateUpload()
        await transport.close()
        // Wrapper close() is deliberately a no-op. Its owner must retire the
        // entire lease, even when a client explicitly calls disconnect().
        if !(transport is any USBTransportWrapper) { hadUncertainOutcome = false }
    }

    // After an ambiguous transfer a late result could be attributed to a different RAF.
    // Require a new session and a fresh upload before accepting another conversion.
    private func invalidateUpload() {
        confirmedRawMode = false
        baseProfile = nil
        rafModel = nil
    }

    private func uncertainTransfer() {
        hadUncertainOutcome = true
        invalidateUpload()
    }

    private func confirmMode() async throws {
        let reply = try await checked("checking USB mode (D16E)", retryBusyRead: true) {
            try await transport.command(PTP.Op.getDevicePropValue, [UInt32(FujiProp.usbMode)], timeout: timing.commandTimeout)
        }
        guard reply.isOK, !reply.responseMissing, reply.data == PTPPack.u16(6) else {
            throw CameraError.needsUSBMode("Cannot reconfirm RAW mode. Stop and reconnect.")
        }
    }

    // MARK: RAF upload

    /// The ObjectInfo FilmKit sends before the RAF (session.ts:489-511): 82 bytes.
    public static func rafObjectInfo(size: Int) -> Data {
        var d = Data()
        d.appendLE32(0)                                       // StorageID
        d.appendLE16(0xF802)                                  // ObjectFormat: must be 0xF802 for a RAF
        d.appendLE16(0)                                       // ProtectionStatus
        d.appendLE32(UInt32(truncatingIfNeeded: size))        // CompressedSize
        d.appendLE16(0)                                       // ThumbFormat
        for _ in 0..<7 { d.appendLE32(0) }                    // ThumbSize, ThumbW, ThumbH, ImageW, ImageH, BitDepth, Parent
        d.appendLE16(0)                                       // AssociationType
        d.appendLE32(0)                                       // AssociationDesc
        d.appendLE32(0)                                       // SequenceNumber
        d.append(PTPPack.string("FUP_FILE.dat"))              // Filename
        d.append(contentsOf: [0, 0, 0])                       // CaptureDate, ModificationDate, Keywords (empty)
        return d
    }

    // Changing the selection immediately revokes the previous shot, including when
    // reading the new file fails. A competing request must not disturb an active render.
    private func beginSelection() throws {
        guard !busy else { throw CameraError.invalid("A RAW conversion or upload is already in progress.") }
        baseProfile = nil
        rafModel = nil
        try Task.checkCancellation()
    }

    public func loadRaf(url: URL) async throws -> LoadResult {
        try beginSelection()
        let t = ContinuousClock.now
        let data = try Data(contentsOf: url)
        let readMs = Self.ms(since: t)
        var r = try await upload(data: data)
        r.steps.insert(Step(name: "read file", ms: readMs, bytes: data.count), at: 0)
        return r
    }

    /// Upload a RAF (900C + 900D) and read the base profile. Call once per photo; then `render` as many looks as you like.
    public func loadRaf(data: Data) async throws -> LoadResult {
        try beginSelection()
        return try await upload(data: data)
    }

    private func upload(data: Data) async throws -> LoadResult {
        busy = true
        defer { busy = false }
        guard confirmedRawMode else { throw CameraError.needsUSBMode("Connect in USB RAW CONV./BACKUP RESTORE before uploading a RAF.") }
        guard let model = RAFHeader.model(data), !model.isEmpty else { throw RawConvError.notRAF("no FUJIFILMCCD-RAW header") }
        if data.count > Int(UInt32.max) || (transport.requiresRAFPayload && !RAFHeader.hasPayload(data)) {
            throw RawConvError.notRAF("Missing, overlapping or truncated RAF sections. Use an original camera file. Synthetic fixtures require a SimulatedRAWTransport. Nothing was uploaded.")
        }
        let cam = deviceInfo.model
        if cam.uppercased() != model.uppercased() {
            throw RawConvError.wrongModel(raf: model, camera: cam)
        }
        var steps: [Step] = []
        defer { if baseProfile == nil { uncertainTransfer() } }
        try await confirmMode()

        var t = ContinuousClock.now
        let r1 = try await checked("SendObjectInfo (900C)") {
            try await transport.command(Op.sendObjectInfo, [0, 0, 0], sending: Self.rafObjectInfo(size: data.count), timeout: timing.commandTimeout)
        }
        steps.append(Step(name: "object info", ms: Self.ms(since: t)))
        try requireOK(r1, "the RAF's object info (900C)", hint: "Is the camera in USB RAW CONV./BACKUP RESTORE?")

        t = ContinuousClock.now
        let r2 = try await checked("uploading the RAF (900D)") {
            try await transport.command(Op.sendObject2, [], sending: data, timeout: timing.uploadTimeout)
        }
        steps.append(Step(name: "upload", ms: Self.ms(since: t), bytes: data.count))
        try requireOK(r2, "the RAF upload (900D)", hint: r2.code == PTP.Response.generalError ? "0x2002 often means a RAF from another camera model." : "")

        t = ContinuousClock.now
        let profile = try await readProfile()
        steps.append(Step(name: "read profile", ms: Self.ms(since: t), bytes: profile.bytes.count))
        baseProfile = profile
        rafModel = model
        return LoadResult(rafBytes: data.count, rafModel: model, profile: profile, steps: steps)
    }

    /// The base profile for the loaded RAF (cached after `loadRaf`; `refresh` reads it again).
    public func getProfile(refresh: Bool = false) async throws -> D185Profile {
        if !refresh, let baseProfile { return baseProfile }
        guard rafModel != nil else { throw RawConvError.noRafLoaded }
        guard !busy else { throw CameraError.invalid("A RAW conversion or upload is already in progress.") }
        busy = true
        defer { busy = false }
        do {
            let p = try await readProfile()
            if baseProfile == nil { baseProfile = p }
            return p
        } catch {
            uncertainTransfer()
            throw error
        }
    }

    private func readProfile() async throws -> D185Profile {
        let r = try await checked("reading the profile (D185)", retryBusyRead: true) {
            try await transport.command(PTP.Op.getDevicePropValue, [UInt32(Prop.profile)], timeout: timing.commandTimeout)
        }
        try requireOK(r, "to give its RAW-conversion profile (D185)", hint: "The camera only answers once a RAF is loaded.")
        guard !r.data.isEmpty else { throw RawConvError.badProfile("empty; is a RAF loaded?") }
        return try D185Profile(r.data)
    }

    // MARK: Render

    /// Patch the base profile with `settings` and render. Returns the image and what was changed.
    /// Pass `layout: .recommended` for the full exposure and white-balance map. The default
    /// preserves existing FilmKit renders. A requested field must fit the loaded profile.
    /// Pass `beforeCleanup` to validate and persist the downloaded bytes. Throw to leave the object on the camera.
    public func render(
        _ settings: RenderSettings, layout: D185Layout = .filmKit, start: StartValue = .zero, thumbnail: Bool = false,
        beforeCleanup: (@Sendable (Data) throws -> Void)? = nil
    ) async throws -> (RenderResult, D185Patch.Result) {
        guard let base = baseProfile else { throw RawConvError.noRafLoaded }
        let patch = try base.applying(settings, layout: layout)
        let result = try await render(profile: patch.profile, start: start, thumbnail: thumbnail, beforeCleanup: beforeCleanup)
        return (result, patch)
    }

    /// Render with exactly this profile (e.g. the base, unchanged, for the fidelity test).
    /// The callback runs before any cleanup attempt. Only a complete, full-object JPEG in confirmed RAW mode
    /// is eligible for cleanup. A thumbnail alone cannot establish the type of the underlying object.
    public func render(
        profile: D185Profile, start: StartValue = .zero, thumbnail: Bool = false,
        beforeCleanup: (@Sendable (Data) throws -> Void)? = nil
    ) async throws -> RenderResult {
        try await renderForExport(profile: profile, start: start, thumbnail: thumbnail) { data, _ in
            try beforeCleanup?(data)
        }
    }

    /// Pass the actual download kind to the CLI, including GetThumb fallback.
    package func renderForExport(
        profile: D185Profile, start: StartValue, thumbnail: Bool,
        persist: @Sendable (Data, Bool) throws -> Void
    ) async throws -> RenderResult {
        // Actor isolation alone does not prevent another render entering while we await a USB transaction.
        guard !busy else { throw CameraError.invalid("A RAW conversion or upload is already in progress.") }
        busy = true
        defer { busy = false }
        lastProfileRefusal = nil
        guard let base = baseProfile else { throw RawConvError.noRafLoaded }
        guard profile.bytes.count == base.bytes.count else {
            throw RawConvError.profileSizeChanged(expected: base.bytes.count, got: profile.bytes.count)
        }
        // Parameter zero is in the reserved IOP string area. Equal total lengths
        // alone cannot establish a matching processor, header or field layout.
        let headerEnd = base.paramsOffset + 4
        guard profile.bytes.prefix(headerEnd) == base.bytes.prefix(headerEnd) else {
            throw RawConvError.badProfile("The profile header differs from the loaded RAF. Patch its own base profile.")
        }
        var outstanding = true
        defer { if outstanding { uncertainTransfer() } }
        try await confirmMode()
        let t0 = ContinuousClock.now
        var steps: [Step] = []

        var t = ContinuousClock.now
        let stale = try await handles("listing objects before the render")
        let baseline = Set(stale)
        if !stale.isEmpty { log("objects already listed before the render (ignored): \(stale.map { String(format: "0x%08X", $0) })") }

        let r1 = try await checked("sending the profile (D185)") {
            try await transport.command(PTP.Op.setDevicePropValue, [UInt32(Prop.profile)], sending: profile.bytes, timeout: timing.commandTimeout)
        }
        steps.append(Step(name: "set profile", ms: Self.ms(since: t)))
        // A definite refusal occurred before the trigger. Nothing can arrive late.
        if !r1.isOK && !r1.responseMissing && r1.code != PTP.Response.sessionNotOpen {
            let hint = r1.code == PTP.Response.invalidDevicePropValue
                ? "A value in the patch is one the camera won't take (see the changes in renders.json)." : ""
            let refusal = RawConvError.refused("the RAW-conversion profile (D185)", code: r1.code, hint: hint)
            lastProfileRefusal = refusal
            outstanding = false
            throw refusal
        }
        try requireOK(r1, "the RAW-conversion profile (D185)", hint: "")

        t = ContinuousClock.now
        let r2 = try await checked("starting the conversion (D183)") {
            try await transport.command(PTP.Op.setDevicePropValue, [UInt32(Prop.startConversion)], sending: PTPPack.u16(start.rawValue), timeout: timing.commandTimeout)
        }
        steps.append(Step(name: "start", ms: Self.ms(since: t)))
        try requireOK(r2, "to start the conversion (D183 = \(start.rawValue))", hint: "")

        t = ContinuousClock.now
        var polls = 0
        var handle: UInt32?
        let deadline = ContinuousClock.now + timing.renderTimeout
        while handle == nil {
            polls += 1
            let now = Set(try await handles("waiting for the render"))
            let added = now.subtracting(baseline)
            guard baseline.isSubset(of: now), added.count <= 1 else {
                throw CameraError.invalid("The camera object list changed unexpectedly. Cannot identify a unique render.")
            }
            handle = added.first
            if handle != nil { break }
            if ContinuousClock.now >= deadline {
                throw RawConvError.wedged("waiting for the render (nothing after \(timing.renderTimeout), \(polls) polls)")
            }
            try await Task.sleep(for: timing.pollInterval)
        }
        guard let handle else { throw RawConvError.wedged("waiting for the render") }
        steps.append(Step(name: "wait", ms: Self.ms(since: t), count: polls))

        t = ContinuousClock.now
        var data = Data()
        var usedThumb = false
        if thumbnail {
            let th = try await checked("downloading the thumbnail (GetThumb)", retryBusyRead: true) {
                try await transport.command(Op.getThumb, [handle], timeout: timing.downloadTimeout)
            }
            guard !th.responseMissing, th.code != PTP.Response.sessionNotOpen else {
                throw CameraError.disconnected("No confirmed thumbnail response. No object was deleted.")
            }
            if th.isOK, !th.data.isEmpty {
                data = th.data
                usedThumb = true
            } else {
                log("GetThumb refused (\(PTP.Response.name(th.code))); downloading the full render")
            }
        }
        if data.isEmpty {
            let obj = try await checked("downloading the render (GetObject)", retryBusyRead: true) {
                try await transport.command(Op.getObject, [handle], timeout: timing.downloadTimeout)
            }
            try requireOK(obj, "to hand over the render (GetObject)", hint: "")
            data = obj.data
        }
        steps.append(Step(name: usedThumb ? "thumb" : "download", ms: Self.ms(since: t), bytes: data.count))

        let kind = RenderedImageKind(sniffing: data)
        guard kind != .unknown, kind != .jpeg || Self.isCompleteJPEG(data) else {
            throw CameraError.invalid("Empty, incomplete or unrecognized RAW conversion result. No object was deleted.")
        }
        try Task.checkCancellation()
        // A local save error leaves a known, finished object on the camera.
        // A subsequent render can safely exclude that handle from its baseline.
        outstanding = false
        try persist(data, usedThumb)

        var cleanupUnconfirmed = false
        if confirmedRawMode, !usedThumb, kind == .jpeg {
            outstanding = true
            t = ContinuousClock.now
            // Persistence can be slow. Refuse cleanup if the camera's object set changed in the meantime.
            try await confirmMode()
            let current = Set(try await handles("verifying the render before cleanup"))
            guard current == baseline.union([handle]), confirmedRawMode else {
                throw CameraError.invalid("Camera objects changed before cleanup. No object was deleted.")
            }
            try Task.checkCancellation()
            let active = session
            let deletion = try? await transport.command(Op.deleteObject, [handle], timeout: timing.commandTimeout)
            let confirmed = session == active && confirmedRawMode && deletion?.isOK == true && deletion?.responseMissing == false
            cleanupUnconfirmed = !confirmed
            outstanding = cleanupUnconfirmed
            if !confirmed { log("Temporary render cleanup was not confirmed.") }
            steps.append(Step(name: confirmed ? "delete" : "delete unconfirmed", ms: Self.ms(since: t)))
        } else {
            log("Leaving the camera object in place. Cleanup requires a full JPEG in confirmed RAW mode.")
        }
        return RenderResult(data: data, kind: kind, handle: handle, thumbnail: usedThumb,
                            steps: steps, totalMs: Self.ms(since: t0), staleHandles: stale, cleanupUnconfirmed: cleanupUnconfirmed)
    }

    // MARK: Helpers

    /// GetObjectHandles(all storages, any format, any parent): u32 count + u32 handles.
    private func handles(_ what: String) async throws -> [UInt32] {
        let r = try await checked(what, retryBusyRead: true) {
            try await transport.command(Op.getObjectHandles, [0xFFFF_FFFF, 0, 0], timeout: timing.commandTimeout)
        }
        try requireOK(r, "to list objects (GetObjectHandles)", hint: "")
        let b = [UInt8](r.data)
        guard b.count >= 4, (b.count - 4).isMultiple(of: 4), Int(LE.u32(b, 0)) == (b.count - 4) / 4 else {
            throw CameraError.invalid("Incomplete or malformed object list. Cannot identify a render.")
        }
        let list = stride(from: 4, to: b.count, by: 4).map { LE.u32(b, $0) }
        // 0xffffffff can mean all objects in DeleteObject. Never pass a reserved or ambiguous handle.
        guard !list.contains(0), !list.contains(UInt32.max), Set(list).count == list.count else {
            throw CameraError.invalid("Reserved or duplicate camera object handle. Cannot identify a render.")
        }
        return list
    }

    private static func isCompleteJPEG(_ data: Data) -> Bool {
        guard data.suffix(2) == Data([0xff, 0xd9]), let size = JPEGSize.of(data),
              size.width > 0, size.height > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { return false }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 16] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options) != nil
            && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    private func requireOK(_ r: PTPResult, _ what: String, hint: String) throws {
        guard !r.responseMissing else { throw CameraError.invalid("Missing PTP response for \(what). Stopping RAW conversion.") }
        guard r.isOK else { throw RawConvError.refused(what, code: r.code, hint: hint) }
    }

    /// A busy reply on an idempotent read can be retried. Never replay an upload, profile write,
    /// start trigger, deletion or a command whose response was lost. Stop if disconnect intervenes.
    private func checked(_ what: String, retryBusyRead: Bool = false,
                         _ body: () async throws -> PTPResult) async throws -> PTPResult {
        let active = session
        do {
            var retries = 0
            while true {
                try Task.checkCancellation()
                guard session == active else { throw CancellationError() }
                let result = try await body()
                guard session == active else { throw CancellationError() }
                if result.code == PTP.Response.sessionNotOpen { throw CameraError.disconnected("USB session ended.") }
                guard retryBusyRead, !result.responseMissing, result.code == PTP.Response.deviceBusy,
                      retries < 3 else { return result }
                retries += 1
                log("Camera busy while \(what). Retrying read (\(retries)/3).")
                try await Task.sleep(for: .milliseconds(150 * retries))
            }
        } catch let e as CameraError {
            if case .timeout = e { throw RawConvError.wedged(what) }
            throw e
        }
    }

    static func ms(since start: ContinuousClock.Instant) -> Double { ms(start, until: .now) }

    static func ms(_ a: ContinuousClock.Instant, until b: ContinuousClock.Instant) -> Double {
        let d = b - a
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}
