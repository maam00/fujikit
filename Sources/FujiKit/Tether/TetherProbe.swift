import Foundation

/// A read-only snapshot of USB tether signals. The two queries never request control,
/// select a slot, trigger capture, list files or send data to the camera.
public enum TetherProbe {
    /// Self-contained for sharing with a bug report. No serial, file paths or image contents.
    public struct Report: Encodable, Sendable, Equatable {
        public let model: String
        public let firmware: String
        public let usbMode: Int?
        public let advertisesCapture: Bool
        public let advertisesRelease: Bool
        public let advertisesControl: Bool
        public let advertisesFocusStatus: Bool
        public let format = "fujikit.tether-probe.v1"
        public let readOnly = true
        public let shutterEnabled = false

        /// The mode and advertised operations are observations. A matching set is not hardware qualification.
        public var summary: String {
            switch usbMode {
            case 5: "Camera reports tether mode (5). Shutter control is disabled."
            case 6: "Camera reports RAW conversion mode (6)."
            case 8: "Camera reports webcam mode (8)."
            case let mode?: "Camera reports USB mode \(mode). Tether mode is unconfirmed."
            case nil: "Camera did not confirm a USB mode."
            }
        }
    }

    /// Opens and closes its own session. Pass a dedicated, idle transport.
    public static func inspect(transport: any PTPTransport, timeout: Duration = .seconds(15)) async throws -> Report {
        try Task.checkCancellation()
        do {
            try await transport.open(timeout: timeout)
            let result = try await read(transport, timeout: timeout)
            await transport.close()
            return result
        } catch {
            await transport.close()
            throw error
        }
    }

    private static func read(_ transport: any PTPTransport, timeout: Duration) async throws -> Report {
        try Task.checkCancellation()
        let raw = try await transport.command(PTP.Op.getDeviceInfo, timeout: timeout)
        guard raw.isOK, !raw.responseMissing, let info = try? PTPDeviceInfo(parsing: raw.data),
              !info.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CameraError.invalid("Cannot identify the camera. No control was requested.")
        }
        try Task.checkCancellation()
        let mode = try await transport.command(PTP.Op.getDevicePropValue, [UInt32(FujiProp.usbMode)], timeout: timeout)
        try Task.checkCancellation()
        let value = mode.isOK && !mode.responseMissing && mode.data.count == 2
            ? Int(LE.u16([UInt8](mode.data), 0)) : nil
        return Report(model: info.model, firmware: info.deviceVersion, usbMode: value,
                      advertisesCapture: info.operations.contains(0x100E),
                      advertisesRelease: info.properties.contains(0xD208),
                      advertisesControl: info.properties.contains(0xD207),
                      advertisesFocusStatus: info.properties.contains(0xD209))
    }
}
