import Foundation
import Testing
@testable import FujiKit

@Suite("USB discovery and ImageCapture lifecycle")
struct WaveAUSBTests {
    @Test func vendorOverridesName() {
        #expect(FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: 0x04CB, name: nil))
        #expect(FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: 0x04CB, name: "Camera"))
        for id in [-1, 1, 0x054C, 0x05AC] {
            #expect(!FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: id, name: "FUJIFILM X100VI"))
        }
    }

    @Test func zeroVendorFallback() {
        for name in ["my FujiFilm camera", " X100VI ", "X-T30 III", "x-h2s", "X-S10", "X-E5", "X-M5",
                     "X-Pro3", "X-A7", "GFX 50R", "gfx100rf", "FinePix X20", "Camera X100V"] {
            #expect(FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: name), "\(name)")
        }
        #expect(!FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: nil))
        for name in ["", "   \n", "DSC-RX100", "RX100", "ABCX100VI", "Camera", "Instax Mini", "iPhone", "My iPad",
                     "iPod FUJIFILM", "Apple X100", "Nikon Z 8", "Sony X100", "Canon EOS", "FUJIFILM iPhone"] {
            #expect(!FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: name), "\(name)")
        }
        for prefix in ["DSC-", "ILCE-", "ZV-", "Sony", "Canon", "EOS", "Nikon", "Z ", "Lumix", "Leica",
                       "Ricoh", "GR ", "OM-", "Olympus", "Pentax", "Hasselblad", "GoPro", "DJI", "Insta360"] {
            #expect(!FujiUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: prefix + " FUJIFILM"), "\(prefix)")
        }
    }

    @Test @MainActor func authorizationRequiresDiscoveryAndRunsOffMain() async throws {
        let devices = USBDeviceLifecycle<NSObject>(), camera = NSObject()
        let log = EventLog()
        await #expect(throws: CameraError.self) {
            try await devices.authorize(camera, timeout: .seconds(2), status: {
                log.append("before discovery")
                return .needsPrompt
            }) { _ in Issue.record("Prompt before discovery") }
        }
        #expect(devices.add(camera))
        try await devices.authorize(camera, timeout: .seconds(2), status: {
            log.append(Thread.isMainThread ? "main" : "worker")
            return .allowed
        }) { _ in Issue.record("Already authorized") }
        await #expect(throws: CameraError.notAuthorized) {
            try await devices.authorize(camera, timeout: .seconds(2), status: { .denied }) { _ in
                Issue.record("Denied status must not prompt")
            }
        }
        await #expect(throws: CameraError.notAuthorized) {
            try await devices.authorize(camera, timeout: .seconds(2), status: { .needsPrompt }) { reply in
                log.append("denied")
                reply(false)
            }
        }
        try await devices.authorize(camera, timeout: .seconds(2), status: { .needsPrompt }) { reply in
            log.append("allowed")
            reply(true)
        }
        #expect(log.all == ["worker", "denied", "allowed"])
    }

    @Test @MainActor func stalledStatusAndPromptTimeOut() async throws {
        let devices = USBDeviceLifecycle<NSObject>(), camera = NSObject()
        #expect(devices.add(camera))
        let blocked = DispatchSemaphore(value: 0)
        defer { blocked.signal() }
        let timeout = CameraError.timeout("authorizing camera access")
        await #expect(throws: timeout) {
            try await devices.authorize(camera, timeout: .milliseconds(40), status: {
                _ = blocked.wait(timeout: .now() + 2)
                return .needsPrompt
            }) { _ in Issue.record("Late status must not prompt") }
        }
        blocked.signal()
        await #expect(throws: timeout) {
            try await devices.authorize(camera, timeout: .milliseconds(40), status: { .needsPrompt }) { _ in }
        }
        #expect(!devices.requestPending)
        try await devices.authorize(camera, timeout: .seconds(2), status: { .allowed }) { _ in }
    }

    @Test @MainActor func suspensionAndDisconnect() async throws {
        let devices = USBDeviceLifecycle<NSObject>(), camera = NSObject(), other = NSObject()
        let events = EventLog()
        devices.unexpectedDisconnect = { events.append("removed") }
        #expect(devices.add(camera))
        #expect(!devices.add(other))
        #expect(!devices.remove(other, sessionOpen: true))
        devices.suspended = true
        await #expect(throws: CameraError.self) {
            try await devices.authorize(camera, timeout: .seconds(1), status: {
                events.append("unexpected access")
                return .allowed
            }) { _ in }
        }
        devices.suspended = false
        await #expect(throws: CameraError.self) {
            try await devices.authorize(camera, timeout: .seconds(1), status: { .needsPrompt }) { reply in
                #expect(devices.remove(camera))
                reply(true)
            }
        }
        #expect(events.all.isEmpty)
        #expect(devices.add(camera))
        #expect(devices.remove(camera, sessionOpen: true))
        #expect(!devices.remove(camera, sessionOpen: true))
        #expect(events.all == ["removed"])
    }
}

