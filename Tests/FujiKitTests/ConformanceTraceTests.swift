// conformance/qualify-usb.trace.json is the published reference for ports of `fuji qualify-usb`: every
// Get/SetDevicePropValue FujiKit sends, per scenario, against the simulated camera described in conformance/README.md.
// This test regenerates it and fails if the committed file no longer matches what the code sends.
// To update the file after an intended change: FUJIKIT_WRITE_CONFORMANCE=1 swift test --filter ConformanceTrace
import Foundation
import Testing
@testable import FujiKit

@Suite("Conformance trace: the published qualify-usb command sequence matches the code")
struct ConformanceTraceTests {
    final class Box: @unchecked Sendable {
        var backup: SlotBackup?
        var data: Data?
    }

    struct Scenario: Sendable {
        var name: String
        var feature: String
        var about: String
        var model = "X100VI"
        var firmware = "1.32"
        var full = false
        var slotCount = 7
        var rejectProps: [UInt16] = []
        var rejectValues: [UInt16: [Data]] = [:]
        var ignoreWrites: [UInt16] = []
        var rejectColorInMonochrome = false
        var emptyNameIsOneNull = false
        var disconnectOnWrite = 0
        var seed: @Sendable (isolated FakePTPCamera) -> Void = { _ in }
    }

    static let scenarios: [Scenario] = [
        Scenario(name: "default", feature: "core", about: "Firmware without verified writes: the whole bar, then both runs of the restart check."),
        Scenario(name: "verified-firmware-recheck", feature: "core", about: "Firmware with verified writes: the same bar as a re-check.", firmware: "1.10"),
        Scenario(name: "monochrome-last-slot", feature: "core",
                 about: "The last slot holds a black-and-white look with hidden colour values; the camera refuses Color under a monochrome simulation.",
                 rejectColorInMonochrome: true, seed: { f in
                     f.seed(slot: 7, recipe: Recipe.testLook(name: "Night", filmSim: .acros, whiteBalance: .auto, kelvin: 0))
                     f.slots[7]?[FujiProp.monoWarmCool] = PTPPack.i16(20)
                     f.slots[7]?[FujiProp.monoMagentaGreen] = PTPPack.i16(-10)
                     f.slots[7]?[FujiProp.color] = PTPPack.i16(10)
                     f.slots[7]?[FujiProp.colorChrome] = PTPPack.u16(2)
                     f.slots[7]?[FujiProp.colorChromeFxBlue] = PTPPack.u16(1)
                     f.seed(slot: 3, recipe: Recipe.testLook(name: "Kelvin look"))
                 }),
        Scenario(name: "d-range-priority-on", feature: "core",
                 about: "The last slot has D-Range Priority on: it is forced off for the tones and put back, and the restore must pass.",
                 seed: { f in
                     f.seed(slot: 7, recipe: Recipe.testLook(name: "DRP look", whiteBalance: .auto, kelvin: 0))
                     f.slots[7]?[FujiProp.dRangePriority] = PTPPack.u16(1)
                 }),
        Scenario(name: "kelvin-last-slot", feature: "core", about: "The last slot is on a Kelvin white balance.",
                 seed: { f in f.seed(slot: 7, recipe: Recipe.testLook(name: "Kelvin look")) }),
        Scenario(name: "unnamed-last-slot", feature: "core",
                 about: "The last slot has no name, which the camera holds as one null character (01 00 00): the empty name is put back and the restore must pass.",
                 model: "X-E5", firmware: "1.12", emptyNameIsOneNull: true,
                 seed: { f in f.slots[7]?[FujiProp.name] = Data([1, 0, 0]) }),
        Scenario(name: "clarity-refused", feature: "core", about: "The camera refuses Clarity: not qualified, the slot is put back.",
                 rejectProps: [FujiProp.clarity]),
        Scenario(name: "highlight-does-not-stick", feature: "core",
                 about: "The camera answers OK for Highlight but keeps its own value: the readback fails, the slot is put back.",
                 ignoreWrites: [FujiProp.highlight]),
        Scenario(name: "unplugged-mid-write", feature: "core",
                 about: "The connection drops on the 20th SetDevicePropValue: no retry, no blind restore.", disconnectOnWrite: 20),
        Scenario(name: "older-body-refused", feature: "model-gate",
                 about: "A body the bar doesn't run on: refused before any command.", model: "X-T4", firmware: "2.12"),
        Scenario(name: "four-slot-body", feature: "slot-count",
                 about: "A body with four custom slots: C5–C7 refuse selection, the test runs on C4.", model: "X-S20", firmware: "3.10",
                 slotCount: 4, seed: { f in for s in 5...7 { f.slots[s] = nil } }),
        Scenario(name: "full-coverage", feature: "full",
                 about: "--full on a body without Reala Ace: every other value is written and read back, the refusal is listed.",
                 full: true, rejectValues: [FujiProp.filmSimulation: [PTPPack.u16(FujiFilmSim.realaAce)]]),
    ]

    static func code(_ id: UInt16) -> String { String(id, radix: 16) }

    static func slots(_ s: [Int: [UInt16: Data]]) -> [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        for (k, v) in s { out[String(k)] = Dictionary(uniqueKeysWithValues: v.map { (code($0.key), $0.value.hexString) }) }
        return out
    }

