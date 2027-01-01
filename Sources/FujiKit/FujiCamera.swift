// Fujifilm camera session: read and write the C1–C7 custom-setting slots over PTP.
// Port of lib/fuji/camera.ts with identical write semantics:
//   select D18C → settle 100 ms → name (D18D) first → props in SlotEncoder.writeOrder, 20 ms apart →
//   DR step-down on rejection → optional D-Range Priority re-apply → read back every written prop + the name.
// Slot protocol from FilmKit's X100VI work; see docs/FUJIFILM-PROTOCOL.md §2.3-2.8.
import Foundation

public actor FujiCamera {
    /// Delays the camera needs. Tests pass `.immediate`.
    public struct Timing: Sendable {
        /// After selecting a slot (D18C is an edit cursor; FilmKit/ILFforever wait 50–100 ms).
        public var slotSettle: Duration
        /// Before each slot prop write (ctl0v0 spaces X100VI writes 20 ms apart).
        public var writeGap: Duration

        public init(slotSettle: Duration = .milliseconds(100), writeGap: Duration = .milliseconds(20)) {
            self.slotSettle = slotSettle
            self.writeGap = writeGap
        }

        public static let camera = Timing()
        public static let immediate = Timing(slotSettle: .zero, writeGap: .zero)
    }

    /// Outcome of one slot write (camera.ts returns `{ rejected, mismatched }`).
    public struct WriteReport: Sendable, Equatable {
        public var slot: Int
        public var name: String
        /// Props the camera accepted.
        public var written: [PropWrite]
        /// How many props we tried.
        public var attempted: Int
        /// Human notes for props the camera refused (or stepped down).
        public var rejected: [String]
        /// Props that answered OK but read back different ("didn't stick").
        public var mismatched: [String]
        /// The same problems in plain words for the app ("clarity skipped (…)", "highlight didn't stick"), in order:
        /// refusals first, then read-back differences. Empty when the write is clean.
        public var hints: [String] = []
        /// A missing PTP container is not an acknowledgement. These properties required readback.
        public var missingResponses: [UInt16] = []

        public var isClean: Bool { rejected.isEmpty && mismatched.isEmpty }

        /// camera.ts log line: `C3 "Warm Gold": 16/16 written · … · DIDN'T STICK: …`
        public var line: String {
            "C\(slot) \"\(name)\": \(written.count)/\(attempted) written"
                + (rejected.isEmpty ? "" : " · " + rejected.joined(separator: " · "))
                + (mismatched.isEmpty ? "" : " · DIDN'T STICK: " + mismatched.joined(separator: ", "))
        }
    }

    /// camera.ts `REJECT_HINT`.
    static let rejectHint: [UInt16: String] = [
        FujiProp.clarity: "clarity skipped (camera must be in single-shot drive mode)",
        FujiProp.highISONR: "high-ISO NR not stored in slots",
    ]

    /// Plain-language note for a prop the camera refused.
    static func refusalHint(_ id: UInt16) -> String {
        rejectHint[id] ?? "\(FujiProp.label(id)) refused by the camera"
    }

    /// Read-backs that mean the same as what we wrote: grain Off is written as 1 but an X100VI can read it back as
    /// 6 (Off-Small) or 7 (Off-Large) (docs/FUJIFILM-PROTOCOL.md §2.7: "accept 1/6/7 on read, write 1").
    /// The same holds for the live grain code D023 (docs/FUJIFILM-PROTOCOL.md §2.9).
    static func equivalentReadBack(_ written: PropWrite, _ read: Data) -> Bool {
        guard written.propID == FujiProp.grain || written.propID == LiveProps.grain.code, written.bytes == PTPPack.u16(1) else { return false }
        return read == PTPPack.u16(6) || read == PTPPack.u16(7)
    }

    /// Grain Off is written as 1 and reads back as 1, 6 (Off-Small), or 7 (Off-Large) depending on the last grain
    /// size written to the slot; writing 6 or 7 directly is refused (docs/FUJIFILM-PROTOCOL.md §2.7).
    static func isGrainOff(_ data: Data) -> Bool {
        data == PTPPack.u16(1) || data == PTPPack.u16(6) || data == PTPPack.u16(7)
    }

    /// True when two slot-property snapshots represent the same setting (byte-identical, or both Grain Off 1/6/7).
    static func samePropValue(_ id: UInt16, _ a: Data, _ b: Data) -> Bool {
        a == b || (id == FujiProp.grain && isGrainOff(a) && isGrainOff(b))
    }

    public let transport: any PTPTransport
    public let timing: Timing
    public private(set) var deviceInfo = PTPDeviceInfo()
    public private(set) var properties: Set<UInt16> = []
    public private(set) var isConnected = false
    /// Internal so the live-look orchestration (LiveControl.swift) logs through the same sink.
    let log: @Sendable (String) -> Void

    public var model: String { deviceInfo.model }
    public var firmware: String { deviceInfo.deviceVersion }
    /// D18C advertised, or (older bodies such as the X-T4) answering a read though unlisted.
    public var canEditSlots: Bool { properties.contains(FujiProp.slot) || slotCursorAnswered }
    private var slotCursorAnswered = false

    // Actor isolation ends at each await, but D18C is shared across the whole
    // transaction. A second operation must never retarget the first one's writes.
    private var cursorBusy = false
    // Qualification uses the immediately preceding bank read or slot readback.
    // Any intervening cursor operation or disconnect invalidates that observation.
    private var lastSlotRead: SlotSnapshot?
    // Owned by the active cursor transaction, reset before each content write sequence.
    private var missingSlotResponses: [UInt16]?
    private var connectGeneration: UInt64 = 0
    private struct Workflow {
        let owner = UUID()
        let generation: UInt64
        let identity: (String, String, String)
    }
    private var workflow: Workflow?
    private var independentOperations = 0

    // Pass the reservation explicitly. Tasks spawned by log or backup callbacks
    // must not inherit permission to operate the camera.
    func withExclusiveWorkflow<T: Sendable>(_ body: @Sendable (UUID) async throws -> T) async throws -> T {
        try requireAvailable()
        guard !cursorBusy, independentOperations == 0 else { throw Self.busy }
        let reservation = Workflow(generation: connectGeneration, identity: (model, firmware, deviceInfo.serialNumber))
        workflow = reservation
        lastSlotRead = nil
        defer { workflow = nil; lastSlotRead = nil }
        let result = try await body(reservation.owner)
        try requireAvailable(reservation.owner)
        return result
    }

    private static let busy = CameraError.invalid("A slot operation is already in progress.")

    private func requireAvailable(_ token: UUID? = nil) throws {
        guard workflow?.owner == token else { throw Self.busy }
        if let workflow {
            guard isConnected, workflow.generation == connectGeneration,
                  workflow.identity == (model, firmware, deviceInfo.serialNumber) else {
                throw CameraError.invalid("The camera or session changed during qualification.")
            }
        }
    }

    private func claimCursor(_ token: UUID? = nil) throws {
        try requireAvailable(token)
        guard !cursorBusy else { throw Self.busy }
        cursorBusy = true
        lastSlotRead = nil
    }

    public init(transport: any PTPTransport, timing: Timing = .camera, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.transport = transport
        self.timing = timing
        self.log = log
    }

    // MARK: Session

    /// Open the session and read GetDeviceInfo. Throws `CameraError.needsUSBMode` when the camera doesn't
    /// advertise slot editing (D18C), i.e. it isn't in USB RAW CONV./BACKUP RESTORE. Pass
    /// `requireSlotEditing: false` for read-only probes (`fuji info`) that must work on any body.
    public func connect(timeout: Duration = .seconds(30), requireSlotEditing: Bool = true) async throws {
        try claimCursor()
        defer { cursorBusy = false }
        connectGeneration += 1
        clearSession()
        try await transport.open(timeout: timeout)
        let info: PTPResult
        do {
            info = try await transport.command(PTP.Op.getDeviceInfo)
        } catch {
            // Found, but it won't talk PTP: card-reader (mass storage) mode looks like this.
            throw CameraError.needsUSBMode("GetDeviceInfo failed: \(error)")
        }
        guard info.isOK, let parsed = try? PTPDeviceInfo(parsing: info.data), !parsed.model.isEmpty else {
            throw CameraError.needsUSBMode("GetDeviceInfo returned an invalid or unsuccessful response")
        }
        deviceInfo = parsed
        properties = Set(parsed.properties)
        defer { if !isConnected { clearSession() } }
        if !properties.isEmpty && !properties.contains(FujiProp.slot) {
            // Older bodies (X-T4 2.12) leave the slot block out of GetDeviceInfo but answer for it. A readable slot
            // cursor (read only, nothing written) counts as slot editing. Only PTP refusal or a transport refusal
            // falls through; cancellation, disconnect, and timeout still propagate.
            do {
                if try await receiveProp(FujiProp.slot) != nil { slotCursorAnswered = true }
            } catch CameraError.transport {
                // ImageCaptureCore can reject an unadvertised prop at the transport layer; treat as unsupported.
            }
            if requireSlotEditing && !slotCursorAnswered {
                throw CameraError.needsUSBMode("\(model.isEmpty ? "Camera" : model) doesn't expose custom-slot editing over USB")
            }
        }
        isConnected = true
    }

    private func clearSession() {
        lastSlotRead = nil
        deviceInfo = PTPDeviceInfo()
        properties = []
        isConnected = false
        slotCursorAnswered = false
    }

    public func disconnect() async {
        // The nonthrowing API cannot signal busy. Leave the reserved session intact.
        guard workflow == nil else { return }
        independentOperations += 1
        defer { independentOperations -= 1 }
        clearSession()
        await transport.close()
    }

    // MARK: Props

    /// GetDevicePropValue. Nil when the camera refuses or sends no data (camera.ts `readProp`).
    public func readProp(_ id: UInt16) async throws -> RawProp? {
        try requireAvailable()
        independentOperations += 1
        defer { independentOperations -= 1 }
        return try await receiveProp(id)
    }

    private func receiveProp(_ id: UInt16) async throws -> RawProp? {
        let r = try await transport.command(PTP.Op.getDevicePropValue, [UInt32(id)])
        guard r.isOK, !r.data.isEmpty else { return nil }
        return RawProp(id: id, bytes: r.data)
    }

    /// SetDevicePropValue. True only for an explicit OK. A missing response leaves state uncertain.
    @discardableResult
    public func writeProp(_ id: UInt16, _ bytes: Data) async throws -> Bool {
        try claimCursor()
        defer { cursorBusy = false }
        return try await sendProp(id, bytes, requiresResponse: true)
    }

    private func sendProp(_ id: UInt16, _ bytes: Data, requiresResponse: Bool = false) async throws -> Bool {
        try await sendPropResult(id, bytes, requiresResponse: requiresResponse).isOK
    }

    private func sendPropResult(_ id: UInt16, _ bytes: Data, requiresResponse: Bool = false) async throws -> PTPResult {
        let r = try await transport.command(PTP.Op.setDevicePropValue, [UInt32(id)], sending: bytes)
        if r.responseMissing {
            if requiresResponse {
                throw CameraError.invalid("Missing PTP response for \(hex16(id)). Check the camera state before retrying.")
            }
            if id == FujiProp.name || FujiProp.slotBlock.contains(id) { missingSlotResponses?.append(id) }
            log("warning: no PTP response for \(hex16(id)). Verify by readback before claiming success.")
        }
        return r
    }

    /// Point the slot edit cursor at C1–C7, let it settle, and verify by reading D18C back.
    public func selectSlot(_ slot: Int) async throws {
        try claimCursor()
        defer { cursorBusy = false }
        try await moveCursor(slot)
    }

    private func moveCursor(_ slot: Int) async throws {
        guard (1...7).contains(slot) else { throw CameraError.invalid("Slot must be 1–7, got \(slot)") }
        guard try await sendProp(FujiProp.slot, PTPPack.u16(slot)) else {
            throw CameraError.refused("to select C\(slot)", code: PTP.Response.generalError)
        }
        try await confirmCursor(slot)
    }

    // One D18C read per selection, after settling and before any content access.
    private func confirmCursor(_ slot: Int) async throws {
        try await Task.sleep(for: timing.slotSettle)
        guard let cursor = try await receiveProp(FujiProp.slot), cursor.bytes.count == 2, let confirmed = cursor.intValue else {
            throw CameraError.invalid("Could not verify slot cursor D18C after selecting C\(slot). Nothing was written.")
        }
        guard confirmed == slot else {
            throw CameraError.refused("to select C\(slot) (camera stayed on C\(confirmed))", code: PTP.Response.generalError)
        }
    }

    // MARK: Slots

    /// Name + D18E…D1A4 of one slot (D1A5 is live state, never read as slot data).
    public func readSlot(_ slot: Int) async throws -> SlotSnapshot {
        try await readSlot(slot, owner: nil)
    }

    func readSlot(_ slot: Int, owner: UUID?) async throws -> SlotSnapshot {
        try claimCursor(owner)
        defer { cursorBusy = false }
        let result = try await snapshot(slot)
        lastSlotRead = result
        return result
    }

    private func snapshot(_ slot: Int) async throws -> SlotSnapshot {
        try await moveCursor(slot)
        return try await readSelected(slot)
    }

    private func readSelected(_ slot: Int) async throws -> SlotSnapshot {
        guard let nameProp = try await receiveProp(FujiProp.name) else {
            throw CameraError.invalid("Could not read C\(slot)'s name. Nothing was written.")
        }
        let name = try Self.requireSlotName(nameProp, slot: slot)
        var props: [RawProp] = []
        for id in FujiProp.slotBlock {
            if let p = try await receiveProp(id) { props.append(p) }
        }
        return SlotSnapshot(slot: slot, name: name, rawProps: props)
    }

    /// A slot's name as the camera reports it (D18D). A slot nobody has named holds an empty PTP string, which a body
    /// sends as a lone 0 or as one null character (01 00 00: an X-E5 on 1.12, issue #14). Both are "". nil means the
    /// bytes are not a name FujiKit can read.
    static func slotName(_ p: RawProp) -> String? {
        if let s = p.stringValue, !s.isEmpty { return s }
        let b = [UInt8](p.bytes)
        if b.allSatisfy({ $0 == 0 }) || b == [1, 0, 0] { return "" }
        return nil
    }

    /// A name FujiKit can't read can't be backed up, so it could not be put back: stop before anything is written.
    private static func requireSlotName(_ p: RawProp, slot: Int) throws -> String {
        guard let name = slotName(p) else {
            throw CameraError.invalid("C\(slot)'s name came back in a form FujiKit can't read (\(p.bytes.hexString)), so it could not be backed up. Nothing was written.")
        }
        return name
    }

    /// Every custom slot the body has, in order: C1–C7 on most bodies, fewer on some (`readExistingSlots`).
    public func readAll() async throws -> [SlotSnapshot] { try await readExistingSlots() }

    /// C1…Cn, where n is how many custom slots this body has (7 at most). A slot the camera won't select, or whose
    /// name it won't give, twice in a row, doesn't exist. Every slot above the first missing one must be missing too,
    /// and a body with a known count (`CameraCompatibility.knownSlotCounts`) must answer for all of them: anything else
    /// is a fault, not a smaller body, and throws. Only D18C is written (the edit cursor).
    public func readExistingSlots() async throws -> [SlotSnapshot] {
        try await readExistingSlots(owner: nil)
    }

    func readExistingSlots(owner: UUID?) async throws -> [SlotSnapshot] {
        try claimCursor(owner)
        defer { cursorBusy = false }
        var out: [SlotSnapshot] = []
        var missing: [Int] = []
        for s in 1...7 {
            var snap = try await readSlotIfPresent(s)
            if snap == nil { snap = try await readSlotIfPresent(s) } // one refusal is not enough to call a slot missing
            if let snap {
                guard missing.isEmpty else {
                    throw CameraError.invalid("C\(s) answered but C\(missing[0]) did not, so the camera's slots could not be read reliably. Nothing was written.")
                }
                out.append(snap)
            } else {
                missing.append(s)
            }
        }
        guard !out.isEmpty else { throw CameraError.invalid("Could not read C1's name. Nothing was written.") }
        if let known = CameraCompatibility.knownSlotCount(model: model), out.count != known {
            throw CameraError.invalid("Could not read C\(out.count + 1)'s name (\(model) has \(known) custom slots). Nothing was written.")
        }
        lastSlotRead = out.last
        return out
    }

    /// One slot, or nil when the camera refuses to select it or won't give its name.
    private func readSlotIfPresent(_ slot: Int) async throws -> SlotSnapshot? {
        guard try await sendProp(FujiProp.slot, PTPPack.u16(slot)) else { return nil }
        try await confirmCursor(slot)
        guard let nameProp = try await receiveProp(FujiProp.name) else { return nil }
        let name = try Self.requireSlotName(nameProp, slot: slot)
        var props: [RawProp] = []
        for id in FujiProp.slotBlock {
            if let p = try await receiveProp(id) { props.append(p) }
        }
        return SlotSnapshot(slot: slot, name: name, rawProps: props)
    }

    /// C1–C7 as a backup file (same JSON as `npm run cam backup`, with camera identity for same-camera restore).
    public func backup() async throws -> SlotBackup {
        let info = deviceInfo
        return SlotBackup(
            model: model,
            serial: info.serialNumber.isEmpty ? nil : info.serialNumber,
            firmware: info.deviceVersion.isEmpty ? nil : info.deviceVersion,
            slots: try await readAll()
        )
    }

    /// Write a recipe into a slot with the camera-safe name (`recipe.slotName`).
    @discardableResult
    public func writeSlot(_ slot: Int, recipe: Recipe, base: [RawProp]? = nil, verify: Bool = true, allowDRStepDown: Bool = true) async throws -> WriteReport {
        try requireAvailable()
        try recipe.validate(for: model)
        return try await writeSlot(slot, name: recipe.slotName, values: PresetValues(recipe: recipe), base: base, verify: verify, allowDRStepDown: allowDRStepDown)
    }

    /// camera.ts `writeSlot`: write a look into a slot in the camera's accepted order, then read every value back
    /// (a camera can answer OK and not apply). `base` is the slot's current props (read first when nil).
    /// `keepDrPriority` re-applies the slot's own D-Range Priority after the tones (used by `restore`).
    @discardableResult
    public func writeSlot(
        _ slot: Int, name: String, values: PresetValues, base: [RawProp]? = nil, verify: Bool = true,
        keepDrPriority: Bool = false, allowDRStepDown: Bool = true
    ) async throws -> WriteReport {
        try claimCursor()
        defer { cursorBusy = false }
        guard name.utf16.count < 255, !name.utf8.contains(0) else {
            throw CameraError.invalid("The slot name cannot be represented as a PTP string.")
        }
        return try await applySlot(slot, name: name, values: values, base: base, verify: verify,
                                   keepDrPriority: keepDrPriority, allowDRStepDown: allowDRStepDown)
    }

    // The published qualification sequence has no second property scan between
    // the snapshot and the next write. Reject stale input from this actor here.
    // Independent edits and restores still reread the destination on the wire.
    private func requireQualificationRead(_ expected: SlotSnapshot) throws {
        guard isConnected, lastSlotRead == expected, expected.isComplete(for: model) else {
            throw CameraError.invalid("Qualification needs a fresh, complete target slot read.")
        }
    }

    func writeQualification(_ before: SlotSnapshot, recipe: Recipe, owner: UUID) async throws -> WriteReport {
        try requireAvailable(owner)
        try requireQualificationRead(before)
        try before.requireLosslessRestore(for: model)
        try claimCursor(owner)
        defer { cursorBusy = false }
        try recipe.validate(for: model)
        return try await applySlot(before.slot, name: recipe.slotName, values: .init(recipe: recipe), base: before.rawProps)
    }

    func restoreQualification(_ saved: SlotSnapshot, checking expected: SlotSnapshot, owner: UUID) async throws -> [WriteReport] {
        try requireAvailable(owner)
        guard saved.slot == expected.slot else { throw CameraError.invalid("Unexpected qualification target.") }
        try requireQualificationRead(expected)
        try expected.requireLosslessRestore(for: model)
        return try await restore([saved], checking: nil, owner: owner)
    }

    // Compare the actual destination against the durable backup at the last
    // possible moment, including changes made between per-slot callbacks.
    package func writeChecked(_ before: SlotSnapshot, recipe: Recipe, allowDRStepDown: Bool = true) async throws -> WriteReport {
        try await writeChecked(before, recipe: recipe, extras: .init(), allowDRStepDown: allowDRStepDown)
    }

    func writeChecked(_ before: SlotSnapshot, recipe: Recipe, extras: SlotExtraSettings,
                      allowDRStepDown: Bool = true) async throws -> WriteReport {
        try requireAvailable()
        try recipe.validate(for: model)
        return try await writeChecked(before, name: recipe.slotName, values: .init(recipe: recipe),
                                      allowDRStepDown: allowDRStepDown, extras: extras)
    }

    func writeChecked(_ before: SlotSnapshot, name: String, values: PresetValues, allowDRStepDown: Bool = true,
                      extras: SlotExtraSettings = .init()) async throws -> WriteReport {
        try claimCursor()
        defer { cursorBusy = false }
        let writes = SlotEncoder.writes(for: values, base: before.rawProps, model: model, extras: extras)
        try before.requireLosslessRestore(for: model, covering: writes)
        guard name.utf16.count < 255, !name.utf8.contains(0) else {
            throw CameraError.invalid("Incomplete safety backup or invalid slot name.")
        }
        return try await applySlot(before.slot, name: name, values: values, base: before.rawProps,
                                   allowDRStepDown: allowDRStepDown, checking: before, extras: extras)
    }

    private func applySlot(
        _ slot: Int, name: String, values: PresetValues, base: [RawProp]?, verify: Bool = true,
        keepDrPriority: Bool = false, allowDRStepDown: Bool = true, checking before: SlotSnapshot? = nil,
        extras: SlotExtraSettings = .init(), restoring: Bool = false
    ) async throws -> WriteReport {
        guard values.isEncodable else { throw CameraError.invalid("Slot values exceed the camera's numeric limits.") }
        let baseProps: [RawProp]
        if let base { baseProps = base } else { baseProps = try await snapshot(slot).rawProps }
        var props = SlotEncoder.writes(for: values, base: baseProps, model: model, extras: extras)
        guard !props.isEmpty else { throw CameraError.invalid("No valid slot write plan.") }
        // Restore verifies both raw axes and recovers only differences below.
        // Do not introduce extra tint writes into the qualification sequence.
        if restoring { props.removeAll { FujiProp.monoTint.contains($0.propID) } }

        try await moveCursor(slot)
        if let before, try await readSelected(slot) != before {
            throw CameraError.invalid("C\(slot) changed after the backup. Review the camera before retrying.")
        }
        missingSlotResponses = []
        defer { missingSlotResponses = nil }
        // Name first: FilmKit (X100VI) and AlPeFe do this; AlPeFe saw corrupted names otherwise.
        guard try await sendProp(FujiProp.name, PTPPack.string(name)) else {
            throw CameraError.refused("the name for C\(slot)", code: PTP.Response.generalError)
        }
        var rejected: [String] = []
        var hints: [String] = []
        var written: [PropWrite] = []
        for p in props {
            try await Task.sleep(for: timing.writeGap)
            let response = try await sendPropResult(p.propID, p.bytes)
            if response.isOK {
                written.append(p)
                continue
            }
            // DR400/DR200 are refused when the camera's current ISO is below their minimum: step down.
            if p.propID == FujiProp.dynamicRange {
                guard allowDRStepDown else {
                    throw CameraError.refused("dynamic range (step-down disabled by strict approval)", code: PTP.Response.invalidDevicePropValue)
                }
                let b = [UInt8](p.bytes)
                let want = b.count >= 2 ? Int(LE.u16(b, 0)) : 0
                var ok = 0
                for v in [200, 100] where v < want {
                    if try await sendProp(FujiProp.dynamicRange, PTPPack.u16(v)) { ok = v; break }
                }
                if ok != 0 {
                    written.append(PropWrite(propID: FujiProp.dynamicRange, bytes: PTPPack.u16(ok)))
                    rejected.append("DR stepped down to DR\(ok) (camera ISO too low for more)")
                    hints.append("DR stepped down to DR\(ok) (camera ISO too low for more)")
                    continue
                }
            }
            rejected.append(Self.rejectHint[p.propID] ?? "\(hex16(p.propID))=\(p.bytes.hexString)")
            hints.append(Self.rejectHint[p.propID] ?? SlotDiagnostic.refusalHint(p.propID, response: response.code)
                         ?? Self.refusalHint(p.propID))
        }

        if keepDrPriority, let drp = baseProps.first(where: { $0.id == FujiProp.dRangePriority }), drp.bytes.hexString != "0000" {
            if try await sendProp(FujiProp.dRangePriority, drp.bytes) {
                // The slot's own value replaces the temporary Off, so the read-back below checks what the slot should hold.
                let own = PropWrite(propID: FujiProp.dRangePriority, bytes: drp.bytes)
                if let i = written.firstIndex(where: { $0.propID == FujiProp.dRangePriority }) { written[i] = own } else { written.append(own) }
                // On bodies that mask D190 under priority, DR100 was only the temporary write.
                if let savedDR = baseProps.first(where: { $0.id == FujiProp.dynamicRange })?.bytes,
                   savedDR == PTPPack.u16(0xffff),
                   let i = written.firstIndex(where: { $0.propID == FujiProp.dynamicRange }) {
                    written[i] = PropWrite(propID: FujiProp.dynamicRange, bytes: savedDR)
                }
            } else {
                rejected.append("\(hex16(FujiProp.dRangePriority))=\(drp.bytes.hexString) (the slot's own D-Range Priority)")
                hints.append("D-Range Priority could not be put back")
            }
        }

        var mismatched: [String] = []
        if verify || missingSlotResponses?.isEmpty == false {
            for p in written {
                guard let rb = try await receiveProp(p.propID) else {
                    mismatched.append("\(hex16(p.propID)) could not be read back")
                    hints.append("\(FujiProp.label(p.propID)) could not be verified")
                    continue
                }
                if rb.bytes != p.bytes, !Self.equivalentReadBack(p, rb.bytes) {
                    mismatched.append("\(hex16(p.propID)) wrote \(p.bytes.hexString) read \(rb.bytes.hexString)")
                    hints.append("\(FujiProp.label(p.propID)) didn't stick (camera kept a different value)")
                }
            }
            if let rbName = try await receiveProp(FujiProp.name) {
                let got = Self.slotName(rbName)
                if got != name {
                    let shown = got ?? rbName.bytes.hexString
                    mismatched.append("name wrote \"\(name)\" read \"\(shown)\"")
                    hints.append("name didn't stick (camera shows \"\(shown)\")")
                }
            } else {
                mismatched.append("name could not be read back")
                hints.append("name could not be verified")
            }
        }
        let report = WriteReport(
            slot: slot, name: name, written: written, attempted: props.count, rejected: rejected, mismatched: mismatched, hints: hints,
            missingResponses: missingSlotResponses ?? [])
        log(report.line)
        return report
    }

    /// Change only a slot's name (D18C select, D18D write, read back). The smallest possible slot write: used to make
    /// two settings files that differ in one known field (checksum experiments, docs/FUJIFILM-PROTOCOL.md §4.6). Returns (old, new name
    /// as read back).
    @discardableResult
    public func renameSlot(_ slot: Int, to name: String) async throws -> (old: String, now: String) {
        try await renameSlot(slot, to: name, checking: nil)
    }

    package func renameSlot(_ slot: Int, to name: String, checking before: SlotSnapshot?) async throws -> (old: String, now: String) {
        try claimCursor()
        defer { cursorBusy = false }
        guard !name.isEmpty, name.utf8.count <= 25, name.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw CameraError.invalid("slot name must be 1–25 plain ASCII characters")
        }
        try await moveCursor(slot)
        let old: String
        if let before {
            guard before.slot == slot, before.isComplete(for: model), try await readSelected(slot) == before else {
                throw CameraError.invalid("C\(slot) changed after the backup. Review the camera before retrying.")
            }
            old = before.name
        } else if let previous = try await receiveProp(FujiProp.name).flatMap(Self.slotName) {
            old = previous
        } else {
            throw CameraError.invalid("Could not read the previous name for C\(slot).")
        }
        guard try await sendProp(FujiProp.name, PTPPack.string(name)) else {
            throw CameraError.refused("the name for C\(slot)", code: PTP.Response.generalError)
        }
        guard let now = try await receiveProp(FujiProp.name).flatMap(Self.slotName), now == name else {
            throw CameraError.invalid("Could not verify the new name for C\(slot).")
        }
        log("C\(slot) name \"\(old)\" → \"\(now)\"")
        return (old, now)
    }

    /// Put a slot backup back, including saved color values hidden by a monochrome simulation.
    /// Verify every recorded property, not only the subset a recipe encoder writes.
    @discardableResult
    public func restore(_ slots: [SlotSnapshot]) async throws -> [WriteReport] {
        try await restore(slots, checking: nil)
    }

    package func restore(_ slots: [SlotSnapshot], checking fresh: [SlotSnapshot]?) async throws -> [WriteReport] {
        try await restore(slots, checking: fresh, owner: nil)
    }

    private func restore(_ slots: [SlotSnapshot], checking fresh: [SlotSnapshot]?, owner: UUID?) async throws -> [WriteReport] {
        try claimCursor(owner)
        defer { cursorBusy = false }
        try SlotBackup.validateTargets(slots.map(\.slot), protected: [])
        for slot in slots { try slot.requireLosslessRestore(for: model) }
        if let fresh {
            try SlotBackup.validateTargets(fresh.map(\.slot), protected: [])
            for target in slots {
                guard let current = fresh.first(where: { $0.slot == target.slot }) else {
                    throw CameraError.invalid("Incomplete safety backup.")
                }
                try current.requireUndoForRestore(of: target, model: model)
            }
        }
        var reports: [WriteReport] = []
        for s in slots {
            let props = s.rawProps
            var report = try await applySlot(s.slot, name: s.name, values: PresetValues(props: props), base: props, keepDrPriority: true,
                                             checking: fresh?.first(where: { $0.slot == s.slot }), restoring: true)
            // Hidden-value recovery can send more writes after applySlot returns.
            missingSlotResponses = []
            defer { missingSlotResponses = nil }
            if s.values.isMonochrome {
                try await restoreHiddenColor(s, report: &report)
            }
            for p in props {
                guard let got = try await receiveProp(p.id) else {
                    report.mismatched.append("\(hex16(p.id)) could not be read back after recovery")
                    report.hints.append("\(FujiProp.label(p.id)) could not be verified after recovery")
                    continue
                }
                let wanted = PropWrite(propID: p.id, bytes: p.bytes)
                if !Self.samePropValue(p.id, p.bytes, got.bytes) {
                    // Restore the saved tint even when a colour simulation hides it.
                    if FujiProp.monoTint.contains(p.id), try await restoreMonoTint(wanted, slot: s, report: &report) { continue }
                    // Nor the stored Kelvin number of a slot that is on another white balance.
                    if p.id == FujiProp.colorTemperature, try await restoreHiddenKelvin(wanted, slot: s, report: &report) { continue }
                    report.mismatched.append("\(hex16(p.id)) was not restored to its saved value")
                    report.hints.append("\(FujiProp.label(p.id)) was not fully restored")
                }
            }
            report.missingResponses += missingSlotResponses ?? []
            log("recovery: " + report.line)
            reports.append(report)
        }
        return reports
    }

    /// X100VI 1.10 hardware observation: chrome and WB shifts accept raw recovery while monochrome is active;
    /// saturation (D19F) is refused until a color simulation is selected. A temporary Provia selection lets us
    /// restore that saved value, then we return to the saved monochrome simulation. No image-quality/size writes.
    private func restoreHiddenColor(_ slot: SlotSnapshot, report: inout WriteReport) async throws {
        let saved = Dictionary(slot.rawProps.map { ($0.id, $0.bytes) }, uniquingKeysWith: { _, last in last })
        for id in [FujiProp.colorChrome, FujiProp.colorChromeFxBlue, FujiProp.wbShiftR, FujiProp.wbShiftB, FujiProp.color] {
            guard let bytes = saved[id], try await receiveProp(id)?.bytes != bytes else { continue }
            if id == FujiProp.color {
                guard let originalSim = saved[FujiProp.filmSimulation] else {
                    report.mismatched.append("saved film simulation missing; hidden color was not restored")
                    report.hints.append("The saved film simulation is missing, so color could not be restored")
                    continue
                }
                // Always attempt to put the original simulation back after a temporary selection, including
                // after a transport/readback failure. Any uncertainty remains an error for the caller.
                do {
                    let enabled = try await restoreRaw(PropWrite(propID: FujiProp.filmSimulation, bytes: PTPPack.u16(FujiFilmSim.provia)), report: &report)
                    if enabled {
                        _ = try await restoreRaw(PropWrite(propID: id, bytes: bytes), report: &report)
                    }
                } catch {
                    _ = try? await sendProp(FujiProp.filmSimulation, originalSim)
                    throw error
                }
                _ = try await restoreRaw(PropWrite(propID: FujiProp.filmSimulation, bytes: originalSim), report: &report)
            } else {
                _ = try await restoreRaw(PropWrite(propID: id, bytes: bytes), report: &report)
            }
        }
    }

    /// X100VI 1.10 hardware observation (2026-12-02): a slot keeps its MONOCHROMATIC COLOR values when it holds a
    /// colour simulation, and a restore that doesn't write them leaves the old tint behind. Write the saved value
    /// directly; if the camera won't take it under a colour simulation, select Acros for the write and return to the
    /// saved simulation, as `restoreHiddenColor` does the other way round. True when the saved value reads back.
    private func restoreMonoTint(_ p: PropWrite, slot: SlotSnapshot, report: inout WriteReport) async throws -> Bool {
        report.attempted += 1
        try await Task.sleep(for: timing.writeGap)
        if try await sendProp(p.propID, p.bytes), try await receiveProp(p.propID)?.bytes == p.bytes {
            report.written.append(p)
            return true
        }
        report.attempted -= 1
        guard !slot.values.isMonochrome,
              let originalSim = slot.rawProps.first(where: { $0.id == FujiProp.filmSimulation })?.bytes else { return false }
        var restored = false
        do {
            if try await restoreRaw(PropWrite(propID: FujiProp.filmSimulation, bytes: PTPPack.u16(FujiFilmSim.acros)), report: &report) {
                restored = try await restoreRaw(p, report: &report)
            }
        } catch {
            _ = try? await sendProp(FujiProp.filmSimulation, originalSim)
            throw error
        }
        let back = try await restoreRaw(PropWrite(propID: FujiProp.filmSimulation, bytes: originalSim), report: &report)
        return restored && back
    }

    /// X100VI 1.10 hardware observation (2026-12-02): every slot reports a Kelvin number, whatever its white balance,
    /// and the look writer only sends it for a Kelvin white balance. Write the saved number directly; if the camera
    /// won't take it, select the Kelvin white balance for the write and return to the saved one. A white-balance
    /// shift is never written here, so no shift table entry moves. True when the saved number reads back.
    private func restoreHiddenKelvin(_ p: PropWrite, slot: SlotSnapshot, report: inout WriteReport) async throws -> Bool {
        report.attempted += 1
        try await Task.sleep(for: timing.writeGap)
        if try await sendProp(p.propID, p.bytes), try await receiveProp(p.propID)?.bytes == p.bytes {
            report.written.append(p)
            return true
        }
        report.attempted -= 1
        guard slot.values.whiteBalance != FujiWB.colorTemp,
              let originalWB = slot.rawProps.first(where: { $0.id == FujiProp.whiteBalance })?.bytes else { return false }
        var restored = false
        do {
            if try await restoreRaw(PropWrite(propID: FujiProp.whiteBalance, bytes: PTPPack.u16(FujiWB.colorTemp)), report: &report) {
                restored = try await restoreRaw(p, report: &report)
            }
        } catch {
            _ = try? await sendProp(FujiProp.whiteBalance, originalWB)
            throw error
        }
        let back = try await restoreRaw(PropWrite(propID: FujiProp.whiteBalance, bytes: originalWB), report: &report)
        return restored && back
    }

    private func restoreRaw(_ p: PropWrite, report: inout WriteReport) async throws -> Bool {
        report.attempted += 1
        try await Task.sleep(for: timing.writeGap)
        guard try await sendProp(p.propID, p.bytes) else {
            report.rejected.append("\(hex16(p.propID)) recovery refused")
            report.hints.append("\(FujiProp.label(p.propID)) could not be restored")
            return false
        }
        report.written.append(p)
        guard try await receiveProp(p.propID)?.bytes == p.bytes else {
            report.mismatched.append("\(hex16(p.propID)) recovery could not be verified")
            report.hints.append("\(FujiProp.label(p.propID)) could not be verified after recovery")
            return false
        }
        return true
    }

    // MARK: Whole-camera settings file (FUJIFILMX-BACKUP), the same file the camera sends over Bluetooth

    public static let settingsMagic = Data("FUJIFILMX-BACKUP".utf8)

    /// Download the settings backup: object handle 0, format 0x5000 (libfuji fuji_usb.c:173-241).
    public func getSettingsFile() async throws -> Data {
        try requireAvailable()
        independentOperations += 1
        defer { independentOperations -= 1 }
        let info = try await transport.command(PTP.Op.getObjectInfo, [0])
        guard info.isOK else { throw CameraError.refused("GetObjectInfo(0)", code: info.code) }
        let obj = try await transport.command(PTP.Op.getObject, [0], timeout: .seconds(60))
        guard obj.isOK else { throw CameraError.refused("GetObject(0)", code: obj.code) }
        return obj.data
    }

    /// The 1076-byte ObjectInfo the camera accepts for a settings restore (helios fuji_settings.py:111-121;
    /// libfuji's 1088 bytes gets 0x200F).
    public static func settingsObjectInfo(fileLength: Int) -> Data {
        var oi = Data(count: 1076)
        oi.replaceSubrange(0..<4, with: PTPPack.u32(0)) // StorageID
        oi.replaceSubrange(4..<6, with: PTPPack.u16(0x5000)) // ObjectFormat
        oi.replaceSubrange(6..<8, with: PTPPack.u16(0)) // ProtectionStatus
        oi.replaceSubrange(8..<12, with: PTPPack.u32(UInt32(truncatingIfNeeded: fileLength))) // ObjectCompressedSize
        return oi
    }

    package static func restoreHeader(_ file: Data) throws -> SettingsFileHeader {
        guard file.count <= 100_000 else { throw CameraError.invalid("Backup file is suspiciously large") }
        let header = SettingsFileHeader(file)
        guard header.magicOK else { throw CameraError.invalid("Not a FUJIFILMX-BACKUP file") }
        guard header.lengthConsistent, header.payloadStart >= 0xA8, header.payloadLength > 0,
              BackupIdentity(model: header.model, serial: header.serial).hasCameraIdentity else {
            throw CameraError.invalid("Missing camera identity or invalid settings payload bounds.")
        }
        return header
    }

    /// Restore a settings backup. Overwrites EVERY camera setting, not one slot. Must be the first operation after a
    /// power cycle in RAW CONV./BACKUP RESTORE mode; power-cycle afterwards.
    public func putSettingsFile(_ file: Data) async throws {
        try claimCursor()
        defer { cursorBusy = false }
        let header = try Self.restoreHeader(file)
        guard isConnected, !model.isEmpty, header.model == model else {
            throw CameraError.invalid("The settings file must match the connected camera model.")
        }
        let r1 = try await transport.command(PTP.Op.sendObjectInfo, [0, 0], sending: Self.settingsObjectInfo(fileLength: file.count))
        guard !r1.responseMissing else { throw CameraError.invalid("Missing SendObjectInfo response. Settings were not sent.") }
        guard r1.isOK else { throw CameraError.refused("SendObjectInfo", code: r1.code) }
        let r2 = try await transport.command(PTP.Op.sendObject, [], sending: file, timeout: .seconds(60))
        guard !r2.responseMissing else {
            throw CameraError.invalid("Settings were sent but the response is missing. Power-cycle and inspect the camera before retrying.")
        }
        guard r2.isOK else {
            throw CameraError.refused(
                "SendObject (0x200F = bad checksum, or not a clean session: power-cycle and make restore the first thing you do)",
                code: r2.code)
        }
        log("restored \(file.count)-byte settings file — power-cycle the camera so every setting takes effect")
    }

    // MARK: Live (C0) props: the current shooting state, no slot cursor (docs/FUJIFILM-PROTOCOL.md §2.9)

    /// GetDevicePropValue for each code, in order (duplicates dropped). Only 0x1015 goes out: nothing is written and
    /// the slot cursor (D18C) doesn't move. A refusal is collected with its response code; a transport error on one
    /// code (ImageCaptureCore refusing an unadvertised prop) is collected too. A timeout or an unplug still throws.
    public func readLive(_ codes: [UInt16]) async throws -> LiveReadResult {
        try requireAvailable()
        independentOperations += 1
        defer { independentOperations -= 1 }
        var seen = Set<UInt16>()
        var result = LiveReadResult(order: codes.filter { seen.insert($0).inserted })
        for c in result.order {
            do {
                let r = try await transport.command(PTP.Op.getDevicePropValue, [UInt32(c)])
                if r.isOK && !r.data.isEmpty { result.values[c] = r.data } else { result.refused[c] = r.code }
            } catch CameraError.transport(let why) {
                result.failed[c] = why
            }
        }
        return result
    }

    /// SetDevicePropValue on live look codes, each read back right after its write. Never writes D18C/D18D (no slot
    /// steps). Only `LiveLook.writableCodes` are accepted; anything else throws before a single command goes out.
    /// DR refused (ISO below the DR's floor) steps down 400 → 200 → 100, as `writeSlot` does.
    public func writeLive(_ writes: [PropWrite]) async throws -> LiveWriteReport {
        try requireAvailable()
        independentOperations += 1
        defer { independentOperations -= 1 }
        let foreign = writes.filter { !LiveLook.writableCodes.contains($0.propID) }
        guard foreign.isEmpty else {
            throw CameraError.invalid("not a live look code, refusing to write: " + foreign.map { LiveHex.code($0.propID) }.joined(separator: " "))
        }
        var entries: [LiveWriteEntry] = []
        for w in writes {
            try await Task.sleep(for: timing.writeGap)
            var r = try await transport.command(PTP.Op.setDevicePropValue, [UInt32(w.propID)], sending: w.bytes)
            if r.responseMissing { log("warning: no PTP response for \(LiveHex.code(w.propID)); assuming OK, read-back will check") }
            var landed: Data? = r.isOK ? w.bytes : nil
            var note: String?
            if !r.isOK, w.propID == LiveProps.dynamicRange.code, let want = try? LiveCodec.decode(w.bytes, as: .uint16),
               [200, 400, 800].contains(want) {
                let first = r.code
                for v in [400, 200, 100] where v < want {
                    let r2 = try await transport.command(PTP.Op.setDevicePropValue, [UInt32(w.propID)], sending: PTPPack.u16(v))
                    if r2.isOK {
                        landed = PTPPack.u16(v)
                        note = "DR stepped down to DR\(v): DR\(want) refused (\(PTP.Response.name(first))), camera ISO too low for it"
                        r = r2
                        break
                    }
                }
            }
            var readBack: Data?
            if landed != nil {
                let rb = try await transport.command(PTP.Op.getDevicePropValue, [UInt32(w.propID)])
                if rb.isOK && !rb.data.isEmpty { readBack = rb.data }
            }
            entries.append(LiveWriteEntry(code: w.propID, sent: w.bytes, landed: landed, response: r.code, readBack: readBack, note: note))
        }
        let report = LiveWriteReport(entries: entries)
        if !writes.isEmpty { log(report.line) }
        return report
    }

    // MARK: Extras

    /// PC connection mode (D16E): 5 tether, 6 RAW CONV./BACKUP RESTORE, 8 webcam. Nil if unreadable.
    public func usbMode() async throws -> Int? {
        try await readProp(FujiProp.usbMode)?.intValue
    }
}