/// An in-memory transport with a catalog option and a standard USB object interface.
private actor WaveADevice: CatalogOpeningTransport, SimulatedRAWTransport {
    private let mode: PTPResult
    private let raw = FakeRawConvCamera()
    private let card = FakeUSBCard(files: [.init(handle: 7, name: "DSCF0007.JPG", data: Data([1, 2, 3]), date: "")])
    private(set) var opens: [Duration?] = []
    private(set) var closes = 0
    private(set) var ops: [UInt16] = []
    private(set) var sentData = false
    private(set) var hasOpenSession = false

    init(_ mode: PTPResult = PTPResult(code: PTP.Response.ok, data: PTPPack.u16(6))) {
        self.mode = mode
    }

    func open(timeout: Duration) { open(timeout: timeout, catalogTimeout: nil) }
    func open(timeout: Duration, catalogTimeout: Duration?) {
        opens.append(catalogTimeout)
        hasOpenSession = true
    }
    func unplug() { hasOpenSession = false }
    func close() { closes += 1; hasOpenSession = false }

    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        ops.append(op)
        if dataOut != nil { sentData = true }
        if op == PTP.Op.getDeviceInfo, mode.data != PTPPack.u16(6) {
            var info = PTPDeviceInfo()
            info.manufacturer = "FUJIFILM"
            info.model = "X100VI"
            info.operations = [PTP.Op.getObjectHandles, PTP.Op.getObjectInfo, PTP.Op.getPartialObject]
            return PTPResult(code: PTP.Response.ok, data: info.encoded())
        }
        if op == PTP.Op.getDevicePropValue, params == [UInt32(FujiProp.usbMode)] { return mode }
        if op == PTP.Op.getObjectHandles || op == PTP.Op.getObjectInfo || op == PTP.Op.getPartialObject {
            return try await card.transact(op, params: params, dataOut: dataOut, timeout: timeout)
        }
        return try await raw.transact(op, params: params, dataOut: dataOut, timeout: timeout)
    }
}

