// Adapted from kostanye/fujikit d16c8a0, MIT. See docs/TETHER.md.
// Simulate only the PTP commands needed for one RAW + JPEG frame.
import Foundation

public actor FakeTetherCamera {
    public enum Scenario: String, Sendable, CaseIterable {
        case success, wrongMode, missingMode, unsupported, invalidBaseline
        case focusFailed, focusStalled, releaseBusy, releaseReplyLost
        case incompletePair, unexpectedObject, baselineChanged, truncatedDownload, corruptJPEG
    }

    public let scenario: Scenario
    public private(set) var framesShot = 0
    public private(set) var releases: [UInt16] = []
    public private(set) var downloads: [UInt32] = []
    public private(set) var halfPressed = false
    public private(set) var priority = LivePriority.camera
    public private(set) var closed = false

    static let model = "GFX100S"
    static let previous: UInt32 = 0x42
    static let liveView: UInt32 = 0x8000_0001
    static let initiateCapture: UInt16 = 0x100E
    private var opened = false
    private var release: UInt16?
    private var focusPolls = 0
    private var filePolls = 0
    private var handles: [UInt32] = [previous]
    private let files: [UInt32: (String, Data)]
    private(set) var operations: [UInt16] = []
    private(set) var writes: [UInt16] = []

    public init(scenario: Scenario = .success) {
        self.scenario = scenario
        let jpeg = scenario == .corruptJPEG
            ? FakeRawConvCamera.tinyJPEG(width: 64, height: 64)
            : FakeRawConvCamera.Config().renderBytes
        files = [
            0x1000: ("DSCF0001.RAF", FakeRawConvCamera.tinyRAF(model: Self.model)),
            0x1001: ("DSCF0001.JPG", jpeg),
        ]
    }

    public var handlesInCamera: [UInt32] { handles }

    // One owner per simulated body, even while the caller is suspended in another actor.
    func open() throws {
        guard !opened else { throw TetherError.alreadyUsed }
        opened = true
    }

    func close() { closed = true }

    // Deliberately concrete. No USB transport, forwarding hook or capability to send to a device.
    func command(_ op: UInt16, _ params: [UInt32] = [], sending data: Data? = nil) -> PTPResult {
        guard opened, !closed else { return PTPResult(code: PTP.Response.sessionNotOpen) }
        operations.append(op)
        let first = params.first ?? 0
        let code = UInt16(truncatingIfNeeded: first)
        let refused = PTPResult(code: PTP.Response.operationNotSupported)
        func ok(_ bytes: Data = Data()) -> PTPResult { PTPResult(code: PTP.Response.ok, data: bytes) }
        switch op {
        case PTP.Op.getDeviceInfo:
            var info = PTPDeviceInfo()
            info.manufacturer = "FUJIFILM"
            info.model = Self.model
            info.operations = [0x1001, 0x1007, 0x1008, 0x1009, 0x1015, 0x1016]
            if scenario != .unsupported { info.operations.append(Self.initiateCapture) }
            info.properties = [0xD16E, 0xD207, 0xD208, 0xD209]
            return ok(info.encoded())
        case PTP.Op.getDevicePropValue:
            switch code {
            case LiveProps.usbMode.code:
                if scenario == .missingMode { return PTPResult(code: PTP.Response.ok, responseMissing: true) }
                return ok(PTPPack.u16(scenario == .wrongMode ? 6 : 5))
            case LiveProps.priorityMode.code:
                return ok(PTPPack.u16(Int(priority.rawValue)))
            case LiveProps.afStatus.code where halfPressed:
                focusPolls += 1
                if focusPolls == 1 || scenario == .focusStalled { return ok(PTPPack.u16(1)) }
                return ok(PTPPack.u16(scenario == .focusFailed ? 3 : 2))
            default: return refused
            }
        case PTP.Op.setDevicePropValue:
            guard let data, data.count == 2 else { return refused }
            let value = LE.u16([UInt8](data), 0)
            writes.append(code)
            switch code {
            case LiveProps.priorityMode.code:
                guard let mode = LivePriority(rawValue: value) else { return refused }
                priority = mode
            case LiveProps.release.code where priority == .pc:
                release = value
            default: return refused
            }
            return ok()
        case Self.initiateCapture:
            guard params == [0, 0], priority == .pc, let release else { return refused }
            self.release = nil
            releases.append(release)
            switch release {
            case LiveRelease.halfPress where !halfPressed:
                halfPressed = true
            case LiveRelease.releaseHalf:
                halfPressed = false
            case LiveRelease.fullPressReleaseHalf:
                guard halfPressed, framesShot == 0, focusPolls >= 2,
                      scenario != .focusFailed, scenario != .focusStalled else { return refused }
                if scenario == .releaseBusy { return PTPResult(code: PTP.Response.deviceBusy) }
                halfPressed = false
                framesShot += 1
                if scenario == .releaseReplyLost {
                    handles += files.keys.sorted()
                    return PTPResult(code: PTP.Response.ok, responseMissing: true)
                }
            default: return refused
            }
            return ok()
        case PTP.Op.getObjectHandles:
            if scenario == .invalidBaseline { return ok(PTPPack.u32(2)) }
            if framesShot > 0 {
                filePolls += 1
                if filePolls == 1 { return PTPResult(code: PTP.Response.deviceBusy) }
                if filePolls == 2 {
                    handles.append(0x1000)
                    if scenario == .baselineChanged { handles.removeFirst() }
                }
                if filePolls == 3, scenario != .incompletePair {
                    handles.append(0x1001)
                    if scenario == .unexpectedObject { handles.append(0x1002) }
                }
            }
            return ok(FujiArray.encode([Self.liveView] + handles))
        case PTP.Op.getObjectInfo, PTP.Op.getObject:
            guard handles.contains(first), let (name, bytes) = files[first] else {
                return PTPResult(code: PTP.Response.invalidObjectHandle)
            }
            if op == PTP.Op.getObjectInfo {
                return ok(PTPObjectInfo.encode(layout: .standard, size: bytes.count, filename: name, captureDate: nil))
            }
            downloads.append(first)
            if scenario == .truncatedDownload, first == 0x1001 { return ok(bytes.dropLast(5)) }
            return ok(bytes)
        default: return refused
        }
    }
}
