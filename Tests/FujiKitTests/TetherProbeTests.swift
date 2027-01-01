import Foundation
import Testing
import FujiKit

private actor TetherProbeFixture: PTPTransport {
    let mode: PTPResult
    let missingInfo: Bool
    let openError: CameraError?
    private(set) var operations: [UInt16] = []
    private(set) var parameters: [[UInt32]] = []
    private(set) var closed = false
    init(mode: PTPResult, missingInfo: Bool = false, openError: CameraError? = nil) {
        self.mode = mode
        self.missingInfo = missingInfo
        self.openError = openError
    }
    func open(timeout: Duration) async throws {
        if let openError { throw openError }
    }
    func close() async { closed = true }
    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        #expect(dataOut == nil)
        operations.append(operation)
        parameters.append(params)
        if operation == 0x1001 {
            var info = PTPDeviceInfo()
            info.model = "SYNTHETIC"
            info.deviceVersion = "1.10"
            info.serialNumber = "PRIVATE-012345"
            info.operations = [0x100E]
            info.properties = [0xD207, 0xD208]
            return PTPResult(code: 0x2001, data: info.encoded(), responseMissing: missingInfo)
        }
        return mode
    }
}

@Suite("Read-only tether evidence")
struct TetherProbeTests {
    @Test("An open timeout still closes the dedicated USB session without sending a command")
    func openTimeout() async throws {
        let error = CameraError.timeout("opening USB")
        let fixture = TetherProbeFixture(mode: PTPResult(code: 0x2001), openError: error)
        await #expect(throws: error) { try await TetherProbe.inspect(transport: fixture) }
        #expect(await fixture.operations.isEmpty)
        #expect(await fixture.closed)
    }

    @Test("Inspect uses only DeviceInfo and USB mode, never a shutter or slot command")
    func restrictCalls() async throws {
        let fixture = TetherProbeFixture(mode: PTPResult(code: 0x2001, data: Data([5, 0])))
        let result = try await TetherProbe.inspect(transport: fixture)
        #expect(result.usbMode == 5 && result.advertisesCapture && result.advertisesControl)
        #expect(result.advertisesRelease && !result.advertisesFocusStatus && !result.shutterEnabled)
        let json = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        #expect(!json.contains("PRIVATE-012345") && !json.contains("serial"))
        #expect(await fixture.operations == [0x1001, 0x1015])
        #expect(await fixture.parameters == [[], [0xD16E]])
        #expect(await fixture.closed)
    }

    @Test("An invalid mode is reported as unknown even if capture is advertised")
    func unconfirmed() async throws {
        for r in [PTPResult(code: 0x2001, data: Data([5])), PTPResult(code: 0x200A, data: Data([5, 0])),
                  PTPResult(code: 0x2001, data: Data([5, 0]), responseMissing: true)] {
            let fixture = TetherProbeFixture(mode: r)
            let report = try await TetherProbe.inspect(transport: fixture)
            #expect(report.usbMode == nil && !report.shutterEnabled)
            #expect(await fixture.closed)
        }
    }

    @Test("Unconfirmed identity ends the inspection before any property read")
    func noIdentity() async throws {
        let fixture = TetherProbeFixture(mode: PTPResult(code: 0x2001), missingInfo: true)
        await #expect(throws: CameraError.self) { try await TetherProbe.inspect(transport: fixture) }
        #expect(await fixture.operations == [0x1001])
        #expect(await fixture.closed)
    }
}
