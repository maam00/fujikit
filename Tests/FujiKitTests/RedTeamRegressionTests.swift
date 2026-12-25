import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import FujiKit

@Suite("v0.4.0 safety regressions")
struct RedTeamRegressionTests {
    private func session(_ transport: FaultInjectingPTPTransport) async throws -> (FujiCamera, SlotBackup) {
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        return (camera, try await camera.backup())
    }

    private func proposal(_ bank: SlotBackup, _ recipe: Recipe = .init(name: "Probe", filmSim: .classicChrome, highlight: 1)) throws -> LookProposal.Proposal {
        try LookProposal.proposeLoad(placements: [.init(slot: 5, recipe: recipe)], against: bank)
    }

    @Test func validateWholeBankAndRestoreEncoding() async throws {
        let (_, backup) = try await session(.init())
        for (id, value) in [(FujiProp.dynamicRange, 0), (FujiProp.highISONR, 0x1234)] {
            var bank = backup
            let index = try #require(bank.slots[4].props.firstIndex { $0.id == id })
            bank.slots[4].props[index].hex = PTPPack.u16(value).hexString
            #expect(throws: LookProposalError.self) { try proposal(bank) }
        }
        for variant in 0...5 {
            var bank = backup
            switch variant {
            case 0: bank.slots[0].props.append(backup.slots[0].props[0])
            case 1: bank.slots[0].props[0].hex = "ab"
            case 2: bank.slots[0].props.removeAll { $0.id == FujiProp.highlight }
            case 3: bank.slots[0].slot = 2
            case 4: bank.slots[0].name = "bad\0name"
            default: bank.slots[0].name = String(repeating: "x", count: 255)
            }
            #expect(throws: LookProposalError.self) { try proposal(bank) }
        }
    }

    @Test func newlyActivePropertiesRequireOriginals() async throws {
        let (_, bank) = try await session(.init())
        let kelvin = Recipe(name: "Warm", filmSim: .provia, whiteBalance: .kelvin, kelvin: 5200)
        #expect(throws: LookProposalError.self) { try proposal(bank, kelvin) }
        let (_, mono) = try await session(.init(seededSlots: [5: .init(name: "Mono", filmSim: .acros)]))
        for code in FujiProp.colorOnly {
            var partial = mono
            for other in FujiProp.colorOnly where !partial.slots[4].props.contains(where: { $0.id == other }) {
                partial.slots[4].props.append(.init(id: Int(other), hex: "0000"))
            }
            partial.slots[4].props.removeAll { $0.id == code }
            #expect(throws: LookProposalError.self) { try proposal(partial) }
        }
    }

    @Test func wholeBankDriftIncludingUnmanagedFieldsAndEarlyStop() async throws {
        for drop in [false, true] {
            let t = FaultInjectingPTPTransport(ignoreWrites: drop ? [FujiProp.highlight] : [],
                otherSlotMutationOnWrite: [FujiProp.shadow: [2: [0xD195: PTPPack.u16(7)], 5: [0xD18F: PTPPack.u16(9)]]])
            let (camera, bank) = try await session(t)
            let report = try await LookProposal.execute(proposal(bank), on: camera, onBackup: { _ in })
            #expect(!report.clean && report.partialStateWarning != nil)
            #expect(report.notes.contains { $0.contains("C2 0xd195 expected 0100, read 0700") })
            #expect(report.notes.contains { $0.contains("C5 0xd18f expected 0400, read 0900") })
            #expect(report.appliedSlots == (drop ? [] : [5]))
        }
    }

