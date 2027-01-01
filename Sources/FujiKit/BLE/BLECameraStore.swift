import Foundation
import Synchronization

/// One pairing, including the advertisement tag used to recognize a reconnect.
/// The ID defaults to the peripheral UUID and stays stable if an adopted body changes UUID.
public struct RegisteredCamera: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var camera: RememberedBLECamera
    public var tag: String

    public init(_ camera: RememberedBLECamera, tag: String = "", id: UUID? = nil) {
        self.id = id ?? camera.peripheralID ?? UUID()
        self.camera = camera
        self.tag = tag
    }
}

/// Implement one synchronous transaction so two links can update different pairings without
/// losing each other's changes. Don't call the store again inside the transaction.
public protocol BLECameraStoring: Sendable {
    func withCameras<T>(_ body: (inout [RegisteredCamera], inout UUID?) -> T) -> T
}

extension BLECameraStoring {
    public func load() -> [RegisteredCamera] { withCameras { cameras, _ in cameras } }

    public var activeCameraID: UUID? {
        get { withCameras { _, active in active } }
        nonmutating set {
            withCameras { cameras, active in
                if newValue == nil || cameras.contains(where: { $0.id == newValue }) { active = newValue }
            }
        }
    }

    public var activeCamera: RegisteredCamera? {
        withCameras { cameras, active in cameras.first { $0.id == active } }
    }

    /// Replace the collection, preserving selection when possible.
    public func save(_ cameras: [RegisteredCamera]) {
        withCameras { stored, active in
            var seen = Set<UUID>()
            stored = cameras.filter { seen.insert($0.id).inserted }
            if !stored.contains(where: { $0.id == active }) { active = stored.first?.id }
        }
    }

    /// Insert or refresh a pairing and select it for the next connection.
    public func save(_ camera: RegisteredCamera) {
        withCameras { stored, active in
            if let index = stored.firstIndex(where: { $0.id == camera.id }) {
                stored[index] = camera
            } else {
                stored.append(camera)
            }
            active = camera.id
        }
    }

    public func remove(id: UUID) {
        withCameras { stored, active in
            stored.removeAll { $0.id == id }
            if active == id { active = nil }
        }
    }
}

private struct CameraRecords: Codable, Equatable, Sendable {
    var cameras: [RegisteredCamera] = []
    var active: UUID?
}

public final class InMemoryBLECameraStore: BLECameraStoring {
    private let records = Mutex(CameraRecords())

    public init() {}

    public func withCameras<T>(_ body: (inout [RegisteredCamera], inout UUID?) -> T) -> T {
        records.withLock { body(&$0.cameras, &$0.active) }
    }
}

/// Persists all pairings together. The original Dial In keys continue to mirror the active
/// camera so older app versions can still reconnect. Pass a suite name for isolated storage.
public struct UserDefaultsBLECameraStore: BLECameraStoring {
    private static let lock = NSRecursiveLock()
    private static let recordsKey = "FujiKit.BLECameraStore.v1"
    private let suiteName: String?

    public init() { suiteName = nil }

    public init?(suiteName: String) {
        guard UserDefaults(suiteName: suiteName) != nil else { return nil }
        self.suiteName = suiteName
    }

    public func withCameras<T>(_ body: (inout [RegisteredCamera], inout UUID?) -> T) -> T {
        // Serialize read/modify/write across store instances, including multiple default links.
        Self.lock.withLock {
            let defaults = suiteName.map { UserDefaults(suiteName: $0)! } ?? .standard
            var records = defaults.data(forKey: Self.recordsKey).flatMap {
                try? JSONDecoder().decode(CameraRecords.self, from: $0)
            } ?? CameraRecords()
            var migrated = false
            if defaults.object(forKey: Self.recordsKey) == nil, let legacy = Self.legacyCamera(defaults) {
                records = CameraRecords(cameras: [legacy], active: legacy.id)
                migrated = true
            }
            let previous = records
            let result = body(&records.cameras, &records.active)
            if migrated || previous != records, let encoded = try? JSONEncoder().encode(records) {
                defaults.set(encoded, forKey: Self.recordsKey)
                Self.mirror(records.cameras.first { $0.id == records.active }, in: defaults)
            }
            return result
        }
    }

    private static func legacyCamera(_ defaults: UserDefaults) -> RegisteredCamera? {
        let id = defaults.string(forKey: "DialInBLECameraID").flatMap(UUID.init(uuidString:))
        let token = defaults.string(forKey: "DialInBLECameraToken")
        let number = defaults.integer(forKey: "DialInBLECameraIdentification")
        guard id != nil || token != nil || number != 0 else { return nil }
        let tag = defaults.string(forKey: "DialInBLECameraTag")
        let camera = RememberedBLECamera(
            peripheralID: id, name: defaults.string(forKey: "DialInBLECameraName") ?? tag ?? "Fujifilm",
            mode: defaults.string(forKey: "DialInBLECameraMode") ?? (token != nil ? "basic" : number != 0 ? "secure" : ""),
            tokenHex: token, identificationNumber: number == 0 ? nil : UInt32(truncatingIfNeeded: number),
            adopted: defaults.bool(forKey: "DialInBLECameraAdopted"))
        return RegisteredCamera(camera, tag: tag ?? "")
    }

    private static func mirror(_ entry: RegisteredCamera?, in defaults: UserDefaults) {
        let camera = entry?.camera
        defaults.set(camera?.peripheralID?.uuidString, forKey: "DialInBLECameraID")
        defaults.set(entry?.tag.isEmpty == false ? entry?.tag : nil, forKey: "DialInBLECameraTag")
        defaults.set(camera?.name, forKey: "DialInBLECameraName")
        defaults.set(camera?.mode, forKey: "DialInBLECameraMode")
        defaults.set(camera?.tokenHex, forKey: "DialInBLECameraToken")
        defaults.set(camera?.identificationNumber.map { Int($0) }, forKey: "DialInBLECameraIdentification")
        defaults.set(camera?.adopted, forKey: "DialInBLECameraAdopted")
    }
}
