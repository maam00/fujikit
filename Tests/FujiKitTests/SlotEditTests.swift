// `fuji set`: one or a few settings of one slot, through the recipe writer, with every existing gate.
import Foundation
import Synchronization
import Testing
@testable import FujiKit

/// What the backup callback saw, and when.
private final class BackupSink: Sendable {
    private let state = Mutex<(count: Int, at: ContinuousClock.Instant?, backup: SlotBackup?)>((0, nil, nil))
    func keep(_ b: SlotBackup) -> String {
        state.withLock { $0 = ($0.count + 1, .now, b) }
        return "backups/test.json"
    }
    var count: Int { state.withLock { $0.count } }
    var at: ContinuousClock.Instant? { state.withLock { $0.at } }
    var backup: SlotBackup? { state.withLock { $0.backup } }
}

@Suite("Slot edit (fuji set): keys and values, checked before any camera")
struct SlotEditParseTests {
    private func message(_ args: [String]) -> String {
        do {
            _ = try SlotEdit.parse(args)
            return ""
        } catch {
            return (error as? CameraError)?.description ?? "\(error)"
        }
    }

    @Test("Recipe keys and spellings; values are matched without regard to case and kept in the recipe's spelling")
    func accepts() throws {
        let c = try SlotEdit.parse([
            "white_balance=auto", "film_sim=classic chrome", "grain=Weak Small", "color_chrome=strong", "color_chrome_fx_blue=Off",
            "wb_shift_r=+2", "wb_shift_b=-3", "dynamic_range=dr200", "highlight=-1.5", "shadow=4", "color=-4", "sharpness=4",
            "noise_reduction=-4", "clarity=5", "name=Street Chrome",
        ])
        #expect(c.whiteBalance == .auto && c.filmSim == .classicChrome && c.grain == .weakSmall && c.colorChrome == .strong)
        #expect(c.colorChromeFxBlue == .off && c.wbShiftR == 2 && c.wbShiftB == -3 && c.dynamicRange == .dr200)
        #expect(c.highlight == -1.5 && c.shadow == 4 && c.color == -4 && c.sharpness == 4 && c.noiseReduction == -4 && c.clarity == 5)
        #expect(c.name == "Street Chrome")
        #expect(c.assignments.prefix(3) == ["white_balance=Auto", "film_sim=Classic Chrome", "grain=Weak Small"])
        let k = try SlotEdit.parse(["white_balance=Kelvin", "kelvin=5600"])
        #expect(k.whiteBalance == .kelvin && k.kelvin == 5600)
        #expect(try SlotEdit.parse(["kelvin=2500"]).kelvin == 2500)
    }

    @Test("Every recipe key that reaches the camera is a set key, and each maps to its own slot property")
    func keysAreTheRecipes() throws {
        let recipeKeys = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Recipe.testLook())) as? [String: Any]
        #expect(Set(SlotEdit.Key.allCases.map(\.rawValue)) == Set(recipeKeys?.keys.map { $0 } ?? []).subtracting(["why"]))
        let props = SlotEdit.Key.allCases.compactMap(\.prop)
        #expect(Set(props).count == props.count)
        #expect(Set(props).isDisjoint(with: FujiProp.neverWritten), "no key reaches image size, image quality, LMO or colour space")
        #expect(Set(props).isSubset(of: Set(SlotEncoder.writeOrder)))
    }

    @Test("Unknown keys, out-of-range values and malformed input are refused, all named in one error", arguments: [
        ("iso=200", "unknown key \"iso\""),
        ("image_quality=RAW+FINE", "unknown key \"image_quality\""),
        ("why=because", "why is a note"),
        ("white_balance", "is not key=value"),
        ("white_balance=Sunny", "white_balance=Sunny"),
        ("film_sim=Kodachrome", "film_sim=Kodachrome"),
        ("dynamic_range=DR800", "dynamic_range=DR800"),
        ("grain=Huge", "grain=Huge"),
        ("color_chrome=Max", "color_chrome=Max"),
        ("highlight=4.5", "highlight=4.5"),
        ("highlight=0.3", "highlight=0.3"),
        ("shadow=-2.5", "shadow=-2.5"),
        ("shadow=nan", "shadow=nan"),
        ("color=5", "color=5"),
        ("color=1.5", "color=1.5"),
        ("sharpness=-5", "sharpness=-5"),
        ("noise_reduction=5", "noise_reduction=5"),
        ("clarity=6", "clarity=6"),
        ("wb_shift_r=10", "wb_shift_r=10"),
        ("wb_shift_b=-10", "wb_shift_b=-10"),
        ("kelvin=2400", "kelvin=2400"),
        ("kelvin=10010", "kelvin=10010"),
        ("kelvin=5005", "kelvin=5005"),
        ("name=", "name="),
        ("name=Fifteen chars!!", "name=Fifteen chars!!"),
        ("name=Café", "name=Café"),
    ])
    func refuses(_ arg: String, _ expected: String) {
        let m = message([arg])
        #expect(m.contains(expected), "\(m)")
        #expect(m.hasSuffix("Nothing was written."))
    }

    @Test("Combinations that can be judged without the camera")
    func combinations() {
        #expect(message(["white_balance=Kelvin"]).contains("white_balance=Kelvin needs kelvin="))
        #expect(message(["white_balance=Auto", "kelvin=5600"]).contains("kelvin is given with white_balance=Auto"))
        #expect(message(["film_sim=Acros", "color=2"]).contains("color is not written under a black-and-white film simulation (Acros)"))
        #expect(message(["film_sim=Sepia", "wb_shift_r=1", "color_chrome=Weak"]).contains("wb_shift_r is not written"))
        #expect(message(["color=1", "color=2"]).contains("color is given twice"))
        #expect(message([]).contains("Nothing to change"))
        let all = message(["iso=1", "clarity=9", "color=1"])
        #expect(all.contains("unknown key \"iso\"") && all.contains("clarity=9"), "every problem is listed, not only the first")
    }
}