    @Test func verifyEarlierWritesAgainAndAllowGrainEquivalence() async throws {
        let t = FaultInjectingPTPTransport(otherSlotMutationOnWrite: [FujiProp.shadow: [5: [FujiProp.grain: PTPPack.u16(6)]]])
        let (camera, bank) = try await session(t)
        let result = try await LookProposal.execute(proposal(bank), on: camera, onBackup: { _ in })
        #expect(result.clean)
        let drift = FaultInjectingPTPTransport(otherSlotMutationOnWrite: [FujiProp.colorTemperature: [1: [FujiProp.name: PTPPack.string("Changed")]]])
        await drift.setStored(5, FujiProp.colorTemperature, PTPPack.u16(5000))
        let (cam, original) = try await session(drift)
        let p = try LookProposal.proposeLoad(placements: [
            .init(slot: 1, recipe: .init(name: "First", filmSim: .provia)),
            .init(slot: 5, recipe: .init(name: "Last", filmSim: .astia, whiteBalance: .kelvin, kelvin: 5400)),
        ], against: original)
        let final = try await LookProposal.execute(p, on: cam, onBackup: { _ in })
        #expect(!final.clean && final.notes.contains { $0.contains("C1 name") && $0.contains("Changed") })
    }

    @Test func hostMustAuthorizeStepDown() async throws {
        for host in [false, true] {
            let t = FaultInjectingPTPTransport(rejectDRAbove: 200)
            let (cam, bank) = try await session(t)
            let recipe = Recipe(name: "DR", filmSim: .provia, dynamicRange: .dr400)
            let p = try LookProposal.proposeLoad(placements: [.init(slot: 1, recipe: recipe)], against: bank,
                                                 policy: .init(allowDRStepDown: true))
            if host {
                let result = try await LookProposal.execute(p, on: cam, allowDRStepDown: true, onBackup: { _ in })
                #expect(!result.clean)
            } else {
                await #expect(throws: LookProposalError.self) { try await LookProposal.execute(p, on: cam, onBackup: { _ in }) }
            }
            let attempts = await t.writes.filter { $0.propID == FujiProp.dynamicRange }.map(\.bytes)
            #expect(attempts == (host ? [400, 200] : [400]).map(PTPPack.u16))
        }
    }

    // Model a proposer who controls the entire file and can compute a new digest.
    private func redigest(_ p: LookProposal.Proposal) throws -> LookProposal.Proposal {
        var copy = p
        copy.proposalDigest = ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        copy.proposalDigest = Data(SHA256.hash(data: try encoder.encode(copy))).hexString
        return copy
    }

    @Test func editsAreReplannedEvenWithRecomputedDigest() async throws {
        let (_, bank) = try await session(.init())
        let p = try LookProposal.proposeSet(slot: 1, changes: SlotEdit.parse(["SHADOW=1.0", "name=New"]), against: bank)
        #expect(p.setChanges == ["name": "New", "shadow": "1"])
        var changed = p
        changed.setChanges?["shadow"] = "2"
        #expect(throws: LookProposalError.tampered) { try LookProposal.verify(changed, against: bank) }
        #expect(throws: LookProposalError.self) { try LookProposal.verify(redigest(changed), against: bank) }
        changed = p
        changed.policy.requireBackup = false
        #expect(throws: LookProposalError.self) { try LookProposal.verify(redigest(changed), against: bank) }
        changed = p
        changed.expiresAt = "2099-01-01T00:00:00Z"
        try LookProposal.verifyOffline(redigest(changed))
    }