@Suite("One browser for probing, validation and card access")
struct WaveASharedSessionTests {
    @Test func localValidationKeepsTheOpenSession() async throws {
        let wire = WaveADevice(), session = SharedCameraSession(transport: wire, slotTiming: .immediate)
        await #expect(throws: CameraError.self) {
            try await session.withSlots { link in
                _ = try await link.writeSlot(8, recipe: .testLook()) { _ in Issue.record("Invalid slot") }
            }
        }
        await #expect(throws: RawConvError.wrongModel(raf: "X-T5", camera: "X100VI")) {
            try await session.withRAW { converter, _ in
                _ = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF(model: "X-T5"))
            }
        }
        for error in [RawConvError.invalidSettings("bad setting"), .notRAF("bad file")] {
            await #expect(throws: error) {
                try await session.withRAW { _, _ in throw error }
            }
        }
        let model = try await session.withSlots { await $0.deviceInfo?.model }
        #expect(model == "X100VI")
        #expect(await wire.opens == [nil])
        #expect(await wire.closes == 0)
        #expect(await !wire.sentData)
        await session.close()
        #expect(await wire.closes == 1)
    }

    @Test func validationAfterWireActivityIsTerminal() async throws {
        let wire = WaveADevice(), session = SharedCameraSession(transport: wire)
        let invalid = CameraError.invalid("unconfirmed upload")
        await #expect(throws: invalid) {
            try await session.withRAW { converter, _ in
                _ = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
                throw invalid
            }
        }
        #expect(await wire.sentData)
        #expect(await wire.closes == 1)
        await #expect(throws: SharedCameraSessionError.closed) { try await session.identifyMode() }
    }

    @Test func queuedProbeSurvivesInvalidInput() async throws {
        let wire = WaveADevice(), session = SharedCameraSession(transport: wire)
        let ready = SessionGate(), release = SessionGate()
        let invalid = CameraError.invalid("Missing target")
        let first = Task {
            try await session.withSlots { _ in
                await ready.signal()
                await release.wait()
                throw invalid
            }
        }
        await ready.wait()
        let next = Task { try await session.identifyMode() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await session.queuedCount == 0 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(await session.queuedCount == 1)
        await release.signal()
        await #expect(throws: invalid) { try await first.value }
        #expect(try await next.value.usbMode == .rawConversion)
        #expect(await wire.opens == [nil])
        await session.close()
    }

    @Test func fourSlotReaderDoesNotEnableWrites() async throws {
        let wire = FakePTPCamera(firmware: "9.99")
        await wire.configure { f in
            f.model = "X-S20"
            f.slotCount = 4
        }
        let session = SharedCameraSession(transport: wire, slotTiming: .immediate)
        let bank = try await session.withSlots { try await $0.readSlots() }
        #expect(bank.slots.map(\.slot) == [1, 2, 3, 4])
        await #expect(throws: CameraError.self) {
            try await session.withSlots { link in
                try await link.writeSlot(4, recipe: .testLook()) { _ in Issue.record("Unverified firmware") }
            }
        }
        #expect(await wire.writes.allSatisfy { $0.propID == FujiProp.slot })
        #expect(await !wire.closed)
        await session.close()
    }

    @Test func cancelledClientIsTerminal() async {
        let wire = WaveADevice(), session = SharedCameraSession(transport: wire)
        await #expect(throws: CancellationError.self) {
            try await session.withSlots { _ in throw CancellationError() }
        }
        #expect(await wire.closes == 1)
    }

    @Test func unplugDuringValidationIsTerminal() async {
        let wire = WaveADevice(), session = SharedCameraSession(transport: wire)
        let invalid = CameraError.invalid("Bad recipe")
        await #expect(throws: invalid) {
            try await session.withSlots { _ in
                await wire.unplug()
                throw invalid
            }
        }
        #expect(await wire.closes == 1)
        await #expect(throws: SharedCameraSessionError.closed) { try await session.identifyMode() }
    }

    @Test func wrongReaderModeDoesNotCostTheRawSession() async throws {
        let wire = WaveADevice(), session = SharedCameraSession(transport: wire)
        await #expect(throws: CameraError.self) {
            try await session.withCardReader { _ in Issue.record("No card access in RAW mode") }
        }
        let model = try await session.withRAW { _, info in info.model }
        #expect(model == "X100VI")
        #expect(await wire.opens == [.zero])
        #expect(await !wire.ops.contains(PTP.Op.getObjectHandles))
        await session.close()
    }

    @Test func probeUsesTwoReadsAndNoCatalogWait() async throws {
        for (code, expected) in [(5, USBMode.tether), (6, .rawConversion), (8, .webcam), (37, .unknown), (0, .cardReader)] {
            let wire = WaveADevice(PTPResult(code: PTP.Response.ok, data: PTPPack.u16(code)))
            let session = SharedCameraSession(transport: wire)
            let probe = try await session.identifyMode()
            #expect(probe.deviceInfo.model == "X100VI")
            #expect(probe.usbMode == expected)
            #expect(probe.usbModeCode == UInt16(code))
            #expect(await wire.opens == [.zero])
            #expect(await wire.ops == [PTP.Op.getDeviceInfo, PTP.Op.getDevicePropValue])
            #expect(await !wire.sentData)
            #expect(await wire.closes == 0)
            await session.close()
        }
    }

    @Test func unconfirmedModeNeverImpliesCardAccess() async throws {
        for reply in [PTPResult(code: PTP.Response.ok, data: Data([0])),
                      PTPResult(code: PTP.Response.ok, data: PTPPack.u16(0), responseMissing: true),
                      PTPResult(code: PTP.Response.deviceBusy, data: PTPPack.u16(6))] {
            let wire = WaveADevice(reply), session = SharedCameraSession(transport: wire)
            let probe = try await session.identifyMode()
            #expect(probe.usbMode == .unknown && probe.usbModeCode == nil)
            await #expect(throws: CameraError.self) {
                try await session.withCardReader { _ in Issue.record("Unexpected card access") }
            }
            #expect(await !wire.ops.contains(PTP.Op.getObjectHandles))
            await session.close()
        }
    }

    @Test func cardReadsShareTheOpenAndExpireOnReturn() async throws {
        let wire = WaveADevice(PTPResult(code: PTP.Response.devicePropNotSupported))
        let session = SharedCameraSession(transport: wire)
        let probe = try await session.identifyMode()
        #expect(probe.usbMode == .cardReader && probe.usbModeCode == nil)
        let (source, item) = try await session.withCardReader { source in
            #expect(source.route == .usb)
            #expect(await source.layout == .standard)
            let items = try await source.list(hint: .init())
            let item = try #require(items.first)
            #expect(item.name == "DSCF0007.JPG")
            let data = try await source.read(item, offset: 1, length: 2)
            #expect(data == Data([2, 3]))
            await source.close()
            return (source, item)
        }
        let ops = await wire.ops
        #expect(ops.allSatisfy { ReadOnlyPTP.readOps.contains($0) })
        #expect(ops.suffix(3) == [PTP.Op.getObjectHandles, PTP.Op.getObjectInfo, PTP.Op.getPartialObject])
        #expect(await !wire.sentData)
        await #expect(throws: SharedCameraSessionError.expiredClient) {
            try await source.read(item, offset: 0, length: 1)
        }
        #expect(await wire.ops == ops)
        #expect(await wire.opens == [.zero])
        #expect(await wire.closes == 0)
        await session.close()
        #expect(await wire.closes == 1)
    }
}