@Suite("Slot edit (fuji set): the write")
struct SlotEditRunTests {
    /// A verified body (X100VI 1.31) whose C1 holds `look`.
    private func camera(_ look: Recipe = .testLook(whiteBalance: .daylight, kelvin: 0),
                        _ change: @escaping @Sendable (isolated FakePTPCamera) -> Void = { _ in }) async throws -> (FakePTPCamera, FujiCamera) {
        let fake = FakePTPCamera()
        await fake.configure {
            $0.firmware = "1.31"
            $0.seed(slot: 1, recipe: look)
            change($0)
        }
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()
        return (fake, cam)
    }

    private func refusal(_ cam: FujiCamera, slot: Int = 1, _ args: [String], sink: BackupSink = BackupSink()) async -> String {
        do {
            _ = try await SlotEdit.run(cam, slot: slot, changes: try SlotEdit.parse(args), keepBackup: sink.keep)
            return ""
        } catch {
            return (error as? CameraError)?.description ?? "\(error)"
        }
    }

    /// Slot property writes (everything but the edit cursor).
    private func valueWrites(_ fake: FakePTPCamera) async -> [PropWrite] {
        await fake.writes.filter { $0.propID != FujiProp.slot }
    }

    @Test("white_balance=Auto on a Daylight slot: the recipe writer's exact sequence, only white balance differs, backup first")
    func oneSetting() async throws {
        let look = Recipe.testLook(whiteBalance: .daylight, kelvin: 0)
        let (fake, cam) = try await camera(look)
        let before = try await cam.readSlot(1)
        let sink = BackupSink()
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]), keepBackup: sink.keep)

        #expect(out.ok && out.wrote)
        #expect(out.changes == [.init(field: "white_balance", before: "Daylight", after: "Auto")])
        #expect(out.stray.isEmpty && out.otherSlotsChanged.isEmpty)
        #expect(out.backupPath == "backups/test.json")
        #expect(out.after.name == before.name)

        // The same commands `fuji load` would send for the edited look: nothing written "directly".
        var edited = look
        edited.whiteBalance = .auto
        let sent = await valueWrites(fake)
        #expect(sent == Array(SlotEncoder.plan(slot: 1, recipe: edited, base: before.rawProps).dropFirst()))
        #expect(Set(sent.map(\.propID)).isDisjoint(with: FujiProp.neverWritten))

        // The backup holds all seven slots as they were, and was kept before the first value was written.
        #expect(sink.count == 1)
        #expect(sink.backup?.slots.count == 7)
        #expect(sink.backup?.slots.first == before)
        let kept = try #require(sink.at)
        let firstValue = await fake.commands.first { $0.op == PTP.Op.setDevicePropValue && UInt16($0.params[0]) != FujiProp.slot }
        #expect(try #require(firstValue).at > kept)

        // Only white balance differs in the slot's bytes.
        let was = Dictionary(uniqueKeysWithValues: before.rawProps.map { ($0.id, $0.bytes) })
        let differing = out.after.rawProps.filter { was[$0.id] != $0.bytes }.map(\.id)
        #expect(differing == [FujiProp.whiteBalance])
    }

    @Test("Several settings at once, and a new name")
    func several() async throws {
        let (_, cam) = try await camera()
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["highlight=1.5", "wb_shift_b=4", "name=Evening"]),
                                         keepBackup: BackupSink().keep)
        #expect(out.ok)
        #expect(out.changes == [
            .init(field: "name", before: "Test", after: "Evening"),
            .init(field: "wb_shift", before: "R+2 B-3", after: "R+2 B+4"),
            .init(field: "highlight", before: "-1", after: "+1.5"),
        ])
    }

    @Test("Firmware without verified writes is refused before anything is read; so is a body without verified writes")
    func verifiedFirmwareOnly() async throws {
        let (fake, cam) = try await camera { $0.firmware = "1.33" }
        let sink = BackupSink()
        let m = await refusal(cam, ["white_balance=Auto"], sink: sink)
        #expect(m.contains("not verified for writes") && m.contains("Nothing was written."))
        #expect(await fake.commands.map(\.op) == [PTP.Op.getDeviceInfo])
        #expect(sink.count == 0)

        let (other, cam2) = try await camera { $0.model = "X-E4" }
        #expect(await refusal(cam2, ["white_balance=Auto"]).contains("no verified slot writes"))
        #expect(await other.commands.map(\.op) == [PTP.Op.getDeviceInfo])
    }

    @Test("A slot with D-Range Priority or Smooth Skin on is refused: the recipe writer would turn it off unasked")
    func wouldChangeMore() async throws {
        for (prop, label) in [(FujiProp.dRangePriority, "D-Range Priority (0100 → 0000)"), (FujiProp.smoothSkin, "smooth skin (0300 → 0100)")] {
            let (fake, cam) = try await camera { $0.slots[1]?[prop] = PTPPack.u16(prop == FujiProp.smoothSkin ? 3 : 1) }
            let sink = BackupSink()
            let m = await refusal(cam, ["white_balance=Auto"], sink: sink)
            #expect(m.contains("would also change \(label)"), "\(m)")
            #expect(m.hasSuffix("Nothing was written."))
            #expect(await valueWrites(fake).isEmpty)
            #expect(sink.count == 0, "no backup file for a refused edit")
        }
    }

    @Test("A guarded edit cannot replace DR Auto even when explicitly changing dynamic range")
    func inexpressible() async throws {
        let (fake, cam) = try await camera { $0.slots[1]?[FujiProp.dynamicRange] = PTPPack.u16(0xFFFF) }
        let m = await refusal(cam, ["white_balance=Auto"])
        #expect(m.contains("a recipe can't express (dynamic range Auto/Unknown)"), "\(m)")
        #expect(await valueWrites(fake).isEmpty)
        let sink = BackupSink()
        #expect(await refusal(cam, ["dynamic_range=DR200"], sink: sink).contains("DR Auto"))
        #expect(sink.count == 0)
        #expect(await valueWrites(fake).isEmpty)

        // An off-table noise reduction would be rewritten as 0: refused as a change nobody asked for.
        let (_, cam2) = try await camera { $0.slots[1]?[FujiProp.highISONR] = PTPPack.u16(0x1234) }
        #expect(await refusal(cam2, ["white_balance=Auto"]).contains("would also change NR"))
    }

    @Test("Kelvin: a number alone needs a slot already on Kelvin; with white_balance=Kelvin it goes right after the white balance")
    func kelvin() async throws {
        let (fake, cam) = try await camera()
        let m = await refusal(cam, ["kelvin=5200"])
        #expect(m.contains("the slot is on white balance Daylight, not Kelvin"), "\(m)")
        let missing = await refusal(cam, ["white_balance=Kelvin", "kelvin=5200"])
        #expect(missing.contains("lacks a backup of Kelvin"))
        #expect(await valueWrites(fake).isEmpty)

        await fake.configure { $0.slots[1]?[FujiProp.colorTemperature] = PTPPack.u16(5000) }
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Kelvin", "kelvin=5200"]), keepBackup: BackupSink().keep)
        #expect(out.ok)
        #expect(out.changes == [.init(field: "white_balance", before: "Daylight", after: "Kelvin (5200K)")])
        let ids = await valueWrites(fake).map(\.propID)
        let wb = try #require(ids.firstIndex(of: FujiProp.whiteBalance))
        #expect(ids[wb + 1] == FujiProp.colorTemperature)

        // Now on Kelvin: the number alone is enough.
        let again = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["kelvin=6300"]), keepBackup: BackupSink().keep)
        #expect(again.ok)
        #expect(again.changes == [.init(field: "white_balance", before: "Kelvin (5200K)", after: "Kelvin (6300K)")])
    }

    @Test("Leaving Kelvin sends no Kelvin number")
    func leavingKelvin() async throws {
        let (fake, cam) = try await camera(.testLook(whiteBalance: .kelvin, kelvin: 5600))
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Shade"]), keepBackup: BackupSink().keep)
        #expect(out.ok)
        #expect(!(await valueWrites(fake)).contains { $0.propID == FujiProp.colorTemperature })
    }

    @Test("Black and white: colour settings are refused on a monochrome slot; switching to one skips them and keeps them stored")
    func monochrome() async throws {
        let (fake, cam) = try await camera(.testLook(filmSim: .acros, whiteBalance: .auto, kelvin: 0)) { $0.rejectColorInMonochrome = true }
        let m = await refusal(cam, ["color=2", "wb_shift_r=1"])
        #expect(m.contains("color, wb_shift_r are not written under a black-and-white film simulation (Acros)"), "\(m)")
        #expect(await valueWrites(fake).isEmpty)
        // Another setting on the same slot is fine and sends no colour-only property.
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["sharpness=1"]), keepBackup: BackupSink().keep)
        #expect(out.ok)
        #expect(Set(await valueWrites(fake).map(\.propID)).isDisjoint(with: FujiProp.colorOnly))

        let (fake2, cam2) = try await camera { $0.rejectColorInMonochrome = true }
        let before = try await cam2.readSlot(1)
        let toMono = try await SlotEdit.run(cam2, slot: 1, changes: try SlotEdit.parse(["film_sim=Acros+R"]), keepBackup: BackupSink().keep)
        #expect(toMono.ok)
        #expect(Set(await valueWrites(fake2).map(\.propID)).isDisjoint(with: FujiProp.colorOnly))
        for id in FujiProp.colorOnly {
            #expect(toMono.after.rawProps.first { $0.id == id } == before.rawProps.first { $0.id == id }, "the stored colour values stay")
        }
        // And back: the stored colour values are what the slot shows again.
        let back = try await SlotEdit.run(cam2, slot: 1, changes: try SlotEdit.parse(["film_sim=Classic Chrome"]), keepBackup: BackupSink().keep)
        #expect(back.ok)
        #expect(back.after == before)
    }

    @Test("Grain Off reading back as 7 is not a change (write 1, read 1/6/7)")
    func grainOff() async throws {
        var look = Recipe.testLook(whiteBalance: .auto, kelvin: 0)
        look.grain = .off
        let (_, cam) = try await camera(look) { $0.slots[1]?[FujiProp.grain] = PTPPack.u16(7) }
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["sharpness=2"]), keepBackup: BackupSink().keep)
        #expect(out.ok, "\(out.stray)")
        #expect(out.changes == [.init(field: "sharpness", before: "-2", after: "+2")])
    }

    @Test("Asking for what the slot already holds writes nothing and saves no backup")
    func alreadySo() async throws {
        let (fake, cam) = try await camera()
        let sink = BackupSink()
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Daylight", "name=Test"]), keepBackup: sink.keep)
        #expect(!out.wrote && out.ok && out.changes.isEmpty && out.backupPath == nil)
        #expect(await valueWrites(fake).isEmpty)
        #expect(sink.count == 0)
    }

    @Test("The slot keeps its own name, also one a recipe would shorten or replace")
    func nameKept() async throws {
        let long = "Twenty characters ok"   // the camera allows 25; a recipe name is cut at 14
        let (fake, cam) = try await camera { $0.slots[1]?[FujiProp.name] = PTPPack.string(long) }
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["clarity=2"]), keepBackup: BackupSink().keep)
        #expect(out.ok && out.after.name == long)
        #expect(await valueWrites(fake).first == PropWrite(propID: FujiProp.name, bytes: PTPPack.string(long)))

        // A slot nobody has named (one null character on some bodies) stays unnamed: never "AI Look".
        let (_, cam2) = try await camera {
            $0.emptyNameIsOneNull = true
            $0.slots[1]?[FujiProp.name] = Data([1, 0, 0])
        }
        let unnamed = try await SlotEdit.run(cam2, slot: 1, changes: try SlotEdit.parse(["clarity=2"]), keepBackup: BackupSink().keep)
        #expect(unnamed.ok && unnamed.after.name == "")
    }

    @Test("DR the camera steps down is reported, not passed off as done")
    func drStepDown() async throws {
        var look = Recipe.testLook(whiteBalance: .auto, kelvin: 0)
        look.dynamicRange = .dr100
        let (_, cam) = try await camera(look) { $0.rejectDRAbove = 200 }
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["dynamic_range=DR400"]), keepBackup: BackupSink().keep)
        #expect(!out.ok)
        #expect(out.report?.rejected == ["DR stepped down to DR200 (camera ISO too low for more)"])
        #expect(out.missed == ["DR reads c800, not 9001"])
        #expect(out.changes == [.init(field: "dynamic_range", before: "DR100", after: "DR200")])
    }

    @Test("A write that doesn't stick, or one that moves another property, is not ok")
    func notAsAsked() async throws {
        let (_, cam) = try await camera { $0.ignoreWrites = [FujiProp.whiteBalance] }
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]), keepBackup: BackupSink().keep)
        #expect(!out.ok && out.changes.isEmpty)
        #expect(out.report?.mismatched.isEmpty == false)
        #expect(out.missed == ["WB reads 0400, not 0200"])

        let (_, cam2) = try await camera { $0.writeSideEffects = [FujiProp.clarity: [FujiProp.imageQuality: PTPPack.u16(5)]] }
        let moved = try await SlotEdit.run(cam2, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]), keepBackup: BackupSink().keep)
        #expect(!moved.ok)
        #expect(moved.stray == ["image quality 0400 → 0500"])
    }

    @Test("A refusal of a value the slot already holds is a note, not a failure: the slot reads back as asked")
    func harmlessRefusal() async throws {
        // The writer re-sends clarity with every look; some drive modes refuse it.
        let (_, cam) = try await camera { $0.rejectProps = [FujiProp.clarity] }
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]), keepBackup: BackupSink().keep)
        #expect(out.ok && out.missed.isEmpty)
        #expect(out.report?.rejected == ["clarity skipped (camera must be in single-shot drive mode)"])
        #expect(out.changes == [.init(field: "white_balance", before: "Daylight", after: "Auto")])

        // Asked for and refused: that is a failure.
        let (_, cam2) = try await camera { $0.rejectProps = [FujiProp.clarity] }
        let asked = try await SlotEdit.run(cam2, slot: 1, changes: try SlotEdit.parse(["clarity=3"]), keepBackup: BackupSink().keep)
        #expect(!asked.ok)
        #expect(asked.missed == ["clarity reads 0000, not 1e00"])
    }

    @Test("The other slots are read again and compared with the backup")
    func otherSlots() async throws {
        // A fault the comparison must catch: C5's sharpness moves while C1 is written.
        let (_, cam) = try await camera { $0.otherSlotSideEffects = [FujiProp.whiteBalance: [5: [FujiProp.sharpness: PTPPack.i16(30)]]] }
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]), keepBackup: BackupSink().keep)
        #expect(out.otherSlotsChanged == [5])
        #expect(!out.ok)
        #expect(out.report?.isClean == true && out.missed.isEmpty && out.stray.isEmpty, "C1 itself was written as asked")
    }

    @Test("An unplug mid-write throws after the backup was kept")
    func unplug() async throws {
        let (_, cam) = try await camera { $0.disconnectOnWrite = 12 }
        let sink = BackupSink()
        await #expect(throws: CameraError.self) {
            try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]), keepBackup: sink.keep)
        }
        #expect(sink.count == 1)
    }

    @Test("A failing backup callback stops the edit before anything is written")
    func backupMustSucceed() async throws {
        let (fake, cam) = try await camera()
        await #expect(throws: CameraError.self) {
            try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]),
                                   keepBackup: { _ in throw CameraError.invalid("disk full") })
        }
        #expect(await valueWrites(fake).isEmpty)
    }

    @Test("Slot numbers outside 1–7 are refused before the camera")
    func slotRange() async throws {
        let (fake, cam) = try await camera()
        let before = await fake.commands.count
        #expect(await refusal(cam, slot: 8, ["white_balance=Auto"]).contains("Slot must be 1–7"))
        #expect(await fake.commands.count == before)
    }

    @Test("The rehearsal camera (fuji set --rehearse): C1 from Daylight to Auto, clean")
    func rehearsal() async throws {
        let cam = FujiCamera(transport: RehearsalSlotCamera(), timing: .immediate)
        try await cam.connect()
        let out = try await SlotEdit.run(cam, slot: 1, changes: try SlotEdit.parse(["white_balance=Auto"]), keepBackup: BackupSink().keep)
        #expect(out.ok)
        #expect(out.changes == [.init(field: "white_balance", before: "Daylight", after: "Auto")])
    }
}