    static func run(_ s: Scenario) async -> [String: Any] {
        let fake = FakePTPCamera()
        await fake.configure { f in
            f.model = s.model
            f.firmware = s.firmware
            f.slotCount = s.slotCount
            f.rejectProps = Set(s.rejectProps)
            f.rejectValues = s.rejectValues.mapValues { Set($0) }
            f.ignoreWrites = Set(s.ignoreWrites)
            f.rejectColorInMonochrome = s.rejectColorInMonochrome
            f.emptyNameIsOneNull = s.emptyNameIsOneNull
            f.disconnectOnWrite = s.disconnectOnWrite == 0 ? nil : s.disconnectOnWrite
        }
        await fake.configure(s.seed)
        var out: [String: Any] = [
            "name": s.name, "feature": s.feature, "about": s.about, "full": s.full,
            "camera": [
                "model": s.model, "firmware": s.firmware, "serial": "12345678", "slot_count": s.slotCount,
                "reject_props": s.rejectProps.map(code), "ignore_writes": s.ignoreWrites.map(code),
                "reject_values": Dictionary(uniqueKeysWithValues: s.rejectValues.map { (code($0.key), $0.value.map(\.hexString)) }),
                "reject_color_in_monochrome": s.rejectColorInMonochrome, "empty_name_is_one_null": s.emptyNameIsOneNull,
                "disconnect_on_write": s.disconnectOnWrite,
            ] as [String: Any],
            "initial_slots": slots(await fake.slots),
        ]
        var phases: [[String: Any]] = []
        let box = Box()
        var record: USBQualification.Record?

        func phase(_ label: String, _ body: (FujiCamera) async throws -> USBQualification.Outcome) async -> Bool {
            let start = await fake.commands.count
            var p: [String: Any] = ["phase": label]
            var go = false
            do {
                let cam = FujiCamera(transport: fake, timing: .immediate)
                try await cam.connect(timeout: .seconds(1))
                let o = try await body(cam)
                record = o.record
                let c = o.record.checks
                var outcome: [String: Any] = [
                    "result": o.record.result.rawValue, "target": o.record.target,
                    "checks": ["write": c.write.result.rawValue, "readback": c.readback.result.rawValue,
                               "exact_restore": c.exactRestore.result.rawValue, "restart_persistence": c.restartPersistence.result.rawValue],
                ]
                if let cov = o.record.coverage {
                    outcome["coverage"] = ["result": cov.result.rawValue, "passed": cov.passedCount, "failed": cov.failed.count, "skipped": cov.skipped.count]
                }
                p["outcome"] = outcome
                go = o.ok
            } catch {
                p["refused"] = true
                p["message"] = (error as? CameraError)?.reason ?? "\(error)"
            }
            let all = await fake.commands
            p["commands"] = all[start...].compactMap { c -> String? in
                switch c.op {
                case PTP.Op.getDevicePropValue: "get \(code(UInt16(c.params[0])))"
                case PTP.Op.setDevicePropValue: "set \(code(UInt16(c.params[0]))) \(c.dataOut?.hexString ?? "")"
                default: nil
                }
            }
            p["slots_after"] = slots(await fake.slots)
            phases.append(p)
            return go
        }

        if await phase("run", { cam in
            try await USBQualification.run(cam, full: s.full, qualifyUnverifiedFirmware: true, host: "conformance", date: "2026-12-02",
                                           keepBackup: { b, d in box.backup = b; box.data = d; return "/backup" })
        }), let b = box.backup, let d = box.data {
            if await phase("restart-check-1", { cam in
                try await USBQualification.restartCheck(cam, record: record!, backup: b, backupData: d, qualifyUnverifiedFirmware: true)
            }) {
                _ = await phase("restart-check-2", { cam in
                    try await USBQualification.restartCheck(cam, record: record!, backup: b, backupData: d, qualifyUnverifiedFirmware: true)
                })
            }
        }
        out["phases"] = phases
        return out
    }

    static var file: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/qualify-usb.trace.json")
    }

    @Test func theCommittedTraceIsWhatTheCodeSends() async throws {
        var all: [[String: Any]] = []
        for s in Self.scenarios { all.append(await Self.run(s)) }
        let doc: [String: Any] = ["format": "fujikit.qualify-usb.conformance.v1", "scenarios": all]
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if ProcessInfo.processInfo.environment["FUJIKIT_WRITE_CONFORMANCE"] != nil {
            try data.write(to: Self.file)
        }
        let committed = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.file)) as? NSDictionary
        let fresh = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        #expect(committed == fresh, "conformance/qualify-usb.trace.json is out of date: FUJIKIT_WRITE_CONFORMANCE=1 swift test --filter ConformanceTrace")
        // What the reference itself must show.
        let byName = Dictionary(uniqueKeysWithValues: all.map { ($0["name"] as! String, $0["phases"] as! [[String: Any]]) })
        #expect((byName["older-body-refused"]?[0]["commands"] as? [String])?.isEmpty == true)
        #expect(((byName["default"]?.last?["outcome"] as? [String: Any])?["result"] as? String) == "qualified")
        #expect(((byName["four-slot-body"]?.last?["outcome"] as? [String: Any])?["target"] as? String) == "C4")
        #expect(((byName["d-range-priority-on"]?.last?["outcome"] as? [String: Any])?["result"] as? String) == "qualified")
    }
}
