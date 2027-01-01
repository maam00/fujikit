// The app-facing API: state stream + load(looks:), real (over the fake camera) and mock.
import Foundation
import Testing
@testable import FujiKit

/// Collects states from a stream until `stop` matches.
func collect(_ stream: AsyncStream<CameraLinkState>, until stop: @escaping @Sendable (CameraLinkState) -> Bool) -> Task<[CameraLinkState], Never> {
    Task {
        var out: [CameraLinkState] = []
        for await s in stream {
            out.append(s)
            if stop(s) { break }
        }
        return out
    }
}

func isTerminal(_ s: CameraLinkState) -> Bool {
    switch s {
    case .done, .failed, .needsUSBMode: true
    default: false
    }
}

@Suite("CameraLink")
struct CameraLinkTests {
    let looks: [Recipe] = (try? Fixture.vectors().map(\.recipe)) ?? []

    @Test("load: searching → connected → writing(1…n of n) → done, with each look in its slot and an undo backup")
    func loadStates() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        for s in 1...4 { await fake.seed(slot: s, recipe: Recipe(name: "Old \(s)", filmSim: .provia)) }
        // The second vector switches WB to Kelvin. This body exposes the hidden undo value.
        await fake.configure { $0.slots[2]?[FujiProp.colorTemperature] = PTPPack.u16(5000) }
        let link = CameraLink(transport: fake, timing: .immediate)
        let states = collect(link.state) { if case .done = $0 { true } else { false } }
        let report = try await link.load(looks: looks)
        #expect(await states.value == [
            .searching, .searching, .connected(model: "X100VI"),
            .writing(slot: 1, of: 4), .writing(slot: 2, of: 4), .writing(slot: 3, of: 4), .writing(slot: 4, of: 4), .done,
        ])
        #expect(report.isClean)
        #expect(report.slots.map(\.name) == looks.map(\.slotName))
        #expect(report.backup.slots.map(\.name) == ["Old 1", "Old 2", "Old 3", "Old 4"])
        let cam = link.fujiCamera
        for (i, look) in looks.enumerated() {
            #expect(try await cam.readSlot(i + 1).recipe?.filmSim == look.filmSim)
        }
        #expect(link.currentState == .done)
        #expect(await link.lastBackup == report.backup)
    }

    @Test("connect on a camera in the wrong USB mode → needsUSBMode")
    func needsUSBMode() async throws {
        let fake = FakePTPCamera()
        await fake.configure { $0.advertised = [0x5001] }
        let link = CameraLink(transport: fake, timing: .immediate)
        await #expect(throws: CameraError.self) { try await link.connect() }
        #expect(link.currentState == .needsUSBMode)
    }

    @Test("Unplugged mid-load → failed(reason) and the error is thrown")
    func unplugged() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.configure {
            $0.slots[2]?[FujiProp.colorTemperature] = PTPPack.u16(5000)
            $0.disconnectOnWrite = 25
        }
        let link = CameraLink(transport: fake, timing: .immediate)
        await #expect(throws: CameraError.disconnected("camera unplugged")) { try await link.load(looks: looks) }
        guard case .failed(let reason) = link.currentState else { Issue.record("expected failed, got \(link.currentState)"); return }
        #expect(reason.contains("disconnected"))
    }

    @Test("More than 7 looks is refused")
    func tooMany() async {
        let link = CameraLink(transport: FakePTPCamera(), timing: .immediate)
        let eight = Array(repeating: Recipe(name: "x", filmSim: .provia), count: 8)
        await #expect(throws: CameraError.self) { try await link.load(looks: eight) }
    }

    @Test("Every property about to change must have an undo before any target is written")
    func hiddenPropertyPreflight() async throws {
        let wire = FaultInjectingPTPTransport(seededSlots: [3: Recipe(name: "Mono", filmSim: .acros)])
        let link = CameraLink(transport: wire, timing: .immediate)
        let color = Recipe(name: "Color", filmSim: .classicChrome)
        let kelvin = Recipe(name: "Warm", filmSim: .classicChrome, whiteBalance: .kelvin, kelvin: 5800)
        let original = await wire.slots
        await #expect(throws: CameraError.invalid("C2 lacks a backup of Kelvin (0xd19c). Nothing was written.")) {
            try await link.writeSlot(2, recipe: kelvin) { _ in Issue.record("Missing Kelvin") }
        }
        await #expect(throws: CameraError.self) {
            try await link.load(placements: [.init(slot: 1, recipe: color), .init(slot: 3, recipe: color)],
                                onBackup: { _ in Issue.record("Missing hidden color") })
        }
        #expect(await wire.writes.allSatisfy { $0.propID == FujiProp.slot })
        #expect(await wire.slots == original)

        await wire.setStored(2, FujiProp.colorTemperature, PTPPack.u16(5000))
        let before = await wire.slots
        let write = try await link.writeSlot(2, recipe: kelvin) { _ in }
        #expect(write.isClean)
        let undo = try #require(await link.lastBackup)
        let restore = try await link.restoreSlot(2, from: undo) { _ in }
        #expect(restore.isClean)
        #expect(await wire.slots == before)
    }

    @Test("A checked restore needs an undo even for a saved hidden temperature")
    func hiddenRestorePreflight() async throws {
        let wire = FaultInjectingPTPTransport()
        let link = CameraLink(transport: wire, timing: .immediate)
        let reader = FujiCamera(transport: wire, timing: .immediate)
        try await reader.connect()
        var target = try await reader.backup()
        target.slots = Array(target.slots.prefix(2))
        target.slots[0].name = "New"
        target.slots[1].props.append(.init(id: Int(FujiProp.colorTemperature), hex: PTPPack.u16(5800).hexString))
        let before = await wire.slots
        await #expect(throws: CameraError.invalid("C2 lacks a backup of Kelvin (0xd19c). Nothing was written.")) {
            try await link.restore(target) { _ in Issue.record("Cannot back up hidden Kelvin") }
        }
        #expect(await wire.writes.allSatisfy { $0.propID == FujiProp.slot })
        #expect(await wire.slots == before)
    }

    @Test("Each state stream starts with the current state")
    func streamStartsWithCurrent() async throws {
        let link = CameraLink(transport: FakePTPCamera(), timing: .immediate)
        try await link.connect()
        var it = link.state.makeAsyncIterator()
        #expect(await it.next() == .connected(model: "X100VI"))
    }

    // MARK: Mock

    @Test("MockCameraLink: realistic timing, same states, remembers what it holds")
    func mockSuccess() async throws {
        let mock = MockCameraLink(searchDelay: .milliseconds(20), perSlot: .milliseconds(30))
        let states = collect(mock.state) { if case .done = $0 { true } else { false } }
        let start = ContinuousClock.now
        let report = try await mock.load(looks: looks)
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(20 + 4 * 30))
        #expect(await states.value.suffix(5) == [.writing(slot: 1, of: 4), .writing(slot: 2, of: 4), .writing(slot: 3, of: 4), .writing(slot: 4, of: 4), .done])
        #expect(report.slots.count == 4 && report.isClean)
        #expect(mock.slots[3] == looks[2])
    }

    @Test("MockCameraLink failure scenarios")
    func mockFailures() async throws {
        let none = MockCameraLink(scenario: .noCamera, searchDelay: .milliseconds(5))
        await #expect(throws: CameraError.noCamera) { try await none.connect() }
        let mode = MockCameraLink(scenario: .needsUSBMode, searchDelay: .milliseconds(5))
        await #expect(throws: CameraError.self) { try await mode.connect() }
        #expect(mode.currentState == .needsUSBMode)
        let pulled = MockCameraLink(scenario: .unplugged(atSlot: 2), searchDelay: .milliseconds(5), perSlot: .milliseconds(5))
        await #expect(throws: CameraError.self) { try await pulled.load(looks: looks) }
        #expect(pulled.slots.keys.sorted() == [1])
        let burst = MockCameraLink(scenario: .rejects(propID: FujiProp.clarity), searchDelay: .milliseconds(5), perSlot: .milliseconds(5))
        let report = try await burst.load(looks: looks)
        #expect(!report.isClean)
        #expect(report.slots[0].rejected == ["clarity skipped (camera must be in single-shot drive mode)"])
    }
}