    @Test func skipNoOpsAndRecheckExpiryAfterSink() async throws {
        let t = FaultInjectingPTPTransport()
        await t.setStored(5, FujiProp.grain, PTPPack.u16(7))
        let (camera, bank) = try await session(t)
        let noOp = LookProposalError.invalid("No slot changes to apply.")
        #expect(throws: noOp) { try proposal(bank, .init(name: "C5", filmSim: .provia)) }
        #expect(throws: noOp) { try LookProposal.proposeSet(slot: 5, changes: SlotEdit.parse(["color=0"]), against: bank) }
        let saved = Mutex(false)
        let p = try proposal(bank)
        await #expect(throws: LookProposalError.expired) {
            try await LookProposal.execute(p, on: camera, onBackup: { _ in saved.withLock { $0 = true } },
                                           clock: { saved.withLock { $0 } ? .distantFuture : .distantPast })
        }
        #expect(saved.withLock { $0 })
        #expect(await t.writes.allSatisfy { $0.propID == FujiProp.slot })
    }

    private actor IdentityTransport: PTPTransport {
        var response: PTPResult?
        func set(_ result: PTPResult?) { response = result }
        func open(timeout: Duration) {}
        func close() {}
        func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) throws -> PTPResult {
            guard let response else { throw CameraError.transport("offline") }
            return response
        }
    }

    @Test func disconnectAndFailedReconnectForgetIdentity() async throws {
        let t = IdentityTransport()
        let cam = FujiCamera(transport: t, timing: .immediate)
        var info = PTPDeviceInfo()
        info.model = "X100VI"
        info.deviceVersion = "1.32"
        info.serialNumber = "FAKE"
        info.properties = [FujiProp.slot]
        let success = PTPResult(code: PTP.Response.ok, data: info.encoded())
        let failures: [PTPResult?] = [nil, .init(code: PTP.Response.generalError, data: info.encoded()),
                                     .init(code: PTP.Response.ok), .init(code: PTP.Response.ok, data: Data([1, 2]))]
        for failure in failures {
            await t.set(success)
            try await cam.connect()
            #expect(await cam.deviceInfo == info)
            await cam.disconnect()
            #expect(await cam.deviceInfo == PTPDeviceInfo())
            #expect(await cam.properties.isEmpty)
            #expect(await !cam.canEditSlots)
            #expect(await !cam.isConnected)
            try await cam.connect()
            await t.set(failure)
            await #expect(throws: CameraError.self) { try await cam.connect(requireSlotEditing: false) }
            #expect(await cam.deviceInfo == PTPDeviceInfo())
            #expect(await cam.properties.isEmpty)
            #expect(await !cam.canEditSlots)
            #expect(await !cam.isConnected)
        }
    }

    @Test func malformedFilesAndSeedsCannotTrap() async throws {
        let (_, bank) = try await session(.init())
        let duplicate = [bank.slots[0], bank.slots[0]]
        let fields = duplicate.map(SlotFields.init(snapshot:))
        #expect(SlotDiff.acrossSlots(fields).slotCount == 1)
        #expect(SlotDiff.compare(before: fields, after: fields, sourceA: "a", sourceB: "b").slots.count == 1)
        let bytes = try SlotBackup(model: bank.model, slots: duplicate).jsonData()
        #expect(throws: CameraError.self) { try SlotDiff.loadSlotFields(from: bytes, pathLabel: "duplicate") }
        #expect(throws: DecodingError.self) { try Recipe.single(from: Data("[1]".utf8), pathLabel: "bad") }
        let base = try D185Profile(PTPPack.u16(29) + Data(count: 623))
        for key in [\D185Layout.colorChromeFxBlueBase, \.wbShootConditionOff, \.filmSimulation, \.dynamicRange] {
            var layout = D185Layout.full
            layout[keyPath: key] = Int.max
            #expect(throws: RawConvError.self) { try D185Patch.apply(.init(recipe: Recipe(name: "Test", filmSim: .provia)), to: base, layout: layout) }
        }
        #expect(throws: RawConvError.self) { try D185Patch.apply(.init(raw: ["5": Int.max]), to: base) }
        #expect(throws: RawConvError.self) { try D185Patch.apply(.init(exposure: .nan), to: base) }
        for value in [Double.nan, .infinity, .greatestFiniteMagnitude] {
            let t = FaultInjectingPTPTransport(seededSlots: [1: .init(name: "Bad", filmSim: .astia, highlight: value)])
            #expect(await t.slots[1]?[FujiProp.name] == PTPPack.string("C1"))
        }
    }

    @Test func importRejectsWideOrExtraParameters() {
        for params: [UInt32] in [[0x1D226], [0xD226, 0], []] {
            #expect(!ReadOnlyPTP.isAllowed(0x1016, params: params, dataOut: PTPPack.u16(1)))
        }
        for n in 1...5 {
            #expect(ReadOnlyPTP.isAllowed(0x1016, params: [0xDF28], dataOut: Data(count: n)) == (n == 4))
        }
    }
}
