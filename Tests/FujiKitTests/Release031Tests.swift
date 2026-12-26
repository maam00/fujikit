import Foundation
import Synchronization
import Testing
@testable import FujiKit

@Suite("v0.3.1: LocalizedError, SharedPTPTransport, read-only mock, D18C cursor readback")
struct Release031Tests {
    // MARK: 1. LocalizedError across all public error types

    @Test("Every public FujiKit error conforms to LocalizedError with errorDescription == description")
    func allPublicErrorsExposeLocalizedDescription() {
        let samples: [any Error & CustomStringConvertible] = [
            CameraError.noCamera,
            CameraError.needsUSBMode("tether"),
            CameraError.refused("write", code: PTP.Response.invalidDevicePropValue),
            FujiBLEError.bluetoothOff,
            FujiBLEError.staleBond("X100VI"),
            SettingsFileError.invalid("bad magic"),
            RawConvError.noRafLoaded,
            RawConvError.wedged("waiting"),
            PTPError.containerTooShort(4),
            BLESlotWriter.WriteError.protectedSlots([1, 2]),
            LiveCodecError.notNumeric,
            ImportError.pressOKTimedOut,
            RestoreGuard.Refusal(reason: "stray byte"),
            BLESlotTrialLab.Refusal("mismatch"),
        ]
        for err in samples {
            #expect(err is any LocalizedError, "Expected LocalizedError for \(type(of: err))")
            #expect(err.localizedDescription == err.description,
                    "localizedDescription mismatch for \(type(of: err)): got \(err.localizedDescription)")
        }
    }

    // MARK: 2. SharedPTPTransport

    /// Counts open/close calls, records overlap, and optionally holds the first transaction on a gate.
    private actor CountingTransport: PTPTransport {
        var openCount = 0
        var closeCount = 0
        var inFlight = 0
        var maxInFlight = 0
        var order: [UInt16] = []
        var delay: Duration = .zero
        private var gate: CheckedContinuation<Void, Never>?
        private var holdNext = false
        private var enteredHold: CheckedContinuation<Void, Never>?

        func setDelay(_ d: Duration) { delay = d }

        func holdNextTransaction() { holdNext = true }

        func waitUntilHeld() async {
            if gate != nil { return }
            await withCheckedContinuation { enteredHold = $0 }
        }

        func releaseHold() {
            let g = gate
            gate = nil
            g?.resume()
        }

        func open(timeout: Duration) async throws {
            openCount += 1
            if delay > .zero { try await Task.sleep(for: delay) }
        }

        func close() async {
            closeCount += 1
        }

        func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
            inFlight += 1
            maxInFlight = max(maxInFlight, inFlight)
            defer { inFlight -= 1 }
            order.append(operation)
            if holdNext {
                holdNext = false
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    gate = c
                    let e = enteredHold
                    enteredHold = nil
                    e?.resume()
                }
            } else if delay > .zero {
                try await Task.sleep(for: delay)
            }
            return PTPResult(code: PTP.Response.ok, data: PTPPack.u16(Int(operation & 0xFFFF)))
        }
    }

    @Test("SharedPTPTransport opens once, ignores client close(), and closes base on closeSession()")
    func sharedTransportLifecycle() async throws {
        let base = CountingTransport()
        let shared = SharedPTPTransport(wrapping: base)

        try await shared.open(timeout: .seconds(1))
        try await shared.open(timeout: .seconds(1))
        #expect(await base.openCount == 1)
        #expect(await shared.isOpen)

        // Individual client disconnect() calls close() — must be a safe no-op.
        await shared.close()
        #expect(await base.closeCount == 0)
        #expect(await shared.isOpen)
        let ok = try await shared.command(PTP.Op.getDeviceInfo)
        #expect(ok.isOK)

        // Explicit session teardown closes base once and blocks further transactions.
        await shared.closeSession()
        #expect(await base.closeCount == 1)
        #expect(!(await shared.isOpen))
        await #expect(throws: CameraError.self) {
            _ = try await shared.command(PTP.Op.getDeviceInfo)
        }
    }

    @Test("SharedPTPTransport respects alreadyOpen and ownsBaseClose: false")
    func sharedTransportOptions() async throws {
        let base = CountingTransport()
        let shared = SharedPTPTransport(wrapping: base, alreadyOpen: true, ownsBaseClose: false)

        let ok = try await shared.command(PTP.Op.getDeviceInfo)
        #expect(ok.isOK)
        #expect(await base.openCount == 0)

        await shared.closeSession()
        #expect(await base.closeCount == 0)
    }

    @Test("SharedPTPTransport serializes concurrent CameraLink + FujiRawConverter transactions FIFO without overlap")
    func sharedTransportFIFOSerialization() async throws {
        let base = CountingTransport()
        let shared = SharedPTPTransport(wrapping: base)
        try await shared.open(timeout: .seconds(1))
        await base.holdNextTransaction()

        let first = Task { try await shared.command(0x1001) }
        await base.waitUntilHeld()
        await base.setDelay(.milliseconds(10))
        let second = Task { try await shared.command(0x1015) }
        try await Task.sleep(for: .milliseconds(15))
        let third = Task { try await shared.command(0x1016) }
        try await Task.sleep(for: .milliseconds(15))
        let fourth = Task { try await shared.command(0x1007) }
        try await Task.sleep(for: .milliseconds(15))
        await base.releaseHold()

        for task in [first, second, third, fourth] {
            #expect(try await task.value.isOK)
        }
        #expect(await base.maxInFlight == 1)
        #expect(await base.order == [0x1001, 0x1015, 0x1016, 0x1007])
    }

    @Test("SharedPTPTransport shares one USB session between CameraLink and FujiRawConverter")
    func sharedTransportWithCameraLinkAndRawConverter() async throws {
        let rawFake = FakeRawConvCamera()
        let shared = SharedPTPTransport(wrapping: rawFake)
        let converter = FujiRawConverter(transport: shared, timing: .init(renderTimeout: .seconds(2)))
        let info = try await converter.connect(timeout: .seconds(1))
        #expect(info.model == "X100VI")
        // Disconnecting converter must NOT close the underlying transport.
        await converter.disconnect()
        #expect(!(await rawFake.closed))
        #expect(await shared.isOpen)

        // Explicit closeSession closes the underlying transport cleanly.
        await shared.closeSession()
        #expect(await rawFake.closed)
    }

    @Test("SharedPTPTransport cancels a queued waiter without blocking later callers")
    func sharedTransportCancellation() async throws {
        let base = CountingTransport()
        let shared = SharedPTPTransport(wrapping: base)
        try await shared.open(timeout: .seconds(1))
        await base.holdNextTransaction()

        let first = Task { try await shared.command(0x1001) }
        await base.waitUntilHeld()
        let cancelled = Task { try await shared.command(0x1015) }
        try await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        try await Task.sleep(for: .milliseconds(20))
        let third = Task { try await shared.command(0x1007) }
        try await Task.sleep(for: .milliseconds(20))
        await base.releaseHold()

        #expect(try await first.value.isOK)
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(try await third.value.isOK)
        #expect(await base.order == [0x1001, 0x1007])
    }

    // MARK: 3. MockCameraLink.Scenario.readOnlyFirmware

    @Test("MockCameraLink.Scenario.readOnlyFirmware connects & reads slots, refuses writes with real compatibility notice")
    func mockReadOnlyFirmware() async throws {
        let mock = MockCameraLink(scenario: .readOnlyFirmware("1.33"), model: "X100VI", searchDelay: .zero, perSlot: .zero)
        try await mock.connect()
        let info = await mock.deviceInfo
        #expect(info?.model == "X100VI")
        #expect(info?.deviceVersion == "1.33")

        let slots = try await mock.readSlots()
        #expect(slots.firmware == "1.33")
        #expect(slots.slots.count == 7)

        await #expect(throws: CameraError.self) {
            try await mock.load(looks: [Recipe(name: "Blocked", filmSim: .classicChrome)])
        }
        #expect(mock.slots.isEmpty)

        await #expect(throws: CameraError.self) {
            try await mock.restore(slots, protectedSlots: [], onBackup: { _ in })
        }
        // Camera stays connected in read-only mode after a refused write.
        #expect(await mock.deviceInfo?.deviceVersion == "1.33")
    }

    @Test("MockCameraLink with explicit verified vs unverified firmware enforces CameraCompatibility")
    func mockExplicitFirmware() async throws {
        let verified = MockCameraLink(model: "X100VI", firmware: "1.32", searchDelay: .zero, perSlot: .zero)
        let report = try await verified.load(looks: [Recipe(name: "Verified", filmSim: .classicChrome)])
        #expect(report.isClean)
        #expect(report.backup.firmware == "1.32")

        let unverified = MockCameraLink(model: "X100VI", firmware: "1.33", searchDelay: .zero, perSlot: .zero)
        await #expect(throws: CameraError.self) {
            try await unverified.load(looks: [Recipe(name: "Nope", filmSim: .classicChrome)])
        }
    }

    // MARK: 4. D18C cursor readback safety fix

    @Test("selectSlot refuses when D18C cursor stays on another slot (no silent cross-slot write)")
    func lyingCursorRefusesBeforeAnySlotWrite() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.configure { $0.ignoreWrites = [FujiProp.slot] }
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()

        // Selecting C3 while camera ignores D18C writes (stays on C1) MUST throw before any D18D..D1A2 write.
        await #expect(throws: CameraError.self) {
            try await cam.writeSlot(3, recipe: Recipe.testLook(name: "Danger"))
        }
        let nonCursorWrites = await fake.writes.filter { $0.propID != FujiProp.slot }
        #expect(nonCursorWrites.isEmpty, "No slot property may be written when D18C cursor readback disagrees")
        #expect(await fake.slots[1]?[FujiProp.name] == PTPPack.string("C1"))
        #expect(await fake.slots[3]?[FujiProp.name] == PTPPack.string("C3"))
    }

    @Test("readExistingSlots refuses when D18C cursor stays stuck instead of mislabeling slot data")
    func lyingCursorRefusesDuringBackup() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.configure { $0.ignoreWrites = [FujiProp.slot] }
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()

        // C1 matches initial cursor (1), then C2 stays stuck at 1 → must throw rather than storing C1's data as C2.
        await #expect(throws: CameraError.self) {
            _ = try await cam.backup()
        }
    }

    @Test("selectSlot refuses when D18C cannot be read back")
    func unreadableCursorRefuses() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()
        await fake.configure { $0.rejectReadProps.insert(FujiProp.slot) }

        await #expect(throws: CameraError.self) {
            try await cam.selectSlot(2)
        }
    }

    // MARK: 5. Version bump

    @Test("CLI, MCP and Darkroom report the same release")
    func versionIsCurrent() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for path in ["Sources/fuji/Info.plist", "Apps/Darkroom/Info.plist"] {
            let bytes = try Data(contentsOf: root.appendingPathComponent(path))
            let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
            #expect(info?["CFBundleShortVersionString"] as? String == MCPServer.serverVersion)
        }
    }
}