@Suite("Extended slot writes and semantic readback")
struct WaveASlotTests {
    private let mono = Recipe(name: "Noir", filmSim: .acros)
    private let tint = [RawProp(id: FujiProp.monoWarmCool, bytes: PTPPack.i16(20)),
                        RawProp(id: FujiProp.monoMagentaGreen, bytes: PTPPack.i16(-30))]

    @Test func clearsRecordedTintAndHonorsExplicitZero() {
        let neutral = [PropWrite(propID: FujiProp.monoWarmCool, bytes: PTPPack.i16(0)),
                       PropWrite(propID: FujiProp.monoMagentaGreen, bytes: PTPPack.i16(0))]
        let writes = SlotEncoder.writes(for: mono, base: tint, model: "X100VI")
        #expect(Array(writes.dropFirst().prefix(2)) == neutral)
        #expect(!writes.contains { FujiProp.colorOnly.contains($0.propID) })
        let explicit = SlotEncoder.writes(for: mono, extras: .init(monoWC: 0, monoMG: 0))
        #expect(explicit.filter { FujiProp.monoTint.contains($0.propID) } == neutral)
        for sim in [FilmSimulation.sepia, .provia] {
            let look = Recipe(name: "No tint", filmSim: sim)
            #expect(!SlotEncoder.writes(for: look, base: tint).contains { FujiProp.monoTint.contains($0.propID) })
            #expect(SlotEncoder.writes(for: look, extras: .init(monoWC: 3)).isEmpty)
        }
        #expect(!SlotEncoder.writes(for: mono).contains { FujiProp.monoTint.contains($0.propID) })
    }

