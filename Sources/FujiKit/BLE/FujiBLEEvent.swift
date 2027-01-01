import Foundation
import Synchronization

/// A copy of an unsolicited notification. Observing events never consumes the GATT flow's FIFO.
public enum FujiBLEEvent: Sendable, Equatable {
    case timeSyncRequested(Data)
    case locationRequested(Data)
    case apStateChanged(Data)
    case fileTransactionState(Data)
    case backupState(Data)
    case characteristicUpdated(uuid: String, data: Data)

    public init(uuid: String, data: Data) {
        let key = FujiBLE.normalize(uuid)
        switch key {
        case FujiBLE.timeSyncRequest: self = .timeSyncRequested(data)
        case FujiBLE.locationRequest: self = .locationRequested(data)
        case FujiBLE.apState: self = .apStateChanged(data)
        case FujiBLE.fileTransactionState: self = .fileTransactionState(data)
        case FujiBLE.backupState: self = .backupState(data)
        default: self = .characteristicUpdated(uuid: key, data: data)
        }
    }
}

final class BLEEventHub: Sendable {
    private let observers = Mutex<[UUID: AsyncStream<FujiBLEEvent>.Continuation]>([:])

    func stream() -> AsyncStream<FujiBLEEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<FujiBLEEvent>.makeStream(bufferingPolicy: .bufferingNewest(512))
        continuation.onTermination = { [weak self] _ in
            self?.observers.withLock { _ = $0.removeValue(forKey: id) }
        }
        observers.withLock { $0[id] = continuation }
        return stream
    }

    func send(_ event: FujiBLEEvent) {
        // Yield and finish outside the lock. Either can run termination callbacks.
        for observer in observers.withLock({ Array($0.values) }) { observer.yield(event) }
    }

    deinit {
        for observer in observers.withLock({ Array($0.values) }) { observer.finish() }
    }
}