extension CameraLinkTests {
    @Test("The mock preserves the request while readback and the next backup retain refused properties")
    func rejectedPropertyReadback() async throws {
        let link = MockCameraLink(scenario: .rejects(propID: FujiProp.clarity), searchDelay: .zero, perSlot: .zero)
        let requested = Recipe(name: "Try it", filmSim: .provia, shadow: 1.5, clarity: 3, why: "test metadata")
        let placement = FujiSettingsFile.LookPlacement(slot: 7, recipe: requested)
        let first = try await link.load(placements: [placement], onBackup: { _ in })
        #expect(!first.isClean)
        #expect(!first.slots[0].written.contains { $0.propID == FujiProp.clarity })
        #expect(link.slots[7] == requested)
        let readback = try await link.readSlots()
        let slot = readback.slots[6]
        #expect(slot.values.clarity == 0 && slot.values.shadowTone == 1.5)
        #expect(slot.rawProps.first { $0.id == FujiProp.clarity } == first.backup.slots[0].rawProps.first { $0.id == FujiProp.clarity })
        #expect(readback.slots[0].name == "C1")
        let again = try await link.load(placements: [placement], onBackup: { _ in })
        #expect(again.backup.slots == [slot])
    }

    @Test("A rejected C3 film simulation leaves the requested look available for draft review")
    func rejectedFilmSimulationDraft() async throws {
        let link = MockCameraLink(scenario: .rejects(propID: FujiProp.filmSimulation), searchDelay: .zero, perSlot: .zero)
        let draft = Recipe(name: "Draft", filmSim: .classicChrome)
        let result = try await link.load(placements: [.init(slot: 3, recipe: draft)], onBackup: { _ in })
        #expect(!result.isClean)
        #expect(link.slots[3]?.filmSim == .classicChrome)
        let bank = try await link.readSlots()
        #expect(bank.slots[2].recipe?.filmSim == .provia)
        #expect(bank.slots[2].name == draft.slotName)
    }