    @Test func extendedValuesAndGates() {
        let look = Recipe.testLook(filmSim: .monochromeYe)
        for priority in [0, 1, 2, 0x8000] {
            let extras = SlotExtraSettings(dRangePriority: priority, smoothSkin: 2, autoWhitePriority: true, monoWC: -18, monoMG: 18)
            let plan = SlotEncoder.writes(for: look, model: "X100VI", extras: extras)
            let fields = Dictionary(uniqueKeysWithValues: plan.map { ($0.propID, $0.bytes) })
            #expect(fields[FujiProp.dRangePriority] == PTPPack.u16(priority))
            #expect(fields[FujiProp.smoothSkin] == PTPPack.u16(3))
            #expect(fields[FujiProp.whiteBalance] == PTPPack.u16(0x8020))
            #expect(fields[FujiProp.colorTemperature] == nil)
            #expect(fields[FujiProp.monoWarmCool] == PTPPack.i16(-180))
            #expect(fields[FujiProp.monoMagentaGreen] == PTPPack.i16(180))
            for id in [FujiProp.dynamicRange, FujiProp.highlight, FujiProp.shadow] {
                #expect((fields[id] == nil) == (priority != 0))
            }
            #expect(FujiProp.neverWritten.isDisjoint(with: fields.keys))
            let older = SlotEncoder.writes(for: look, model: "X-T4", extras: extras)
            #expect(!older.contains { $0.propID == FujiProp.smoothSkin })
        }
        var values = PresetValues(recipe: mono)
        values.whiteBalance = 0x8020
        let auto = SlotEncoder.writes(for: values, extras: .init(autoWhitePriority: false))
        #expect(auto.first { $0.propID == FujiProp.whiteBalance }?.bytes == PTPPack.u16(FujiWB.auto))
        for bad in [SlotExtraSettings(dRangePriority: 3), .init(smoothSkin: -1), .init(smoothSkin: 3),
                    .init(monoWC: Int.min), .init(monoMG: 19)] {
            #expect(SlotEncoder.writes(for: mono, extras: bad).isEmpty)
        }
        values.monoWC = 1.5
        #expect(SlotEncoder.plan(slot: 1, name: "Invalid", values: values).isEmpty)
    }

