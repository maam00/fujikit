import Foundation
import Testing
@testable import FujiKit

/// Pass through the real fake-camera state machine, changing only the selected replies.
private actor RawReplies: PTPTransport {
    let camera: FakeRawConvCamera
    var lists: [Int: Data] = [:]
    var missing: UInt16?
    var listIndex = 0

    init(bytes: Data? = nil, lists: [Int: Data] = [:], missing: UInt16? = nil) {
        var config = FakeRawConvCamera.Config()
        config.pollsUntilReady = 0
        if let bytes { config.renderBytes = bytes }
        camera = FakeRawConvCamera(config: config)
        self.lists = lists
        self.missing = missing
    }

    func open(timeout: Duration) async throws { try await camera.open(timeout: timeout) }
    func close() async { await camera.close() }

    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        var result = try await camera.transact(op, params: params, dataOut: dataOut, timeout: timeout)
        if op == FujiRawConverter.Op.getObjectHandles {
            if let reply = lists[listIndex] { result.data = reply }
            listIndex += 1
        }
        if op == missing { result.responseMissing = true }
        return result
    }

    func loaded() async throws -> FujiRawConverter {
        let converter = FujiRawConverter(transport: self)
        _ = try await converter.connect()
        _ = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF())
        return converter
    }
}

@Suite("RAW conversion cleanup")
struct RawCleanupTests {
    typealias Op = FujiRawConverter.Op

    @Test("Reject malformed, duplicate and reserved handles before download")
    func badLists() async throws {
        let one = PTPPack.u32(1)
        let bad = [Data(), one, one + Data([1]), PTPPack.u32(0) + one,
                   one + PTPPack.u32(0), one + PTPPack.u32(.max), PTPPack.u32(2) + one + one]
        for bytes in bad {
            for index in [0, 1] {
                let replies = RawReplies(lists: [index: bytes])
                let converter = try await replies.loaded()
                await #expect(throws: CameraError.self) { try await converter.render(.unchanged) }
                let ops = await replies.camera.ops
                #expect(!ops.contains(Op.getObject) && !ops.contains(Op.deleteObject))
                if index == 0 { #expect(await replies.camera.renderedProfiles.isEmpty) }
            }
        }
    }

    @Test("Ambiguous, disappearing or late-arriving objects cannot be cleaned up")
    func changingLists() async throws {
        let pair = PTPPack.u32(2) + PTPPack.u32(0x9000_0001) + PTPPack.u32(5)
        let stale = PTPPack.u32(1) + PTPPack.u32(5)
        for lists in [[1: pair], [0: stale], [2: pair], [2: PTPPack.u32(0)]] {
            let replies = RawReplies(lists: lists)
            let converter = try await replies.loaded()
            await #expect(throws: CameraError.self) { try await converter.render(.unchanged) }
            #expect(await !replies.camera.ops.contains(Op.deleteObject))
        }
    }

    @Test("An assumed OK response cannot authorize cleanup")
    func missingResponses() async throws {
        for op in [Op.getObjectHandles, PTP.Op.setDevicePropValue, Op.getObject] {
            let replies = RawReplies(missing: op)
            let converter = try await replies.loaded()
            await #expect(throws: CameraError.self) { try await converter.render(.unchanged) }
            #expect(await !replies.camera.ops.contains(Op.deleteObject))
        }
    }

    @Test("Unconfirmed uploads stop before rendering. Unknown USB mode prevents uploads.")
    func unconfirmedSession() async throws {
        for op in [Op.sendObjectInfo, Op.sendObject2] {
            let replies = RawReplies(missing: op)
            await #expect(throws: CameraError.self) { try await replies.loaded() }
            #expect(await !replies.camera.ops.contains(Op.deleteObject))
        }
        let replies = RawReplies()
        await replies.camera.configure { $0.refuseOps.insert(PTP.Op.getDevicePropValue) }
        let converter = FujiRawConverter(transport: replies)
        await #expect(throws: CameraError.self) { try await converter.connect() }
        await replies.camera.configure { $0.refuseOps.removeAll() }
        await #expect(throws: CameraError.self) { try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF()) }
        #expect(await !replies.camera.ops.contains(Op.sendObjectInfo))
        #expect(await !replies.camera.ops.contains(Op.sendObject2))
        #expect(await !replies.camera.ops.contains(Op.deleteObject))
    }

    @Test("Empty, unknown, truncated or undecodable images stop before saving or deleting")
    func brokenImages() async throws {
        let jpeg = FakeRawConvCamera.Config().renderBytes
        for bytes in [Data(), Data("unknown".utf8), Data(jpeg.dropLast(2)), FakeRawConvCamera.tinyJPEG(width: 3, height: 3)] {
            let replies = RawReplies(bytes: bytes)
            let converter = try await replies.loaded()
            await #expect(throws: CameraError.self) {
                try await converter.render(.unchanged, beforeCleanup: { _ in Issue.record("Invalid JPEG reached the app") })
            }
            #expect(await !replies.camera.ops.contains(Op.deleteObject))
        }
    }

    @Test("Neither a preview nor another file format proves a full JPEG")
    func skipCleanup() async throws {
        let replies = RawReplies(bytes: Data([0x49, 0x49, 0x2a, 0]))
        let converter = try await replies.loaded()
        let preview = try await converter.render(.unchanged, thumbnail: true).0
        #expect(preview.thumbnail)
        let full = try await converter.render(.unchanged).0
        #expect(full.kind == .tiff)
        #expect(await !replies.camera.ops.contains(Op.deleteObject))
    }

    @Test("A failed save leaves the object intact. Only the next successful render is removed.")
    func beforeCleanup() async throws {
        enum SaveError: Error { case noSpace }
        let replies = RawReplies()
        let converter = try await replies.loaded()
        let jpeg = FakeRawConvCamera.Config().renderBytes
        await #expect(throws: SaveError.noSpace) {
            try await converter.render(.unchanged, beforeCleanup: { data in
                #expect(data == jpeg)
                throw SaveError.noSpace
            })
        }
        #expect(await !replies.camera.ops.contains(Op.deleteObject))
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: saved) }
        let result = try await converter.render(.unchanged, beforeCleanup: { try $0.write(to: saved) }).0
        #expect(try Data(contentsOf: saved) == result.data)
        #expect(result.staleHandles.count == 1)
        #expect(await replies.camera.deletedHandles == [result.handle])
    }
}
