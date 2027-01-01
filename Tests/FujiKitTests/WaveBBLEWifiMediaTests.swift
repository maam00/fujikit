import Foundation
import Testing
@testable import FujiKit

@Suite("Shared Bluetooth camera sessions")
struct WaveBBLETests {
    private func registration(_ name: String) -> RegisteredCamera {
        RegisteredCamera(RememberedBLECamera(peripheralID: UUID(), name: name, mode: "secure", tokenHex: nil,
                                              identificationNumber: 0x20009607, adopted: false), tag: name)
    }

    @Test func migrateAndSwitchCameras() throws {
        let suite = "FujiKit.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        defaults.set(id.uuidString, forKey: "DialInBLECameraID")
        defaults.set("A", forKey: "DialInBLECameraTag")
        defaults.set("aabbccdd", forKey: "DialInBLECameraToken")
        defaults.set(true, forKey: "DialInBLECameraAdopted")
        let store = try #require(UserDefaultsBLECameraStore(suiteName: suite))
        let link = FujiBluetoothLink(store: store)
        let legacy = try #require(link.remembered)
        #expect(legacy.peripheralID == id)
        #expect(legacy.name == "A")
        #expect(legacy.mode == "basic")
        #expect(legacy.adopted)
        #expect(legacy.tokenHex == "aabbccdd")
        #expect(store.activeCameraID == id)
        let second = registration("B")
        store.save(second)
        let reopened = try #require(UserDefaultsBLECameraStore(suiteName: suite))
        #expect(reopened.load().count == 2)
        #expect(reopened.activeCamera == second)
        #expect(defaults.string(forKey: "DialInBLECameraID") == second.id.uuidString)
        #expect(defaults.object(forKey: "DialInBLECameraToken") == nil)
        #expect(defaults.integer(forKey: "DialInBLECameraIdentification") == 0x20009607)
        reopened.activeCameraID = id
        #expect(link.remembered == legacy)
        #expect(defaults.object(forKey: "DialInBLECameraIdentification") == nil)
        link.forget()
        #expect(link.remembered == nil)
        #expect(defaults.object(forKey: "DialInBLECameraID") == nil)
        #expect(store.load() == [second])
        store.activeCameraID = second.id
        #expect(link.remembered == second.camera)
        store.save([])
        #expect(reopened.load().isEmpty)
    }

    @Test func inMemoryCameras() {
        let store = InMemoryBLECameraStore()
        let a = registration("A"), b = registration("B")
        store.save([a, b, a])
        #expect(store.load() == [a, b])
        store.activeCameraID = b.id
        store.activeCameraID = UUID()
        #expect(store.activeCamera == b)
        var updated = b
        updated.camera.name = "B2"
        store.save(updated)
        store.remove(id: a.id)
        #expect(store.load() == [updated])
        #expect(FujiBluetoothLink(store: store).remembered?.name == "B2")
        store.activeCameraID = nil
        #expect(store.activeCamera == nil)
        #expect(InMemoryBLECameraStore().load().isEmpty)
    }

    @Test func pairingRetryStaysOnTarget() {
        let a = registration("A"), b = registration("B")
        let sightings = [a, b].map { entry in
            FujiBLESighting(id: entry.id, name: entry.camera.name, rssi: -50,
                            advert: FujiAdvert(kind: .reconnect, tag: entry.tag), lastSeen: Date())
        }
        func pick(_ candidates: [FujiBLESighting], pairing: Bool = false, retryID: UUID? = nil) -> UUID? {
            FujiBluetoothLink.preferredSighting(candidates, pairing: pairing, retryID: retryID,
                                                 selected: a, registrations: [a])?.id
        }
        #expect(pick(sightings) == a.id)
        #expect(pick(sightings, pairing: true) == b.id)
        #expect(pick(sightings, retryID: b.id) == b.id)
        #expect(pick([sightings[0]], retryID: b.id) == nil)
        #expect(pick([sightings[1]]) == nil)
    }

