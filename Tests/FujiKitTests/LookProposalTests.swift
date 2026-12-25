import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import FujiKit

@Suite("Review-bound slot writes")
struct LookProposalTests {
    typealias Placement = FujiSettingsFile.LookPlacement
    let recipe = Recipe(name: "Test", filmSim: .classicChrome, highlight: 1)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ t: FaultInjectingPTPTransport = .init()) async throws -> (FujiCamera, SlotBackup) {
        let camera = FujiCamera(transport: t, timing: .immediate)
        try await camera.connect()
        return (camera, try await camera.backup())
    }

    private func propose(_ backup: SlotBackup) throws -> LookProposal.Proposal {
        try LookProposal.proposeLoad(placements: [.init(slot: 4, recipe: recipe)], protectedSlots: [1], against: backup, now: now)
    }

    @Test func canonicalStateAndDigest() async throws {
        let (_, backup) = try await session()
        var reordered = backup
        reordered.slots.reverse()
        reordered.slots[0].props.reverse()
        reordered.at = "later"
        #expect(LookProposal.stateDigest(for: reordered) == LookProposal.stateDigest(for: backup))
        let p = try propose(backup)
        try LookProposal.verify(p, against: reordered, now: now)
        let data = try JSONEncoder().encode(p)
        #expect(!String(decoding: data, as: UTF8.self).contains("SIMULATED"))
        #expect(p.camera.serialSHA256 == Data(SHA256.hash(data: Data("SIMULATED".utf8))).hexString)
        let decoded = try JSONDecoder().decode(LookProposal.Proposal.self, from: data)
        #expect(decoded == p)
        try LookProposal.verifyOffline(decoded, now: now)
        var object = try #require(try JSONDecoder().decode(JSONValue.self, from: data).objectValue)
        object["proposalDigest"] = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let independent = try encoder.encode(object)
        #expect(Data(SHA256.hash(data: independent)).hexString == p.proposalDigest)
        #expect(p.placements[0].expectedWrites == SlotEncoder.writes(for: recipe).map(\.description))
        #expect(!p.policy.allowDRStepDown && p.policy.requireBackup && p.policy.requireStrictProjection)
    }

    @Test func invalidInputs() async throws {
        let (_, backup) = try await session()
        var missing = backup
        missing.serial = " "
        #expect(throws: LookProposalError.self) { try propose(missing) }
        missing = backup
        missing.firmware = nil
        #expect(throws: LookProposalError.self) { try propose(missing) }
        missing = backup
        missing.slots.remove(at: 3)
        #expect(throws: LookProposalError.self) { try propose(missing) }
        missing = backup
        missing.slots[3].props.removeAll { $0.id == 0xd19d }
        #expect(throws: LookProposalError.self) { try propose(missing) }
        let p = Placement(slot: 1, recipe: recipe)
        #expect(throws: CameraError.self) { try LookProposal.proposeLoad(placements: [p], protectedSlots: [1], against: backup) }
        #expect(throws: CameraError.self) { try LookProposal.proposeLoad(placements: [p, p], against: backup) }
        var bad = p
        bad.recipe.highlight = 8
        #expect(throws: CameraError.self) { try LookProposal.proposeLoad(placements: [bad], against: backup) }
    }

    @Test func tamperAndExpiry() async throws {
        let (_, backup) = try await session()
        let p = try propose(backup)
        try LookProposal.verifyOffline(p, now: now.addingTimeInterval(600))
        #expect(throws: LookProposalError.expired) { try LookProposal.verify(p, against: backup, now: now.addingTimeInterval(601)) }
        var changed = p
        changed.policy.allowDRStepDown = true
        #expect(throws: LookProposalError.tampered) { try LookProposal.verify(changed, against: backup, now: now) }
        changed = p
        changed.placements[0].recipe.name = "Other"
        #expect(throws: LookProposalError.tampered) { try LookProposal.verifyOffline(changed, now: now) }
        changed = p
        changed.protectedSlots.removeAll()
        #expect(throws: LookProposalError.tampered) { try LookProposal.verifyOffline(changed, now: now) }
        changed = p
        changed.schema = "future"
        #expect(throws: LookProposalError.self) { try LookProposal.verifyOffline(changed, now: now) }
    }

    @Test func cameraBinding() async throws {
        let (_, backup) = try await session()
        let p = try propose(backup)
        var changed = backup
        changed.model = "FUJIFILM X100VI"
        changed.firmware = "Ver 1.32"
        try LookProposal.verify(p, against: changed, now: now)
        changed.serial = "different"
        #expect(throws: LookProposalError.cameraMismatch("serial")) { try LookProposal.verify(p, against: changed, now: now) }
        changed = backup
        changed.model = "X-T50"
        #expect(throws: LookProposalError.cameraMismatch("model")) { try LookProposal.verify(p, against: changed, now: now) }
        changed = backup
        changed.firmware = "1.31"
        #expect(throws: LookProposalError.cameraMismatch("firmware")) { try LookProposal.verify(p, against: changed, now: now) }
    }

    @Test func readOnlyCanProposeOnly() async throws {
        let t = FaultInjectingPTPTransport(firmware: "1.33")
        let (camera, backup) = try await session(t)
        let p = try propose(backup)
        #expect(p.writeAuthorization == .readOnly)
        do {
            _ = try await LookProposal.execute(p, on: camera, onBackup: { _ in Issue.record("unexpected backup") }, now: now)
            Issue.record("unverified execution")
        } catch LookProposalError.unverifiedFirmware {}
        let writes = await t.writes
        #expect(writes.allSatisfy { $0.propID == 0xd18c })
    }

    @Test func driftInUntargetedSlotAndBackupFailure() async throws {
        let t = FaultInjectingPTPTransport()
        let (camera, backup) = try await session(t)
        let p = try propose(backup)
        let error = CameraError.invalid("disk full")
        await #expect(throws: error) {
            try await LookProposal.execute(p, on: camera, onBackup: { _ in throw error }, now: now)
        }
        await t.setStored(6, 0xd195, PTPPack.u16(7))
        do {
            _ = try await LookProposal.execute(p, on: camera, onBackup: { _ in Issue.record("unexpected backup") }, now: now)
            Issue.record("ignored drift")
        } catch LookProposalError.stateDrift {}
        let writes = await t.writes
        #expect(writes.allSatisfy { $0.propID == 0xd18c })
    }

    @Test func strictPriorityAndSkin() async throws {
        let t = FaultInjectingPTPTransport()
        await t.setStored(4, 0xd191, PTPPack.u16(1))
        await t.setStored(4, 0xd198, PTPPack.u16(2))
        let (_, backup) = try await session(t)
        #expect(throws: LookProposalError.notStrictSafe(["C4 d_range_priority", "C4 smooth_skin"])) { try propose(backup) }
        let p = try LookProposal.proposeLoad(placements: [.init(slot: 4, recipe: recipe)], against: backup,
                                               policy: .init(requireStrictProjection: false))
        #expect(!p.placements[0].projection.isStrictSafe)
    }

    @Test func setAndExecute() async throws {
        let (camera, backup) = try await session()
        let changes = try SlotEdit.parse(["shadow=1", "name=Evening"])
        let p = try LookProposal.proposeSet(slot: 2, changes: changes, against: backup, protectedSlots: [1, 7])
        #expect(p.kind == .set && p.placements[0].nameAfter == "Evening")
        let saved = Mutex<SlotBackup?>(nil)
        let result = try await LookProposal.execute(p, on: camera) { snapshot in saved.withLock { $0 = snapshot } }
        #expect(saved.withLock { $0?.slots } == backup.slots)
        #expect(result.clean && result.appliedSlots == [2])
        let updated = try await camera.readSlot(2)
        #expect(updated.name == "Evening" && updated.recipe?.shadow == 1)
        var long = backup
        long.slots[1].name = "A longer camera name"
        #expect(throws: LookProposalError.self) {
            try LookProposal.proposeSet(slot: 2, changes: SlotEdit.parse(["color=1"]), against: long)
        }
    }

    @Test func strictDRRefusal() async throws {
        let t = FaultInjectingPTPTransport(rejectDRAbove: 200)
        let (camera, backup) = try await session(t)
        var dr = recipe
        dr.dynamicRange = .dr400
        let p = try LookProposal.proposeLoad(placements: [.init(slot: 2, recipe: dr)], against: backup)
        await #expect(throws: LookProposalError.self) { try await LookProposal.execute(p, on: camera, onBackup: { _ in }) }
        let attempts = await t.writes.filter { $0.propID == 0xd190 }
        #expect(attempts.map(\.bytes) == [PTPPack.u16(400)])
        let refused = CameraError.refused("dynamic range (step-down disabled by strict approval)", code: PTP.Response.invalidDevicePropValue)
        await #expect(throws: refused) { try await camera.writeSlot(2, recipe: dr, allowDRStepDown: false) }
        let legacy = try await camera.writeSlot(2, recipe: dr)
        #expect(!legacy.isClean)
        #expect(try await camera.readSlot(2).recipe?.dynamicRange == .dr200)
    }

    @Test func failedVerificationStopsRemainingPlacements() async throws {
        let t = FaultInjectingPTPTransport(ignoreWrites: [FujiProp.highlight])
        let (camera, backup) = try await session(t)
        let p = try LookProposal.proposeLoad(placements: [2, 5].map { .init(slot: $0, recipe: recipe) }, against: backup)
        let result = try await LookProposal.execute(p, on: camera, onBackup: { _ in })
        #expect(!result.clean && result.appliedSlots.isEmpty)
        #expect(result.notes.contains { $0.contains("0xd19d") })
        #expect(try await camera.readSlot(5) == backup.slots[4])
        #expect(await t.writes.filter { $0.propID == FujiProp.name }.count == 1)
    }

    @Test func protectedSlotByteDrift() async throws {
        let t = FaultInjectingPTPTransport(otherSlotMutationOnWrite: [0xd19d: [1: [0xd195: PTPPack.u16(7)]]])
        let (camera, backup) = try await session(t)
        let result = try await LookProposal.execute(propose(backup), on: camera, onBackup: { _ in }, now: now, clock: { now })
        #expect(!result.clean && result.partialStateWarning != nil)
        #expect(result.notes.contains { $0.contains("Protected C1") })
    }

    @Test func disconnectAfterFirstSlot() async throws {
        let t = FaultInjectingPTPTransport()
        let (camera, backup) = try await session(t)
        let p = try LookProposal.proposeLoad(placements: [5, 2].map { .init(slot: $0, recipe: recipe) }, against: backup)
        #expect(p.placements.map(\.slot) == [2, 5])
        let failure = 7 + 7 + 2 + p.placements[0].expectedWrites.count + 2
        await t.configure { $0.disconnectAfterWrites = failure }
        do {
            _ = try await LookProposal.execute(p, on: camera, onBackup: { _ in })
            Issue.record("ignored disconnect")
        } catch LookProposalError.invalid(let message) {
            #expect(message.contains("C5") && message.contains("[2]") && message.contains("partial"))
        }
        #expect(await t.writes.count == failure)
    }

    @Test func proposalOnlyDispatch() async throws {
        let tools = MCPServer.proposalOnlyTools
        #expect(tools == MCPServer.defaultTools.filter { $0.readOnly })
        #expect(tools.count == 9)
        #expect(tools.allSatisfy { !$0.destructive })
        let server = MCPServer(tools: tools, executor: NeverCalled())
        for name in ["fuji_set", "fuji_load", "fuji_restore", "fuji_look_live", "fuji_look_restore", "fuji_apply_proposal"] {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)"}}"#
            let reply = await server.handleLine(line)
            #expect(reply?.contains("Unknown tool") == true)
        }
    }

    private struct NeverCalled: MCPToolExecutor {
        func call(name: String, arguments: [String: JSONValue]) async throws -> MCPToolResult {
            Issue.record("Executor reached for \(name)")
            return .init(text: "")
        }
    }
}