    @Test func checkedWriteAndSingleSlotUndo() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        let log = EventLog()
        await fake.configure { f in
            f.eventLog = log
            f.maskDRUnderPriority = true
            f.slots[3]?[FujiProp.monoWarmCool] = PTPPack.i16(20)
            f.slots[3]?[FujiProp.monoMagentaGreen] = PTPPack.i16(-30)
        }
        let link = CameraLink(transport: fake, timing: .immediate)
        let original = await fake.slots
        let extras = SlotExtraSettings(dRangePriority: 2, smoothSkin: 1, autoWhitePriority: true, monoWC: 0, monoMG: -2)
        let report = try await link.writeSlot(3, recipe: mono, extras: extras) { undo in
            #expect(undo.slots.map(\.slot) == [3])
            log.append("backup")
        }
        #expect(report.isClean)
        #expect(log.all.prefix(5) == ["select 3", "readname 3", "backup", "select 3", "readname 3"])
        let undo = try #require(await link.lastBackup)
        let before = try #require(undo.slots.first)
        #expect(report.written == SlotEncoder.writes(for: mono, base: before.rawProps, model: "X100VI", extras: extras))
        let after = await fake.slots[3]
        #expect(after?[FujiProp.monoWarmCool] == PTPPack.i16(0))
        #expect(after?[FujiProp.monoMagentaGreen] == PTPPack.i16(-20))
        #expect(after?[FujiProp.whiteBalance] == PTPPack.u16(0x8020))
        #expect(after?[FujiProp.smoothSkin] == PTPPack.u16(2))
        #expect(after?[FujiProp.dRangePriority] == PTPPack.u16(2))
        var bank = undo
        bank.slots.append(try await link.fujiCamera.readSlot(4))
        let start = await fake.writes.count
        let restored = try await link.restoreSlot(3, from: bank) { fresh in
            #expect(fresh.slots.map(\.slot) == [3])
            #expect(fresh.slots.first?.name == "Noir")
        }
        #expect(restored.isClean)
        let selected = await fake.writes.dropFirst(start).filter { $0.propID == FujiProp.slot }
        #expect(selected.allSatisfy { $0.bytes == PTPPack.u16(3) })
        #expect(await fake.slots == original)
    }

    @Test func writeAndUndoFailClosed() async throws {
        let unqualified = FakePTPCamera(firmware: "9.99")
        let denied = CameraLink(transport: unqualified, timing: .immediate)
        await #expect(throws: CameraError.self) {
            try await denied.writeSlot(2, recipe: mono) { _ in Issue.record("Unverified firmware") }
        }
        #expect(await unqualified.writes.isEmpty)
        let fake = FakePTPCamera(firmware: "1.32")
        let link = CameraLink(transport: fake, timing: .immediate)
        await #expect(throws: CameraError.self) {
            try await link.writeSlot(2, recipe: mono, protectedSlots: [2]) { _ in Issue.record("Protected slot") }
        }
        await #expect(throws: CameraError.self) {
            try await link.writeSlot(2, recipe: mono, extras: .init(monoWC: -19)) { _ in Issue.record("Invalid tint") }
        }
        #expect(await fake.commands.isEmpty)
        await #expect(throws: CameraError.self) {
            try await link.writeSlot(2, recipe: mono, extras: .init(monoWC: 3)) { _ in Issue.record("Missing tint backup") }
        }
        let failure = CameraError.invalid("Backup failed")
        await #expect(throws: failure) {
            try await link.writeSlot(2, recipe: mono, extras: .init(dRangePriority: 1)) { _ in throw failure }
        }
        var backup = try #require(await link.lastBackup)
        backup.serial = "OTHER"
        await #expect(throws: CameraError.self) {
            try await link.restoreSlot(2, from: backup) { _ in Issue.record("Wrong camera") }
        }
        await fake.configure { $0.ignoreWrites = [FujiProp.slot] }
        await #expect(throws: CameraError.self) {
            try await link.writeSlot(3, recipe: mono) { _ in Issue.record("Wrong cursor") }
        }
        #expect(await fake.writes.allSatisfy { $0.propID == FujiProp.slot })
    }

    @Test func monochromeTargetedEditAndLivePlanPreserveTint() async throws {
        let wire = FaultInjectingPTPTransport(seededSlots: [1: mono])
        for prop in tint { await wire.setStored(1, prop.id, prop.bytes) }
        let camera = FujiCamera(transport: wire, timing: .immediate)
        try await camera.connect()
        let before = try await camera.readSlot(1)
        let plan = try SlotEdit.plan(SlotEdit.parse(["clarity=1"]), on: before, model: "X100VI")
        #expect(plan.changing.map(\.propID) == [FujiProp.clarity])
        let live = LiveLook.writes(for: plan.values)
        #expect(live.filter { $0.propID == LiveProps.monoWarmCool.code }.map(\.bytes) == [PTPPack.i16(20)])
        #expect(live.filter { $0.propID == LiveProps.monoMagentaGreen.code }.map(\.bytes) == [PTPPack.i16(-30)])
        let projected = LookProjection.compile(source: .recipe(mono), target: .slot(model: "X100VI", firmware: "1.32", existing: before))
        #expect(projected.decisions.contains { $0.field == "mono_wc" && $0.outcome == .forced && $0.targetValue == "0000" })
    }

    @Test func semanticReadback() {
        func snapshot(_ grain: Int, priority: Int = 0, tone: Int = 0, sharpness: Int = 0) -> SlotSnapshot {
            SlotSnapshot(slot: 1, name: "Film", rawProps: [
                .init(id: FujiProp.grain, bytes: PTPPack.u16(grain)),
                .init(id: FujiProp.dRangePriority, bytes: PTPPack.u16(priority)),
                .init(id: FujiProp.dynamicRange, bytes: PTPPack.u16(tone == 0 ? 200 : 0xffff)),
                .init(id: FujiProp.highlight, bytes: PTPPack.i16(tone)),
                .init(id: FujiProp.shadow, bytes: PTPPack.i16(-tone)),
                .init(id: FujiProp.sharpness, bytes: PTPPack.i16(sharpness)),
            ])
        }
        for grain in [1, 6, 7] {
            for other in [1, 6, 7] { #expect(snapshot(grain).semanticallyEqual(to: snapshot(other))) }
            #expect(!snapshot(grain).semanticallyEqual(to: snapshot(2)))
        }
        for priority in [1, 2, 0x8000] {
            let saved = snapshot(6, priority: priority)
            var read = snapshot(7, priority: priority, tone: -10)
            read.props.reverse()
            #expect(saved != read)
            #expect(saved.semanticallyEqual(to: read) && read.semanticallyEqual(to: saved))
            #expect(!saved.semanticallyEqual(to: snapshot(6)))
            #expect(!saved.semanticallyEqual(to: snapshot(6, priority: priority, sharpness: 10)))
        }
        #expect(!snapshot(1).semanticallyEqual(to: snapshot(1, tone: 10)))
        #expect(!snapshot(1, priority: 1).semanticallyEqual(to: snapshot(1, priority: 2)))
        var changed = snapshot(1)
        changed.slot = 2
        #expect(!snapshot(1).semanticallyEqual(to: changed))
        changed.slot = 1
        changed.name = "Different"
        #expect(!snapshot(1).semanticallyEqual(to: changed))
        changed = snapshot(1)
        changed.props.append(changed.props[0])
        #expect(!snapshot(1).semanticallyEqual(to: changed))
        changed.props[0].hex = "invalid"
        #expect(!snapshot(1).semanticallyEqual(to: changed))
    }

    @Test func invalidValueHintsAreResponseSpecific() async throws {
        for (id, phrase) in [(FujiProp.dynamicRange, "ISO"), (FujiProp.highlight, "D-Range Priority"),
                             (FujiProp.shadow, "D-Range Priority"), (FujiProp.clarity, "single-shot"),
                             (FujiProp.monoWarmCool, "Sepia"), (FujiProp.monoMagentaGreen, "Acros"),
                             (FujiProp.colorTemperature, "Kelvin")] {
            #expect(SlotDiagnostic.refusalHint(id, response: 0x201C)?.contains(phrase) == true)
            #expect(SlotDiagnostic.refusalHint(id, response: PTP.Response.deviceBusy) == nil)
        }
        #expect(SlotDiagnostic.refusalHint(FujiProp.sharpness, response: 0x201C) == nil)
        let wire = FaultInjectingPTPTransport(rejectProps: [FujiProp.highlight])
        let link = CameraLink(transport: wire, timing: .immediate)
        let report = try await link.writeSlot(1, recipe: mono) { _ in }
        #expect(!report.isClean)
        #expect(report.hints.contains { $0.contains("D-Range Priority") })
    }
}