    @Test func multicast() async {
        let bytes = Data([1, 0])
        let events: [(String, FujiBLEEvent)] = [
            (FujiBLE.timeSyncRequest, .timeSyncRequested(bytes)), (FujiBLE.locationRequest, .locationRequested(bytes)),
            (FujiBLE.apState, .apStateChanged(bytes)), (FujiBLE.fileTransactionState, .fileTransactionState(bytes)),
            (FujiBLE.backupState, .backupState(bytes)), ("2A00", .characteristicUpdated(uuid: FujiBLE.deviceName, data: bytes))
        ]
        var hub: BLEEventHub? = BLEEventHub()
        var first = hub!.stream().makeAsyncIterator()
        var second = hub!.stream().makeAsyncIterator()
        for (key, _) in events { hub?.send(FujiBLEEvent(uuid: key.uppercased(), data: bytes)) }
        hub = nil
        for (_, expected) in events {
            let a = await first.next()
            let b = await second.next()
            #expect(a == expected)
            #expect(b == expected)
        }
        let end = await first.next()
        #expect(end == nil)
    }

    private func packets(_ fake: FakeFujiBLECamera) -> [Data] {
        fake.record.writes.filter { $0.characteristic == FujiBLE.shutter }.map(\.value)
    }

    @Test func serializedShutter() async throws {
        let fake = FakeFujiBLECamera()
        try await fake.connect(pairing: true, timeout: .seconds(1))
        defer { fake.disconnect() }
        let shutter = FujiBLEShutter(fake)
        try await shutter.halfPress()
        try await shutter.release()
        let command = Data([1, 0]), focus = Data([3, 0]), full = Data([2, 0]), release = Data([0, 0])
        #expect(packets(fake) == [command, focus, release])
        fake.shutterDelay = .milliseconds(1)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<10 { group.addTask { try await shutter.trigger() } }
            try await group.waitForAll()
        }
        try await shutter.toggleMovie()
        let shots = Array(repeating: [command, full, release], count: 11).flatMap { $0 }
        #expect(packets(fake) == [command, focus, release] + shots)
        let guarded = ReadOnlyGATT(fake)
        do {
            try await FujiBLEShutter(guarded).trigger()
            Issue.record("ReadOnlyGATT allowed a shutter write")
        } catch FujiBLEError.unsupported {}
        #expect(!guarded.blocked.isEmpty)
        #expect(packets(fake) == [command, focus, release] + shots)
    }

    @Test func cancelHeldFocusOnSharedSession() async throws {
        let fake = FakeFujiBLECamera()
        try await fake.connect(pairing: true, timeout: .seconds(1))
        defer { fake.disconnect() }
        _ = try await FujiBLEFlows.backupSettings(fake)
        let shutter = FujiBLEShutter(fake)
        let holding = Task { try await shutter.halfPress(for: .seconds(10)) }
        for _ in 0..<200 where packets(fake).count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        holding.cancel()
        do {
            try await holding.value
            Issue.record("Cancelled focus hold succeeded")
        } catch is CancellationError {}
        #expect(packets(fake) == [Data([1, 0]), Data([3, 0]), Data([0, 0])])
        #expect(fake.record.connections == 1)
        #expect(fake.record.backupsServed == 1)
        #expect(await fake.isLinkUp)
    }

    @Test func cancelAndTearDownShutter() async throws {
        let fake = FakeFujiBLECamera()
        try await fake.connect(pairing: true, timeout: .seconds(1))
        defer { fake.disconnect() }
        fake.shutterDelay = .seconds(10)
        let shutter = FujiBLEShutter(fake)
        let shot = Task { try await shutter.trigger() }
        for _ in 0..<200 where packets(fake).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        shot.cancel()
        do {
            try await shot.value
            Issue.record("Cancelled shutter succeeded")
        } catch is CancellationError {}
        #expect(packets(fake) == [Data([1, 0]), Data([0, 0])])
        fake.shutterDelay = .zero
        var holding: FujiBLEShutter? = FujiBLEShutter(fake)
        try await holding?.halfPress()
        holding = nil
        for _ in 0..<200 where packets(fake).count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(Array(packets(fake).suffix(3)) == [Data([1, 0]), Data([3, 0]), Data([0, 0])])
    }
}

