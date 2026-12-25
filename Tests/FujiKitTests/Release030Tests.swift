// Tests for v0.3.0: iOS SDK ergonomics, FIFO PTP/IP serialization, selective import & manifest reconcile,
// EXIF 2.32 GPS/lens/URL reading, honest photo -> Recipe extraction, and expanded MCP server catalog.
import Foundation
import Synchronization
import Testing
@testable import FujiKit

private final class SpyPhotoSource: PhotoSource, @unchecked Sendable {
    let route = ImportRoute.folder
    let items: [ImportItem]
    let payload: Data
    private let listCount = Mutex(0)
    private let downloads = Mutex<[String]>([])

    var listCalls: Int { listCount.withLock { $0 } }
    var downloadedNames: [String] { downloads.withLock { $0 } }

    init(items: [ImportItem], payload: Data) {
        self.items = items
        self.payload = payload
    }

    func list(hint: ListHint) async throws -> [ImportItem] {
        listCount.withLock { $0 += 1 }
        return items
    }

    func thumbnail(for item: ImportItem) async throws -> Data? { nil }
    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? { nil }

    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        downloads.withLock { $0.append(item.name) }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: destination)
        progress(payload.count, payload.count)
        return payload.count
    }

    func close() async {}
}

@Suite("v0.3.0 SDK ergonomics, EXIF extraction, and MCP")
struct Release030Tests {
    // MARK: 1. Surgical iOS SDK Ergonomics

    @Test("FujiAdvert.allowsPairingAttempt is public and matches pairing rules")
    func advertAllowsPairingAttemptIsPublic() {
        #expect(FujiAdvert(kind: .basicPairing, tag: "01020304", token: Data([1, 2, 3, 4])).allowsPairingAttempt)
        #expect(!FujiAdvert(kind: .basicPairing, tag: "", token: Data([1, 2])).allowsPairingAttempt)
        #expect(FujiAdvert(kind: .securePairing, tag: "1D7B8").allowsPairingAttempt)
        #expect(FujiAdvert(kind: .reconnect, tag: "1D7B8").allowsPairingAttempt)
        #expect(!FujiAdvert(kind: .basic, tag: "").allowsPairingAttempt)
        #expect(!FujiAdvert(kind: .basicStandby, tag: "").allowsPairingAttempt)
        #expect(!FujiAdvert(kind: .other, tag: "").allowsPairingAttempt)
    }

    @Test("CameraLinking exposes readSlots() and deviceInfo on CameraLink and MockCameraLink")
    func cameraLinkingReadSlotsAndDeviceInfo() async throws {
        // Real CameraLink over FakePTPCamera
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.seed(slot: 2, recipe: Recipe(name: "Night Street", filmSim: .classicNeg))
        let link: any CameraLinking = CameraLink(transport: fake, timing: .immediate)
        #expect(await link.deviceInfo == nil)
        let backup = try await link.readSlots()
        #expect(backup.slots.count == 7)
        #expect(backup.slots[1].name == "Night Street")
        let info = try #require(await link.deviceInfo)
        #expect(info.model == "X100VI")
        #expect(info.deviceVersion == "1.32")
        #expect(info.serialNumber == "12345678")

        // MockCameraLink
        let mock: any CameraLinking = MockCameraLink(searchDelay: .zero, perSlot: .zero)
        #expect(await mock.deviceInfo == nil)
        _ = try await mock.load(looks: [Recipe(name: "Mock Look", filmSim: .velvia)])
        let mockBackup = try await mock.readSlots()
        #expect(mockBackup.slots.count == 7)
        #expect(mockBackup.slots[0].name == "Mock Look")
        let mockInfo = try #require(await mock.deviceInfo)
        #expect(mockInfo.model == "X100VI")
        #expect(mockInfo.deviceVersion == "mock")
    }

