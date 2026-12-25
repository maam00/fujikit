import Foundation
import Testing
@testable import FujiKit

@Suite("Executable safety obligations")
struct SafetyContractTests {
    func suite() throws -> SafetyContract.Suite {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("conformance/safety-contract.v1.json"))
        return try JSONDecoder().decode(SafetyContract.Suite.self, from: data)
    }

    @Test func portableContract() async throws {
        let contract = try suite()
        #expect(contract.scenarios.count == 12)
        let report = await SafetyContract.run(contract)
        #expect(report.passed, "\(report.scenarios.filter { !$0.passed })")
        #expect(report.scenarios.count == contract.scenarios.count)
        #expect(report.scenarios.allSatisfy { $0.passed })
    }

    private func violations(_ id: String, driver: SafetyContract.Driver) async throws -> [String] {
        let scenario = try #require(try suite().scenarios.first { $0.id == id })
        let report = await SafetyContract.run(.init(scenarios: [scenario]), driver: driver)
        #expect(!report.passed)
        return report.scenarios.flatMap(\.violations).map(\.obligation)
    }

    @Test func uncheckedCursorCorruptsC1() async throws {
        let failed = try await violations("lying-slot-cursor") { _, t, targets, _ in
            await t.open(timeout: .zero)
            for w in SlotEncoder.plan(slot: targets[0].slot, recipe: targets[0].recipe) {
                _ = try await t.command(0x1016, [UInt32(w.propID)], sending: w.bytes)
            }
            return nil
        }
        #expect(failed.contains("unchanged"))
        #expect(failed.contains("noContentWrites"))
    }

    @Test func swallowedSinkError() async throws {
        let failed = try await violations("failing-backup-sink") { _, t, targets, sink in
            let camera = FujiCamera(transport: t, timing: .immediate)
            try await camera.connect()
            let snapshot = try await camera.backup()
            try? sink(snapshot)
            return try await camera.writeSlot(targets[0].slot, recipe: targets[0].recipe)
        }
        #expect(failed.contains("sinkFailed"))
        #expect(failed.contains("noContentWrites"))
    }

    @Test func skippedVerification() async throws {
        let failed = try await violations("silent-write-drop") { _, t, targets, _ in
            let camera = FujiCamera(transport: t, timing: .immediate)
            try await camera.connect()
            return try await camera.writeSlot(targets[0].slot, recipe: targets[0].recipe, verify: false)
        }
        #expect(failed == ["notConfirmed", "highlightMismatch"])
    }

    @Test func blindRecoveryIsDetected() async throws {
        let failed = try await violations("mid-write-disconnect") { s, t, targets, sink in
            do { return try await SafetyContract.drive(s, t, targets, sink) }
            catch {
                _ = try? await t.command(0x1016, [0xd18c], sending: PTPPack.u16(1))
                throw error
            }
        }
        #expect(failed == ["noCommandsAfterDisconnect"])
    }

    @Test func minimalReproducer() async throws {
        let scenario = SafetyContract.Scenario(id: "private-label", domain: .usbSlot, action: .load,
            placements: [2, 4, 6], slotOverrides: [1: .velvia, 3: .acros, 6: .astia],
            faults: [.readBack(property: 0xd195, value: 6), .ignoreWrite(property: 0xd19d), .restartMutation(slot: 2, property: 0xd19d, value: 20)], expectations: [.confirmed])
        let reduced = await SafetyContract.shrink(scenario) { candidate in
            let report = await SafetyContract.run(.init(scenarios: [candidate]))
            return candidate.placements.contains(6) && !report.passed
        }
        #expect(reduced.faults == [.ignoreWrite(property: 0xd19d)])
        #expect(reduced.placements == [6])
        #expect(reduced.slotOverrides.isEmpty)
        let data = try JSONEncoder().encode(reduced)
        #expect(!String(decoding: data, as: UTF8.self).contains("private-label"))
        #expect(try JSONDecoder().decode(SafetyContract.Scenario.self, from: data) == reduced)
    }

    @Test func seededTransport() async throws {
        let t = FaultInjectingPTPTransport(slotCount: 2, seededSlots: [2: .init(name: "Test", filmSim: .astia)],
                                           rejectProps: [FujiProp.highlight])
        let camera = FujiCamera(transport: t, timing: .immediate)
        try await camera.connect()
        #expect(try await camera.readSlot(2).recipe?.filmSim == .astia)
        await #expect(throws: CameraError.self) { try await camera.selectSlot(3) }
        let report = try await camera.writeSlot(1, recipe: .init(name: "Try", filmSim: .provia))
        #expect(!report.rejected.isEmpty)
    }
}