/// Script complete object replies only. A non-answer to the MTP fast path forces ObjectInfo.
private actor WaveBCard: PTPTransport {
    let descriptions: [UInt32: PTPResult]
    let names: [UInt32: String]
    var reads: [PTPResult]
    private(set) var probed: [UInt32] = []
    private(set) var modes: [UInt32] = []

    init(descriptions: [UInt32: PTPResult], names: [UInt32: String] = [:], reads: [PTPResult] = []) {
        self.descriptions = descriptions
        self.names = names
        self.reads = reads
    }

    func open(timeout: Duration) async throws {}
    func close() async {}
    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        guard let first = params.first else { throw ImportError.invalid("Missing parameters") }
        switch operation {
        case PTP.Op.setDevicePropValue:
            modes.append(first)
            return PTPResult(code: PTP.Response.ok)
        case PTP.Op.getObjectPropValue:
            if params.last == UInt32(FujiWifiProp.objectFileName), let name = names[first] {
                return PTPResult(code: PTP.Response.ok, data: PTPPack.string(name))
            }
            return PTPResult(code: PTP.Response.operationNotSupported)
        case PTP.Op.getObjectInfo:
            probed.append(first)
            return descriptions[first] ?? PTPResult(code: PTP.Response.invalidObjectHandle)
        case PTP.Op.getPartialObject where !reads.isEmpty:
            return reads.removeFirst()
        default: throw ImportError.invalid("Unexpected command")
        }
    }
}

@Suite("Wi-Fi gallery and card catalog", .serialized)
struct WaveBWifiTests {
    private func info(_ name: String, size: Int = 1024) -> PTPResult {
        PTPResult(code: PTP.Response.ok, data: PTPObjectInfo.encode(layout: .fujiWifi, size: size, filename: name,
                                                                    captureDate: "20261009T123456"))
    }