    @Test("FujiPTPIPTransport serializes concurrent requests in FIFO order instead of throwing wireBusy")
    func ptpipSerializesConcurrentRequests() async throws {
        let fake = FakeFujiWifiCamera(frames: [])
        let port = try await fake.start()
        defer { fake.stop() }
        let transport = FujiPTPIPTransport(config: .init(
            host: "127.0.0.1", port: port, connectTimeout: .seconds(2), readTimeout: .seconds(5), initAttempts: 1
        ))
        try await transport.open(timeout: .seconds(2))

        // Fire 4 concurrent GetDevicePropValue requests over the single command socket.
        let results = try await withThrowingTaskGroup(of: PTPResult.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await transport.transact(PTP.Op.getDevicePropValue, params: [UInt32(FujiWifiProp.events)], dataOut: nil, timeout: .seconds(5))
                }
            }
            var out: [PTPResult] = []
            for try await r in group { out.append(r) }
            return out
        }
        #expect(results.count == 4)
        #expect(results.allSatisfy { $0.isOK })
        await transport.close()
    }

    @Test("PhotoImporter.importItems imports only selected items without re-listing, and ImportLibrary.reconcile unblocks deleted files")
    func selectiveImportAndManifestReconcile() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fujikit-030-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 10:00:00", payloadBytes: 256)
        let captured = CaptureTime.parseEXIF("2026:12:24 10:00:00")!
        let item1 = ImportItem(id: "1", name: "DSCF0001.JPG", size: jpeg.count, captured: captured)
        let item2 = ImportItem(id: "2", name: "DSCF0002.JPG", size: jpeg.count, captured: captured)
        let item3 = ImportItem(id: "3", name: "DSCF0003.JPG", size: jpeg.count, captured: captured)
        let src = SpyPhotoSource(items: [item1, item2, item3], payload: jpeg)
        let lib = ImportLibrary(root: tmp)

        var opts = ImportOptions()
        opts.since = "2099-01-01" // importItems ignores date filter since user explicitly picked items
        opts.thumbnails = false
        let summary = try await PhotoImporter.importItems([item2], from: src, into: lib, options: opts)
        #expect(src.listCalls == 0)
        #expect(src.downloadedNames == ["DSCF0002.JPG"])
        #expect(summary.saved.map(\.file) == ["DSCF0002.JPG"])

        // Deleting the imported file leaves a stale manifest entry until reconcile() prunes it.
        let fileURL = lib.folder(for: "2026-12-24").appendingPathComponent("DSCF0002.JPG")
        try FileManager.default.removeItem(at: fileURL)
        let blocked = try await PhotoImporter.importItems([item2], from: src, into: lib, options: opts)
        #expect(blocked.saved.isEmpty && blocked.plan.already == 1)

        let pruned = try await lib.reconcileAll()
        #expect(pruned == 1)
        let reimported = try await PhotoImporter.importItems([item2], from: src, into: lib, options: opts)
        #expect(reimported.saved.map(\.file) == ["DSCF0002.JPG"])

        // Explicit removeEntry removes a single record cleanly.
        let removed = try await lib.removeEntry(file: "DSCF0002.JPG", day: "2026-12-24")
        #expect(removed)
        #expect(try await lib.manifest(for: "2026-12-24").files.isEmpty)
    }

    // MARK: 2. EXIF 2.32 & URL Reading

    @Test("ExifReader.read(url:) reads focal length, lens model, and GPS (including S/W signs) from JPEG and RAF")
    func exifReaderReadsEXIF232AndURL() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fujikit-exif-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let gps = ExifInfo.GPSInfo(latitude: -33.8688, longitude: -151.2093, altitude: -12.5)
        let shot = SyntheticJPEG.Shot(
            iso: 400,
            exposure: (1, 250),
            fNumber: (20, 10),
            focalLength: (230, 10),
            focalLength35mm: 35,
            lensModel: "FUJINON 23mm F2",
            gps: gps
        )
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 14:15:16", offset: "-05:00", filmMode: 0x600, shot: shot)
        let jpgURL = tmp.appendingPathComponent("DSCF0100.JPG")
        let rafURL = tmp.appendingPathComponent("DSCF0100.RAF")
        try jpeg.write(to: jpgURL)
        try SyntheticJPEG.raf(embedding: jpeg).write(to: rafURL)

        for url in [jpgURL, rafURL] {
            let info = try #require(ExifReader.read(url: url))
            #expect(info.focalLength == 23.0)
            #expect(info.focalLength35mm == 35)
            #expect(info.lensModel == "FUJINON 23mm F2")
            let parsedGPS = try #require(info.gps)
            #expect(abs(parsedGPS.latitude - gps.latitude) < 0.0002)
            #expect(abs(parsedGPS.longitude - gps.longitude) < 0.0002)
            #expect(abs((parsedGPS.altitude ?? 0) - (-12.5)) < 0.05)
        }
    }

    // MARK: 3. Honest Photo -> Recipe Extraction

    @Test("ExifReader.extractRecipe reconstructs a complete color recipe cleanly from JPEG and RAF")
    func extractCompleteColorRecipe() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fujikit-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let shot = SyntheticJPEG.Shot(note: [
            0x1001: .shorts([0x82]),         // Sharpness -1
            0x1002: .shorts([0xFF0]),        // Kelvin
            0x1003: .shorts([0x100]),        // Color +2
            0x1005: .shorts([5400]),         // 5400K
            0x100A: .slongs([60, -80]),      // WB Shift R+3 B-4
            0x100E: .shorts([0x2E0]),        // High ISO NR -4
            0x100F: .slongs([-2000]),        // Clarity -2
            0x1040: .slongs([-32]),          // Shadow +2.0 (-(-32)/16)
            0x1041: .slongs([24]),           // Highlight -1.5 (-(24)/16)
            0x1047: .shorts([32]),           // Grain Weak
            0x104C: .shorts([32]),           // Grain Large
            0x1048: .shorts([64]),           // Color Chrome Strong
            0x104E: .shorts([32]),           // Color Chrome FX Blue Weak
            0x1402: .shorts([0x1]),          // Manual DR
            0x1403: .shorts([200]),          // DR200
        ])
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 12:00:00", filmMode: 0x600, shot: shot)
        let rafURL = tmp.appendingPathComponent("TokyoWalk.RAF")
        try SyntheticJPEG.raf(embedding: jpeg).write(to: rafURL)

        let extracted = try ExifReader.extractRecipe(from: rafURL, name: "Tokyo Walk")
        #expect(extracted.warnings.isEmpty)
        #expect(extracted.unmappedTags.isEmpty)
        #expect(extracted.cameraModel == "X100VI")
        let r = try #require(extracted.recipe)
        #expect(r.name == "Tokyo Walk")
        #expect(r.filmSim == .classicChrome)
        #expect(r.grain == .weakLarge)
        #expect(r.colorChrome == .strong)
        #expect(r.colorChromeFxBlue == .weak)
        #expect(r.whiteBalance == .kelvin)
        #expect(r.kelvin == 5400)
        #expect(r.wbShiftR == 3)
        #expect(r.wbShiftB == -4)
        #expect(r.dynamicRange == .dr200)
        #expect(r.highlight == -1.5)
        #expect(r.shadow == 2.0)
        #expect(r.color == 2)
        #expect(r.sharpness == -1)
        #expect(r.noiseReduction == -4)
        #expect(r.clarity == -2)
        try r.validate(for: "X100VI")
    }

    @Test("ExifInfo.extractRecipe reports honest caveats for mono tint, DR Auto, D-Range Priority, unrepresentable WB, and unknown codes")
    func extractHonestCaveatsAndErrors() throws {
        let shot = SyntheticJPEG.Shot(note: [
            0x1001: .shorts([0x9999]),       // Unknown sharpness code -> unmappedTags
            0x1002: .shorts([0x1]),          // Auto White Priority -> warning
            0x1047: .shorts([0]),            // Grain Off
            0x1049: .sbytes([4]),            // Mono WC +4
            0x104B: .sbytes([-2]),           // Mono MG -2
            0x1402: .shorts([0x0]),          // DR Auto -> warning
            0x1403: .shorts([400]),          // Applied DR400
            0x1443: .shorts([2]),            // D-Range Priority Fixed
            0x1445: .shorts([2]),            // Strong
        ])
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 12:30:00", saturation: 0x501, shot: shot) // Acros+R
        let info = try #require(ExifReader.read(jpeg))
        let extracted = try info.extractRecipe(name: "Acros Mood")

        let r = try #require(extracted.recipe)
        #expect(r.filmSim == .acrosR)
        #expect(r.whiteBalance == .auto)
        #expect(r.dynamicRange == .dr400)
        #expect(extracted.monoWarmCool == 4)
        #expect(extracted.monoMagentaGreen == -2)
        #expect(extracted.dRangePriority == "Strong")
        #expect(extracted.unmappedTags.contains { $0.contains("0x1001") })
        #expect(extracted.warnings.contains { $0.contains("Auto White Priority") })
        #expect(extracted.warnings.contains { $0.contains("D-Range Priority") })
        #expect(extracted.warnings.contains { $0.contains("DR Auto") })
        #expect(extracted.warnings.contains { $0.contains("Monochromatic Color") })

        // Stripped Lightroom/social JPEG (no MakerNote) throws a clear error.
        let stripped = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 12:30:00")
        let strippedInfo = try #require(ExifReader.read(stripped))
        #expect(throws: CameraError.self) {
            _ = try strippedInfo.extractRecipe()
        }
    }

    // MARK: 4. Expanded MCP Server Catalog & Annotations

    @Test("MCPServer v0.4.0 exposes all 17 tools with accurate annotations and inline JSON schemas")
    func mcpCatalogAndAnnotations() {
        let byName = Dictionary(uniqueKeysWithValues: MCPServer.defaultTools.map { ($0.name, $0) })
        let expected: Set<String> = [
            "fuji_info", "fuji_show", "fuji_diff", "fuji_backup", "fuji_settings_probe",
            "fuji_extract", "fuji_look_counts", "fuji_project", "fuji_propose_load", "fuji_propose_set",
            "fuji_load", "fuji_set", "fuji_restore",
            "fuji_look_live", "fuji_look_restore",
            "fuji_import_wifi", "fuji_rawconv",
        ]
        #expect(Set(byName.keys) == expected)

        // Read-only annotations
        for name in ["fuji_info", "fuji_show", "fuji_diff", "fuji_settings_probe", "fuji_extract", "fuji_look_counts", "fuji_project", "fuji_propose_load", "fuji_propose_set"] {
            #expect(byName[name]?.readOnly == true, "\(name) should be readOnly")
            #expect(byName[name]?.destructive == false, "\(name) should not be destructive")
        }
        // Local file writes (camera read-only)
        for name in ["fuji_backup", "fuji_rawconv", "fuji_import_wifi"] {
            #expect(byName[name]?.readOnly == false, "\(name) writes locally so readOnly must be false")
            #expect(byName[name]?.destructive == false)
        }
        // Camera state mutations
        for name in ["fuji_load", "fuji_set", "fuji_restore", "fuji_look_live", "fuji_look_restore"] {
            #expect(byName[name]?.readOnly == false)
            #expect(byName[name]?.destructive == true, "\(name) mutates camera state so destructive must be true")
        }
        // Inline recipes + targeted slots on fuji_load
        let loadProps = byName["fuji_load"]?.inputSchema.objectValue?["properties"]?.objectValue
        #expect(loadProps?["recipes"] != nil)
        #expect(loadProps?["slots"] != nil)
        #expect(loadProps?["protected_slots"] != nil)
    }
}