    @Test("A refused cursor or name cannot install the requested mock recipe")
    func rejectedSelection() async throws {
        for id in [FujiProp.slot, FujiProp.name] {
            let link = MockCameraLink(scenario: .rejects(propID: id), searchDelay: .zero, perSlot: .zero)
            await #expect(throws: CameraError.self) {
                try await link.load(looks: [Recipe(name: "No change", filmSim: .provia, clarity: 1)])
            }
            #expect(link.slots.isEmpty)
            let readback = try await link.readSlots()
            #expect(readback.slots[0].name == "C1")
        }
    }

    @Test("An intentional disconnect publishes a separate status while preserving the last operation")
    func mockConnectionChanges() async throws {
        let link = MockCameraLink(searchDelay: .zero, perSlot: .zero)
        var stream = link.connectionChanges.makeAsyncIterator()
        #expect(await stream.next() == false)
        try await link.load(looks: [Recipe(name: "Saved", filmSim: .provia)])
        #expect(await stream.next() == true)
        #expect(link.isConnected)
        await link.disconnect()
        #expect(await stream.next() == false)
        #expect(!link.isConnected)
        #expect(await link.deviceInfo == nil)
        #expect(link.currentState == .done)
        var late = link.connectionChanges.makeAsyncIterator()
        #expect(await late.next() == false)
        let readback = try await link.readSlots()
        #expect(await stream.next() == true)
        #expect(readback.slots.first?.name == "Saved")

        let pulled = MockCameraLink(scenario: .unplugged(atSlot: 1), searchDelay: .zero, perSlot: .zero)
        try await pulled.connect()
        var cable = pulled.connectionChanges.makeAsyncIterator()
        #expect(await cable.next() == true)
        await #expect(throws: CameraError.self) { try await pulled.load(looks: [Recipe(name: "Unplug", filmSim: .provia)]) }
        #expect(await cable.next() == false)
        #expect(!pulled.isConnected)
    }
}