    @Test func closedGallery() async {
        let camera = FujiWifiCamera()
        if case .disconnected(let reason) = await camera.probeLiveness() { #expect(!reason.isEmpty) }
        else { Issue.record("Closed camera should report disconnection") }
        #expect(await camera.keepAlive(idle: .zero) == false)
        #expect(await camera.gallery == nil)
    }

    @Test func liveness() async throws {
        let fake = FakeFujiWifiCamera(frames: FakeFujiWifiCamera.sampleCard(day: "2026-10-09"))
        let port = try await fake.start()
        defer { fake.stop() }
        let camera = FujiWifiCamera(config: .init(transport: .init(host: "127.0.0.1", port: port), reconnectPauses: []))
        try await camera.connect()
        let before = fake.record.commands.count
        #expect(await camera.probeLiveness(idle: .seconds(60)) == .busy)
        #expect(fake.record.commands.count == before)
        #expect(await camera.probeLiveness(idle: .zero) == .alive)
        #expect(fake.record.commands.last?.params == [0xD212])
        #expect(fake.record.commands.count == before + 1)
        await camera.close()
        if case .disconnected = await camera.probeLiveness(idle: .zero) {} else { Issue.record("Closed gallery pinged") }
    }

    @Test func busyWireAndDrop() async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.silentOperations = [PTP.Op.getPartialObject]
        let fake = FakeFujiWifiCamera(frames: FakeFujiWifiCamera.sampleCard(day: "2026-10-09"), behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        let camera = FujiWifiCamera(config: .init(transport: .init(host: "127.0.0.1", port: port), reconnectPauses: []))
        let items = try await camera.list(hint: .init(last: 1))
        let item = try #require(items.first)
        let reading = Task { try await camera.read(item, offset: 0, length: 512) }
        defer { reading.cancel() }
        for _ in 0..<200 where fake.record.commands.last?.op != PTP.Op.getPartialObject {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(fake.record.commands.last?.op == PTP.Op.getPartialObject)
        #expect(await camera.probeLiveness(idle: .zero) == .busy)
        reading.cancel()
        _ = await reading.result
        if case .disconnected = await camera.probeLiveness(idle: .zero) {} else { Issue.record("Dead wire reported alive") }
        await camera.close()
    }

    @Test func fastBrowseDownload() async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.answersObjectProps = false
        behavior.lieAboutSize = true
        let frames = FakeFujiWifiCamera.sampleCard(day: "2026-10-09", jpegBytes: 240_000)
        let fake = FakeFujiWifiCamera(frames: frames, behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        var config = FujiWifiCamera.Config(transport: .init(host: "127.0.0.1", port: port))
        config.fastBrowse = true
        let camera = FujiWifiCamera(config: config)
        let items = try await camera.list(hint: .init())
        let item = try #require(items.first { $0.kind == .jpeg })
        #expect(item.size == nil)
        let cached = try #require(CardCatalogFingerprint.capture(from: items))
        let before = fake.record.commands.filter { $0.op == PTP.Op.getObjectInfo }.count
        let match = try await camera.probeCatalog(cached)
        #expect(match == .unchanged)
        #expect(fake.record.commands.filter { $0.op == PTP.Op.getObjectInfo }.count == before + 3)
        #expect(fake.record.commands.filter { $0.params == [0xD621] }.count == 2)
        _ = try await camera.thumbnail(for: item)
        func sizes() -> [UInt8] {
            fake.record.sets.filter { $0.prop == 0xD226 || $0.prop == 0xD227 }.compactMap { $0.value.first }
        }
        #expect(sizes() == [0, 0])
        let dir = try TempDir.make("fast-browse")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent(item.name)
        let bytes = try await camera.download(item, to: target) { _, _ in }
        #expect(sizes() == [0, 0, 2, 1])
        let original = try #require(frames.first { $0.name == item.name })
        #expect(bytes == original.data.count)
        #expect(try Data(contentsOf: target) == original.data)
        await camera.close()
        #expect(sizes() == [0, 0, 2, 1, 0, 0])
    }

    @Test("A Photos copy cannot hide a Wi-Fi original with a deferred size", arguments: [false, true])
    func fastBrowsePhotosFirst(strict: Bool) async throws {
        let day = "2026-10-09"
        let root = try TempDir.make("fast-browse-original")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let small = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 4_000)
        let full = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 240_000)
        let photo = ImportItem(id: "photos:1", name: "DSCF0001.JPG", captured: CaptureTime.parsePTP(ptpDate(day)))
        let photos = ScriptedSource(route: .photos, items: [photo], bodies: [photo.id: small])
        var options = ImportOptions(since: day, thumbnails: false)
        let first = try await PhotoImporter.run(source: photos, library: library, options: options)
        #expect(first.saved.map(\.file) == [photo.name])

        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.answersObjectProps = false
        behavior.lieAboutSize = true
        let frame = FakeFujiWifiCamera.Frame(handle: 1, name: photo.name, data: full, date: ptpDate(day), resized: small)
        let fake = FakeFujiWifiCamera(frames: [frame], behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        var config = FujiWifiCamera.Config(transport: .init(host: "127.0.0.1", port: port))
        config.fastBrowse = true
        config.photoSize = strict ? .resized : .original
        let camera = FujiWifiCamera(config: config)
        let items = try await camera.list(hint: .init())
        let selected = try #require(items.first)
        #expect(selected.size == nil && selected.captured == photo.captured)
        let thumbs = try await PhotoImporter.importItems([selected], from: camera, into: library,
                                                        options: .init(thumbsOnly: true))
        #expect(thumbs.saved.isEmpty)
        #expect(fake.record.sets.filter { $0.prop == 0xD227 }.compactMap { $0.value.first } == [0])

        options.requireOriginal = strict
        let result = try await PhotoImporter.importItems([selected], from: camera, into: library, options: options)
        #expect(result.failures.isEmpty && result.plan.already == 0)
        #expect(result.saved.map(\.file) == ["DSCF0001_2.JPG"])
        #expect(await camera.photoSize == config.photoSize)
        let reads = fake.record.partials.count
        let again = try await PhotoImporter.importItems([selected], from: camera, into: library, options: options)
        await camera.close()
        #expect(again.plan.already == 1 && again.saved.isEmpty && again.failures.isEmpty)
        #expect(fake.record.partials.count == reads)
        let dir = library.folder(for: day)
        #expect(try Data(contentsOf: dir.appendingPathComponent(photo.name)) == small)
        #expect(try Data(contentsOf: dir.appendingPathComponent("DSCF0001_2.JPG")) == full)
        #expect(try await library.manifest(for: day).files.count == 2)
    }

    @Test("A third-party Wi-Fi source with deferred sizes must compare the downloaded bytes")
    func wrappedWifiPhotosFirst() async throws {
        let day = "2026-10-09"
        let root = try TempDir.make("wrapped-wifi")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let item = ImportItem(id: "1", name: "A.JPG", captured: CaptureTime.parsePTP(ptpDate(day)))
        let small = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 4_000)
        let full = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 240_000)
        let photos = ScriptedSource(route: .photos, items: [item], bodies: [item.id: small])
        let wifi = ScriptedSource(route: .wifi, items: [item], bodies: [item.id: full])
        _ = try await PhotoImporter.importItems([item], from: photos, into: library)
        let result = try await PhotoImporter.importItems([item], from: wifi, into: library)
        #expect(result.saved.first?.size == full.count)
        let again = try await PhotoImporter.importItems([item], from: wifi, into: library)
        #expect(again.saved.isEmpty && again.failures.isEmpty)
        #expect(try await library.manifest(for: day).files.count == 2)
    }

    @Test("Refused D227 cannot authorize an original or suppress a different download")
    func fastBrowsePlaceholder() async throws {
        let day = "2026-10-09"
        let root = try TempDir.make("fast-browse-placeholder")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let frames = FakeFujiWifiCamera.sampleCard(day: day, todayCount: 1, olderCount: 0)
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.answersObjectProps = false
        behavior.lieAboutSize = true
        behavior.refuseProps = [0xD227]
        let fake = FakeFujiWifiCamera(frames: frames, behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        var config = FujiWifiCamera.Config(transport: .init(host: "127.0.0.1", port: port))
        config.fastBrowse = true
        let camera = FujiWifiCamera(config: config)
        var options = ImportOptions(since: day, thumbnails: false)
        options.requireOriginal = true
        let strict = try await PhotoImporter.run(source: camera, library: library, options: options)
        #expect(strict.failures.count == 1 && strict.saved.isEmpty && fake.record.partials.isEmpty)

        options.requireOriginal = false
        let first = try await PhotoImporter.run(source: camera, library: library, options: options)
        #expect(first.saved.first?.size == frames[0].data.count)
        #expect(first.saved.first?.listedSize == nil)
        let again = try await PhotoImporter.run(source: camera, library: library, options: options)
        await camera.close()
        #expect(again.saved.isEmpty && again.failures.isEmpty)
        #expect(try await library.manifest(for: day).files.count == 1)
    }

    @Test("A stale selection fails on its own and leaves the valid original in the import")
    func staleSelectionDoesNotCancelBatch() async throws {
        let root = try TempDir.make("stale-selected")
        defer { try? FileManager.default.removeItem(at: root) }
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.answersObjectProps = false
        let frames = FakeFujiWifiCamera.sampleCard(day: "2026-10-09", todayCount: 2, olderCount: 0)
        let fake = FakeFujiWifiCamera(frames: frames, behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        var config = FujiWifiCamera.Config(transport: .init(host: "127.0.0.1", port: port))
        config.fastBrowse = true
        let camera = FujiWifiCamera(config: config)
        var items = try await camera.list(hint: .init()).filter { $0.kind == .jpeg }
        try #require(items.count == 2 && items.allSatisfy { $0.size == nil })
        items[1].name = "STALE.JPG"
        let result = try await PhotoImporter.importItems(items, from: camera, into: ImportLibrary(root: root))
        #expect(result.failedItems == [items[1]])
        let reads = fake.record.partials.count
        let retry = try await PhotoImporter.retryFailed(result, from: camera, into: ImportLibrary(root: root))
        #expect(retry.failedItems == [items[1]] && retry.saved.isEmpty)
        #expect(fake.record.partials.count == reads)
        let preview = try await PhotoImporter.importItems([items[1]], from: camera, into: ImportLibrary(root: root),
                                                         options: .init(dryRun: true))
        #expect(preview.failedItems.isEmpty && preview.failures.count == 1)
        await camera.close()
        #expect(!result.interrupted && result.saved.map(\.file) == [items[0].name])
        #expect(result.failures.map(\.name) == ["STALE.JPG"])
    }

    @Test func deferredSizeChecksHandleIdentity() async throws {
        let wire = WaveBCard(descriptions: [1: info("1.JPG")])
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi, handles: [1], fastBrowse: true)
        for stale in [ImportItem(id: "ptp:1", name: "OLD.JPG"),
                      ImportItem(id: "ptp:1", name: "1.JPG", captured: CaptureTime.parsePTP("20251009T123456"))] {
            await #expect(throws: ImportError.self) { try await card.resolveDeferredSize(stale, requireOriginal: true) }
        }
        await card.close()
    }

    @Test func deferredSizeRefresh() async throws {
        let bytes = Data(repeating: 0xAB, count: 1024)
        let wire = WaveBCard(descriptions: [1: info("1.JPG")], reads: [PTPResult(code: PTP.Response.ok, data: bytes)])
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi, handles: [1], fastBrowse: true)
        let items = try await card.list(hint: .init())
        let item = try #require(items.first)
        #expect(item.size == nil)
        #expect(await wire.modes.isEmpty)
        let dir = try TempDir.make("deferred-size")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent(item.name)
        let count = try await card.download(item, to: target) { _, _ in }
        #expect(count == bytes.count)
        #expect(try Data(contentsOf: target) == bytes)
        #expect(await wire.modes == [0xD226, 0xD227])
        #expect(await wire.probed == [1, 1])
        await card.close()
        #expect(await wire.modes == [0xD226, 0xD227, 0xD226, 0xD227])
    }

    @Test func isolatedDenialsDoNotForceReconnect() async throws {
        let denied = PTPResult(code: PTP.Response.accessDenied)
        let bytes = Data([1, 2, 3])
        let wire = WaveBCard(descriptions: [1: denied, 2: info("2.JPG"), 3: denied],
                             reads: [denied, PTPResult(code: PTP.Response.ok, data: bytes)])
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi, handles: [1, 2, 3])
        let items = try await card.list(hint: .init())
        #expect(items.count == 1)
        let item = try #require(items.first)
        let read = try await card.read(item, offset: 0, length: 3)
        #expect(read == bytes)
    }

    @Test func consecutiveRawRefusals() async throws {
        let denied = PTPResult(code: PTP.Response.accessDenied)
        let wire = WaveBCard(descriptions: [1: info("1.JPG"), 2: denied, 3: denied],
                             names: [2: "2.RAF", 3: "3.RAF"])
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi, handles: [1, 2, 3])
        let items = try await card.list(hint: .init())
        #expect(items.map(\.name) == ["1.JPG"])
    }

    @Test func accessDenied() async throws {
        let denied = PTPResult(code: PTP.Response.accessDenied)
        let wire = WaveBCard(descriptions: [1: denied, 2: denied, 3: info("3.JPG")])
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi, handles: [1, 2, 3])
        do {
            _ = try await card.list(hint: .init())
            Issue.record("A dropped gallery silently skipped both handles")
        } catch ImportError.link(let reason) { #expect(reason.contains("200F")) }

        for name in ["1.RAF", "1.JPG"] {
            let wire = WaveBCard(descriptions: [1: info(name)], reads: [denied, denied])
            let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi, handles: [1], fastBrowse: true)
            let items = try await card.list(hint: .init())
            let item = try #require(items.first)
            #expect(await wire.modes.isEmpty)
            do {
                _ = try await card.read(item, offset: 0, length: 32)
                Issue.record("AccessDenied returned photo data")
            } catch let error as ImportError {
                if item.kind == .raw { #expect(error == .refused("GetPartialObject", code: 0x200F)) }
                else { #expect(error.isLinkFailure) }
            }
            #expect(await wire.modes == [0xD226, 0xD227])
        }
    }

    @Test func fingerprintAndDelta() async throws {
        let handles: [UInt32] = [90, 74, 51, 12, 8, 5, 2]
        let items = handles.map { ImportItem(id: "ptp:\($0)", name: "\($0).JPG", captured: CaptureTime.parsePTP("20261009T123456")) }
        let old = Array(items.dropFirst(2))
        let cached = try #require(CardCatalogFingerprint.capture(from: old))
        let restored = try JSONDecoder().decode(CardCatalogFingerprint.self, from: JSONEncoder().encode(cached))
        #expect(restored == cached)
        #expect(cached.match(items: old) == .unchanged)
        #expect(cached.match(items: items) == .appended(newCount: 2))
        #expect(cached.sampleIndices(totalCount: 7) == [2, 4, 6])
        #expect(cached.match(items: []) == .changed)
        #expect(cached.match(items: Array(old.dropLast())) == .changed)
        #expect(cached.match(totalCount: 5, samples: []) == .changed)
        #expect(CardCatalogFingerprint.capture(from: []) == nil)
        var swapped = items
        swapped[4].captured = nil
        #expect(cached.match(items: swapped) == .changed)
        swapped = old
        swapped[0].name = "new.JPG"
        #expect(cached.match(items: swapped) == .changed)
        swapped = old
        swapped[4].id = "ptp:1"
        #expect(cached.match(items: swapped) == .changed)
        for count in 1...2 {
            let small = Array(old.suffix(count))
            let sample = try #require(CardCatalogFingerprint.capture(from: small))
            #expect(sample.match(items: small) == .unchanged)
            #expect(sample.match(items: items) == .appended(newCount: items.count - count))
        }
        let wire = WaveBCard(descriptions: Dictionary(uniqueKeysWithValues: handles.map { ($0, info("\($0).JPG")) }))
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi, fastBrowse: true)
        let result = try await card.probeCatalog(cached, handles: handles)
        #expect(result == .appended(newCount: 2))
        #expect(await wire.probed == [51, 8, 2])
        if case .appended(let count) = result {
            let delta = try await card.list(hint: .init(last: count))
            #expect(delta.map(\.id) == ["ptp:90", "ptp:74"])
            #expect(await wire.probed == [51, 8, 2, 90, 74])
            #expect(await wire.modes.isEmpty)
        }
    }
}

