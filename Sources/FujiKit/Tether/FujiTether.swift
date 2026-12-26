// Tethered capture rehearsal adapted from kostanye/fujikit d16c8a0 (MIT).
// See docs/TETHER.md for the protocol sequence, omissions and hardware limits.
import Foundation
import ImageIO

public enum TetherError: Error, LocalizedError, Equatable, Sendable {
    case alreadyUsed, unavailable, unconfirmed, focusFailed, releaseUnconfirmed
    case invalidHandles, incompletePair, invalidFile, verificationFailed

    public var errorDescription: String? {
        switch self {
        case .alreadyUsed: "Use a fresh simulated camera for each rehearsal."
        case .unavailable: "The simulated body did not confirm tether mode and shutter support."
        case .unconfirmed: "The simulated camera did not confirm a required command."
        case .focusFailed: "Focus was not confirmed. Stopped before the simulated shutter release."
        case .releaseUnconfirmed: "The simulated shutter may have fired. The release was not repeated."
        case .invalidHandles: "The camera object list was incomplete, ambiguous or changed unexpectedly."
        case .incompletePair: "The simulated camera did not provide both files in time."
        case .invalidFile: "A simulated file was missing, incomplete or invalid."
        case .verificationFailed: "The copy read back from disk did not match the downloaded bytes."
        }
    }
}

/// An offline, one-frame tethering exercise. Physical capture is intentionally unavailable.
public enum FujiTether {
    public enum Stage: String, Sendable {
        case inspecting, focusing, releasing, waitingForFiles, downloading, saving
    }

    public struct Frame: Sendable, Equatable {
        public let alreadyThere: Int
        public let saved: [Saved]
    }

    public struct Saved: Sendable, Equatable {
        public let url: URL
        public let bytes: Int
        public let handle: UInt32
    }

    /// Publish a verified synthetic RAF/JPEG pair in a fresh subdirectory. Never accept a live transport.
    public static func rehearse(
        into folder: URL,
        using camera: FakeTetherCamera = FakeTetherCamera(),
        progress: @escaping @Sendable (Stage) -> Void = { _ in }
    ) async throws -> Frame {
        try Task.checkCancellation()
        guard folder.isFileURL else { throw CameraError.invalid("Choose a local folder for rehearsal files.") }
        try await camera.open()
        let session = TetherSession(camera: camera, progress: progress)
        let pair: TetherSession.Pair
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            pair = try await session.capture()
        } catch {
            try await session.close()
            throw error
        }
        try await session.close()
        progress(.saving)
        return try pair.save(into: folder)
    }
}

private struct TetherSession {
    let camera: FakeTetherCamera
    let progress: @Sendable (FujiTether.Stage) -> Void

    private func stage(_ stage: FujiTether.Stage) throws {
        progress(stage)
        try Task.checkCancellation()
    }

    func capture() async throws -> Pair {
        try stage(.inspecting)
        let info = try PTPDeviceInfo(parsing: await checked(PTP.Op.getDeviceInfo))
        guard info.operations.contains(FakeTetherCamera.initiateCapture),
              info.properties.contains(LiveProps.release.code),
              try await read(LiveProps.usbMode) == 5,
              try await read(LiveProps.priorityMode) == LivePriority.camera.rawValue else {
            throw TetherError.unavailable
        }

        let before = try await handles()
        try Task.checkCancellation()
        try await set(LiveProps.priorityMode, LivePriority.pc.rawValue)
        guard try await read(LiveProps.priorityMode) == LivePriority.pc.rawValue else { throw TetherError.unconfirmed }

        try stage(.focusing)
        try await press(LiveRelease.halfPress)
        try await focus()
        // An unexpected file while focusing must not be attributed to this release.
        guard try await handles() == before else { throw TetherError.invalidHandles }
        try stage(.releasing)
        try await press(LiveRelease.fullPressReleaseHalf)
        try stage(.waitingForFiles)
        let added = try await waitForPair(after: before)

        try stage(.downloading)
        var files: [File] = []
        for handle in added.sorted() {
            try Task.checkCancellation()
            let metadata = try await checked(PTP.Op.getObjectInfo, [handle])
            guard let info = PTPObjectInfo(metadata, layout: .standard), !info.isFolder,
                  info.size > 0, info.size < Int(UInt32.max) else { throw TetherError.invalidFile }
            let data = try await checked(PTP.Op.getObject, [handle])
            guard data.count == info.size else { throw TetherError.invalidFile }
            let name = info.filename.uppercased()
            switch name {
            case "DSCF0001.RAF" where RAFHeader.model(data) == FakeTetherCamera.model: break
            case "DSCF0001.JPG" where Self.decodableJPEG(data): break
            default: throw TetherError.invalidFile
            }
            files.append(File(handle: handle, suffix: String(name.suffix(3)), data: data))
        }
        guard Set(files.map(\.suffix)) == ["RAF", "JPG"] else { throw TetherError.incompletePair }
        guard try await handles() == before.union(added) else { throw TetherError.invalidHandles }
        return Pair(alreadyThere: before.count, files: files)
    }

