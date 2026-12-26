import Foundation
import Testing
@testable import FujiKit

/// Overrides one operation without changing the normal state machine for any others.
private actor RawFault: PTPTransport {
    private let camera = FakeRawConvCamera()
    private let target: UInt16
    private let property: UInt32?
    private var replies: [PTPResult]
    private(set) var attempts = 0
    private(set) var sent: [UInt16] = []

    init(_ target: UInt16, _ property: UInt16? = nil, replies: [PTPResult]) {
        self.target = target
        self.property = property.map(UInt32.init)
        self.replies = replies
    }

    func open(timeout: Duration) async throws { try await camera.open(timeout: timeout) }
    func close() async { await camera.close() }
    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        sent.append(op)
        if op == target, property == nil || property == params.first {
            attempts += 1
            if !replies.isEmpty { return replies.removeFirst() }
        }
        return try await camera.transact(op, params: params, dataOut: dataOut, timeout: timeout)
    }
}

@Suite("RAW session boundaries")
struct RawSessionTests {
    typealias Op = FujiRawConverter.Op
    static let busy = PTPResult(code: PTP.Response.deviceBusy)

    @Test("A renamed rehearsal file still has no physical RAW payload")
    func fixturePayload() {
        var bytes = FakeRawConvCamera.tinyRAF(model: "GFX100S")
        #expect(!RAFHeader.hasPayload(bytes))
        bytes[bytes.count - 2] = 1
        #expect(RAFHeader.hasPayload(bytes))
    }

    @Test("An absent, short, oversized, unconfirmed or wrong USB mode stops before 900C")
    func requireMode() async throws {
        let six = PTPPack.u16(6)
        let ok = PTP.Response.ok
        for reply in [PTPResult(code: ok), PTPResult(code: ok, data: Data([6])),
                      PTPResult(code: ok, data: six + six), PTPResult(code: ok, data: six, responseMissing: true),
                      PTPResult(code: PTP.Response.deviceBusy, data: six, responseMissing: true),
                      PTPResult(code: ok, data: PTPPack.u16(5))] {
            let transport = RawFault(PTP.Op.getDevicePropValue, FujiProp.usbMode, replies: [reply])
            let converter = FujiRawConverter(transport: transport)
            await #expect(throws: CameraError.self) { try await converter.connect() }
            await #expect(throws: CameraError.self) { try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
            #expect(await transport.attempts == 1)
            #expect(await !transport.sent.contains(Op.sendObjectInfo))
        }
    }

    @Test("An unidentified camera cannot be used to bypass same-model checks")
    func missingIdentity() async throws {
        let transport = RawFault(PTP.Op.getDeviceInfo, replies: [PTPResult(code: PTP.Response.ok)])
        let converter = FujiRawConverter(transport: transport)
        await #expect(throws: CameraError.self) { try await converter.connect() }
        #expect(await transport.sent == [PTP.Op.getDeviceInfo])
    }

    @Test("A busy USB mode read can recover, and a persistent busy response is bounded")
    func recoverableRead() async throws {
        for count in [1, 10] {
            let transport = RawFault(PTP.Op.getDevicePropValue, FujiProp.usbMode,
                                     replies: Array(repeating: Self.busy, count: count))
            let converter = FujiRawConverter(transport: transport)
            if count == 1 {
                let info = try await converter.connect()
                #expect(info.usbMode == 6)
                #expect(await transport.attempts == 2)
            } else {
                await #expect(throws: CameraError.self) { try await converter.connect() }
                #expect(await transport.attempts == 4)
            }
            #expect(await !transport.sent.contains(Op.sendObjectInfo))
        }
    }

    @Test("A busy upload or start trigger never replays a write")
    func noReplay() async throws {
        for op in [Op.sendObjectInfo, Op.sendObject2, PTP.Op.setDevicePropValue] {
            let prop = op == PTP.Op.setDevicePropValue ? FujiRawConverter.Prop.startConversion : nil
            let transport = RawFault(op, prop, replies: [Self.busy])
            let converter = FujiRawConverter(transport: transport)
            _ = try await converter.connect()
            let raf = FakeRawConvCamera.tinyRAF()
            if prop == nil {
                await #expect(throws: RawConvError.self) { try await converter.loadRaf(data: raf) }
            } else {
                _ = try await converter.loadRaf(data: raf)
                await #expect(throws: RawConvError.self) { try await converter.render(.unchanged) }
            }
            #expect(await transport.attempts == 1)
            #expect(await !transport.sent.contains(Op.deleteObject))
        }
    }

    @Test("A disconnect during a busy read invalidates the pending connection")
    func disconnectDuringRetry() async throws {
        let transport = RawFault(PTP.Op.getDevicePropValue, FujiProp.usbMode, replies: [Self.busy])
        let converter = FujiRawConverter(transport: transport)
        let open = Task { try await converter.connect() }
        let deadline = ContinuousClock.now + .seconds(3)
        while await transport.attempts == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        await converter.disconnect()
        await #expect(throws: CancellationError.self) { try await open.value }
        await #expect(throws: CameraError.self) { try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
        #expect(await transport.attempts == 1)
        #expect(await !transport.sent.contains(Op.sendObjectInfo))
    }

    @Test("A previously confirmed session cannot authorize a new upload after disconnect")
    func disconnected() async throws {
        let fake = FakeRawConvCamera()
        let converter = FujiRawConverter(transport: fake)
        _ = try await converter.connect()
        await converter.disconnect()
        await #expect(throws: CameraError.self) { try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
        #expect(await !fake.ops.contains(Op.sendObjectInfo))
    }
}