@Suite("HEIF, RAF and QuickTime metadata")
struct WaveBMediaTests {
    private func be(_ value: UInt64, _ width: Int = 4) -> Data {
        Data((0..<width).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    private func box(_ type: String, _ payload: Data, large: Bool = false) -> Data {
        var bytes = be(large ? 1 : UInt64(8 + payload.count)) + Data(type.utf8)
        if large { bytes += be(UInt64(16 + payload.count), 8) }
        return bytes + payload
    }

    private func full(_ version: UInt8) -> Data { Data([version, 0, 0, 0]) }

    private func heif(embedded: Bool, badOffset: Bool = false) -> Data {
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:10:09 12:34:56", offset: "+02:00",
                                      payloadBytes: 0, filmMode: 0x600, saturation: 128)
        // APP1 starts at 2. Its length includes its own two bytes, excluding the marker.
        let end = 4 + (Int(jpeg[4]) << 8) + Int(jpeg[5])
        let exif = be(6) + jpeg.subdata(in: 6..<end)
        let type = box("ftyp", Data("isom".utf8) + be(0) + Data("heix".utf8))
        let id = embedded ? be(70_000) : be(7, 2)
        let info = box("infe", full(embedded ? 3 : 2) + id + be(0, 2) + Data("Exif\0".utf8))
        let entries = box("iinf", full(embedded ? 1 : 0) + be(1, embedded ? 4 : 2) + info)
        if embedded {
            var loc = full(2) + Data([0x88, 0x44]) + be(1) + id
            loc += be(1, 2) + be(0, 2) + be(1) + be(2, 2)
            loc += be(0) + be(badOffset ? UInt64.max : 1, 8) + be(10, 8)
            loc += be(0) + be(11, 8) + be(UInt64(exif.count - 10), 8)
            let payload = box("idat", Data([0, 0]) + exif)
            return type + box("meta", full(0) + entries + box("iloc", loc) + payload, large: true)
        }
        func metadata(_ offset: UInt64) -> Data {
            var loc = full(0) + Data([0x44, 0]) + be(1, 2) + id
            loc += be(0, 2) + be(1, 2) + be(offset) + be(UInt64(exif.count))
            return box("meta", full(0) + box("iloc", loc) + entries)
        }
        let offset = UInt64(type.count + metadata(0).count + 8)
        return type + metadata(badOffset ? 0xFFFF_FFFF : offset) + box("mdat", exif + Data(count: 90_000))
    }

    @Test func heifExif() throws {
        for embedded in [false, true] {
            let file = heif(embedded: embedded)
            let head = (Data([9, 8]) + file).dropFirst(2).prefix(65_536)
            let info = try #require(ExifReader.read(head))
            #expect(info.isX100VI)
            #expect(info.captured?.iso == "2026-10-09T12:34:56+02:00")
            #expect(info.fujiFilmMode == 0x600)
            #expect(info.fujiSaturation == 128)
            #expect(info.fuji?.ints[0x1401] == [0x600])
            #expect(ExifReader.heifThumbnail(head) == Data([255, 216, 255, 217]))
            #expect(ExifReader.read(heif(embedded: embedded, badOffset: true)) == nil)
            for length in 0..<min(350, file.count) {
                _ = ExifReader.read(file.prefix(length))
            }
        }
    }

    @Test func separateJPEGThumbnail() {
        let thumb = Data([255, 216, 7, 8, 9, 255, 217])
        let type = box("ftyp", Data("mif1".utf8) + be(0))
        let info = box("infe", full(2) + be(2, 2) + be(0, 2) + Data("jpeg\0".utf8))
        let entries = box("iinf", full(0) + be(1, 2) + info)
        let primary = box("pitm", full(0) + be(1, 2))
        let reference = box("iref", full(0) + box("thmb", be(2, 2) + be(1, 2) + be(1, 2)))
        var loc = full(1) + Data([0x44, 0]) + be(1, 2) + be(2, 2) + be(1, 2)
        loc += be(0, 2) + be(1, 2) + be(0) + be(UInt64(thumb.count))
        let payload = entries + primary + reference + box("iloc", loc) + box("idat", thumb)
        let data = type + box("meta", full(0) + payload)
        #expect(ExifReader.heifThumbnail(data) == thumb)
        #expect(ExifReader.read(data) == nil)
    }

    @Test func rawPreview() {
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:10:09 12:34:56", payloadBytes: 300_000)
        let raw = SyntheticJPEG.raf(embedding: jpeg)
        #expect(ExifReader.rafThumbnail(raw.prefix(65_536)) == Data([255, 216, 255, 217]))
        let preview = Data([255, 216, 255, 218, 0, 2, 4, 5, 255, 217])
        let small = SyntheticJPEG.raf(embedding: preview, cfaBytes: 0)
        #expect(ExifReader.rafThumbnail(small) == preview)
        #expect(ExifReader.rafThumbnail(small.dropLast()) == nil)
        #expect(ExifReader.rafThumbnail(raw.prefix(91)) == nil)
    }

    @Test func movieHeaders() throws {
        let image = Data([255, 216, 9, 8, 7, 255, 217])
        let user = box("udta", box("MVTG", be(17) + image + be(0)))
        let type = box("ftyp", Data("qt  ".utf8) + be(0))
        for version: UInt8 in [0, 1] {
            let width = version == 0 ? 4 : 8
            let seconds: UInt64 = version == 0 ? 1_780_000_000 : 2_400_000_000
            let duration: UInt64 = version == 0 ? 7_500 : 5_000_000_000
            var timing = full(version) + be(seconds + 2_082_844_800, width) + be(0, width)
            timing += be(600) + be(duration, width)
            let payload = box("mvhd", timing, large: true) + box("free", Data()) + user
            let file = type + box("moov", payload, large: version == 1)
            let info = try #require(FujiMovieProbe.read((Data([0]) + file).dropFirst()))
            #expect(info.durationSeconds == Double(duration) / 600)
            #expect(info.created == Date(timeIntervalSince1970: Double(seconds)))
            #expect(info.thumbnailJPEG == image)
            for n in 0..<file.count {
                #expect(FujiMovieProbe.read(file.prefix(n)) == nil)
            }
        }
        let unset = full(0) + be(0, 8) + be(0) + be(0xFFFF_FFFF)
        let unknown = try #require(FujiMovieProbe.read(box("moov", box("mvhd", unset))))
        #expect(unknown.created == nil)
        #expect(unknown.durationSeconds == nil)
        #expect(unknown.thumbnailJPEG == nil)
        #expect(FujiMovieProbe.read(box("moov", box("MVTG", image))) == nil)
        #expect(FujiMovieProbe.read(box("moov", box("udta", box("MVTG", image.dropLast())))) == nil)
    }

    @Test func malformedBoxes() {
        let huge = be(1) + Data("moov".utf8) + be(UInt64.max, 8)
        let bad = [Data(), huge, be(0) + Data("moov".utf8), be(7) + Data("meta".utf8),
                   be(1) + Data("meta".utf8) + be(8, 8), box("moov", box("mvhd", Data(count: 6)))]
        for bytes in bad {
            #expect(FujiMovieProbe.read(bytes) == nil)
            #expect(ExifReader.read(bytes) == nil)
            #expect(ExifReader.heifThumbnail(bytes) == nil)
        }
        var nested = box("MVTG", Data([255, 216, 255, 217]))
        for _ in 0..<80 { nested = box("udta", nested) }
        #expect(FujiMovieProbe.read(box("moov", nested)) == nil)
        var siblings = Data()
        for _ in 0..<1100 { siblings += box("free", Data()) }
        let movie = box("moov", box("mvhd", Data(count: 20)))
        #expect(FujiMovieProbe.read(siblings + movie) == nil)
        var fuzz = heif(embedded: true)
        for index in fuzz.indices {
            let byte = fuzz[index]
            fuzz[index] = 0xFF
            _ = ExifReader.read(fuzz)
            _ = ExifReader.heifThumbnail(fuzz)
            fuzz[index] = byte
        }
    }
}