    private static func decodableJPEG(_ data: Data) -> Bool {
        guard data.suffix(2) == Data([0xff, 0xd9]), JPEGSize.of(data) != nil,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 16] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options) != nil
            && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    private func focus() async throws {
        for _ in 0..<8 {
            try Task.checkCancellation()
            switch try await read(LiveProps.afStatus) {
            case 1: continue
            case 2: return
            default: throw TetherError.focusFailed
            }
        }
        throw TetherError.focusFailed
    }

    private func waitForPair(after before: Set<UInt32>) async throws -> Set<UInt32> {
        var previous = before
        // Bounded virtual polls. Only listing can retry DeviceBusy, never either press.
        for _ in 0..<8 {
            try Task.checkCancellation()
            let current: Set<UInt32>
            do { current = try await handles() }
            catch CameraError.refused(_, code: PTP.Response.deviceBusy) { continue }
            guard previous.isSubset(of: current), current.count <= before.count + 2 else {
                throw TetherError.invalidHandles
            }
            if current.count == before.count + 2, previous == current { return current.subtracting(before) }
            previous = current
        }
        throw TetherError.incompletePair
    }

    private func handles() async throws -> Set<UInt32> {
        let raw = try await checked(PTP.Op.getObjectHandles, [UInt32.max, 0, 0])
        guard let list = FujiArray.decodeValidated(raw), Set(list).count == list.count,
              !list.contains(0), !list.contains(.max) else { throw TetherError.invalidHandles }
        return Set(list).subtracting([FakeTetherCamera.liveView])
    }

    private func checked(_ op: UInt16, _ params: [UInt32] = [], sending: Data? = nil) async throws -> Data {
        let result = await camera.command(op, params, sending: sending)
        guard !result.responseMissing else { throw TetherError.unconfirmed }
        guard result.isOK else { throw CameraError.refused("simulated PTP command", code: result.code) }
        return result.data
    }

    private func read(_ prop: LiveProp) async throws -> UInt16 {
        let bytes = try await checked(PTP.Op.getDevicePropValue, [UInt32(prop.code)])
        guard bytes.count == 2 else { throw TetherError.unconfirmed }
        return LE.u16([UInt8](bytes), 0)
    }

    private func set(_ prop: LiveProp, _ value: UInt16) async throws {
        _ = try await checked(PTP.Op.setDevicePropValue, [UInt32(prop.code)], sending: PTPPack.u16(Int(value)))
    }

    private func press(_ code: UInt16) async throws {
        try await set(LiveProps.release, code)
        if code == LiveRelease.fullPressReleaseHalf { try Task.checkCancellation() }
        do { _ = try await checked(FakeTetherCamera.initiateCapture, [0, 0]) }
        catch where code == LiveRelease.fullPressReleaseHalf { throw TetherError.releaseUnconfirmed }
    }

    // No cancellation checks here. A cancelled rehearsal still lets go of the simulated shutter.
    func close() async throws {
        do {
            if await camera.halfPressed { try await press(LiveRelease.releaseHalf) }
            if await camera.priority == .pc { try await set(LiveProps.priorityMode, LivePriority.camera.rawValue) }
        } catch {
            await camera.close()
            throw error
        }
        await camera.close()
    }

    struct File {
        let handle: UInt32
        let suffix: String
        let data: Data
    }

    struct Pair {
        let alreadyThere: Int
        let files: [File]

        func save(into folder: URL) throws -> FujiTether.Frame {
            let fm = FileManager.default
            let name = "REHEARSAL-" + UUID().uuidString
            let staging = folder.appendingPathComponent(".\(name).partial", isDirectory: true)
            let destination = folder.appendingPathComponent(name, isDirectory: true)
            try Task.checkCancellation()
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            var saved: [FujiTether.Saved] = []
            for file in files {
                try Task.checkCancellation()
                let filename = "REHEARSAL." + file.suffix
                let url = staging.appendingPathComponent(filename)
                try file.data.write(to: url, options: .withoutOverwriting)
                let handle = try FileHandle(forWritingTo: url)
                do { try handle.synchronize() } catch { try? handle.close(); throw error }
                try handle.close()
                guard try Data(contentsOf: url) == file.data else { throw TetherError.verificationFailed }
                saved.append(.init(url: destination.appendingPathComponent(filename), bytes: file.data.count, handle: file.handle))
            }
            try Task.checkCancellation()
            try fm.moveItem(at: staging, to: destination)
            return .init(alreadyThere: alreadyThere, saved: saved)
        }
    }
}