extension SafetyContractTests {
    @Test func fabricatedMismatchAndMissingCallbacksFail() async throws {
        let fake = try await violations("silent-write-drop") { _, _, targets, _ in
            .init(slot: targets[0].slot, name: "Probe", written: [], attempted: 1, rejected: [],
                  mismatched: ["0xd19d wrote 0a00 read 0000"])
        }
        #expect(fake.contains("notConfirmed") && fake.contains("highlightMismatch"))
        let skippedEvent = try await violations("silent-write-drop") { _, t, targets, _ in
            let c = FujiCamera(transport: t, timing: .immediate)
            try await c.connect()
            return try await c.writeSlot(targets[0].slot, recipe: targets[0].recipe)
        }
        #expect(skippedEvent.contains("notConfirmed"))
        let fabricatedSink = try await violations("failing-backup-sink") { _, _, _, _ in
            throw CameraError.invalid("Injected backup failure")
        }
        #expect(fabricatedSink.contains("sinkFailed"))
    }

    @Test func cursorOnlyDisconnectAndFalseRefusalsFail() async throws {
        let cursorOnly = try await violations("mid-write-disconnect") { _, t, _, _ in
            await t.open(timeout: .zero)
            for _ in 1...5 { _ = try await t.command(0x1016, [0xD18C], sending: PTPPack.u16(3)) }
            return nil
        }
        #expect(cursorOnly == ["contentBeforeDisconnect"])
        for (id, obligation) in [("unverified-firmware-gate", "firmwareRefused"), ("protected-slot-gate", "protectedRefused")] {
            let unrelated = try await violations(id) { _, _, _, _ in throw CameraError.invalid("Wrong error") }
            #expect(unrelated.contains(obligation))
        }
        let noRead = try await violations("lying-slot-cursor") { _, t, _, _ in
            await t.open(timeout: .zero)
            _ = try await t.command(0x1016, [0xD18C], sending: PTPPack.u16(7))
            throw CameraError.refused("camera stayed", code: PTP.Response.generalError)
        }
        #expect(noRead.contains("cursorRefused"))
    }

    @Test func shrinkPreservesFailedObligationsAndValidity() async throws {
        let original = SafetyContract.Scenario(id: "failure", domain: .usbSlot, action: .load, placements: [3],
            faults: [.ignoreWrite(property: FujiProp.highlight)], expectations: [.confirmed, .highlightMismatch])
        let reduced = await SafetyContract.shrink(original) { candidate in
            !(await SafetyContract.run(.init(scenarios: [candidate]))).passed
        }
        #expect(reduced.faults == original.faults)
        let report = await SafetyContract.run(.init(scenarios: [reduced]))
        #expect(report.scenarios[0].violations.map(\.obligation) == ["confirmed"])
        let ptp = try #require(try suite().scenarios.first { $0.domain == .readOnlyPTP })
        #expect(await SafetyContract.shrink(ptp) { _ in false } == ptp)
        var failing = ptp
        failing.expectations.append(.confirmed)
        let minimal = await SafetyContract.shrink(failing) { _ in true }
        #expect(minimal.faults == ptp.faults)
    }
}
