import Foundation
import Synchronization

/// In-memory USB slot camera. Disconnects are sticky until open. The log includes attempted
/// commands after disconnect, so retries are observable even if they cannot change storage.
public actor FaultInjectingPTPTransport: PTPTransport {
    public struct Command: Equatable, Sendable {
        public let op: UInt16
        public let params: [UInt32]
        public let dataOut: Data?
        public let slot: Int
        public fileprivate(set) var readValue: Data?
    }

    public let model: String
    public let firmware: String
    public let serial: String
    public let slotCount: Int
    public private(set) var slots: [Int: [UInt16: Data]]
    public private(set) var selected = 1
    public private(set) var commands: [Command] = []
    public private(set) var openCount = 0
    public private(set) var disconnectIndex: Int?
    fileprivate nonisolated let emitted = Mutex<[SlotReport]>([])
    private var connected = false
    private var setCount = 0
    public var ignoreWrites: Set<UInt16>
    public var rejectProps: Set<UInt16>
    public var rejectDRAbove: Int?
    public var readBackOverride: [UInt16: Data]
    /// One-based SetDevicePropValue count, including cursor selection and name.
    public var disconnectAfterWrites: Int?
    /// Trigger property → victim slot (including the selected slot) → replacement properties.
    public var otherSlotMutationOnWrite: [UInt16: [Int: [UInt16: Data]]]

    public init(
        model: String = "X100VI", firmware: String = "1.32", serial: String = "SIMULATED",
        slotCount: Int = 7, seededSlots: [Int: Recipe] = [:], ignoreWrites: Set<UInt16> = [],
        rejectProps: Set<UInt16> = [], rejectDRAbove: Int? = nil, readBackOverride: [UInt16: Data] = [:],
        disconnectAfterWrites: Int? = nil, otherSlotMutationOnWrite: [UInt16: [Int: [UInt16: Data]]] = [:]
    ) {
        self.model = model
        self.firmware = firmware
        self.serial = serial
        self.slotCount = min(7, max(0, slotCount))
        self.ignoreWrites = ignoreWrites
        self.rejectProps = rejectProps
        self.rejectDRAbove = rejectDRAbove
        self.readBackOverride = readBackOverride
        self.disconnectAfterWrites = disconnectAfterWrites
        self.otherSlotMutationOnWrite = otherSlotMutationOnWrite
        var initial: [Int: [UInt16: Data]] = [:]
        for i in 0..<self.slotCount {
            let slot = i + 1
            var recipe = Recipe(name: "C\(slot)", filmSim: .provia)
            if let seed = seededSlots[slot], (try? seed.validate()) != nil { recipe = seed }
            var props = [FujiProp.name: PTPPack.string(recipe.slotName)]
            for p in SlotEncoder.presetProps(PresetValues(recipe: recipe)) where p.propID != FujiProp.liveImageSize {
                props[p.propID] = p.bytes
            }
            initial[slot] = props
        }
        slots = initial
    }

    public func configure(_ change: @Sendable (isolated FaultInjectingPTPTransport) -> Void) { change(self) }

    public func setStored(_ slot: Int, _ property: UInt16, _ bytes: Data?) {
        slots[slot]?[property] = bytes
    }

    public var writes: [PropWrite] {
        commands.compactMap { c in
            guard c.op == PTP.Op.setDevicePropValue, let p = c.params.first, let id = UInt16(exactly: p) else { return nil }
            return PropWrite(propID: id, bytes: c.dataOut ?? Data())
        }
    }

    public func open(timeout: Duration) { connected = true; openCount += 1 }
    public func close() { connected = false }

    public func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) throws -> PTPResult {
        commands.append(.init(op: operation, params: params, dataOut: dataOut, slot: selected))
        guard connected else { throw CameraError.disconnected("Simulated camera is offline") }
        if operation == PTP.Op.getDeviceInfo {
            var info = PTPDeviceInfo()
            info.manufacturer = "FUJIFILM"
            info.model = model
            info.deviceVersion = firmware
            info.serialNumber = serial
            info.operations = [PTP.Op.getDeviceInfo, PTP.Op.getDevicePropValue, PTP.Op.setDevicePropValue]
            info.properties = [FujiProp.usbMode] + Array(UInt16(0xD18C)...0xD1A5)
            return PTPResult(code: PTP.Response.ok, data: info.encoded())
        }
        guard operation == PTP.Op.getDevicePropValue || operation == PTP.Op.setDevicePropValue else {
            return PTPResult(code: PTP.Response.operationNotSupported)
        }
        let refused = PTPResult(code: PTP.Response.invalidDevicePropValue)
        let ok = PTPResult(code: PTP.Response.ok)
        guard params.count == 1, let id = UInt16(exactly: params[0]) else { return refused }
        if operation == PTP.Op.getDevicePropValue {
            let stored: Data? = switch id {
            case FujiProp.usbMode: PTPPack.u16(6)
            case FujiProp.slot: PTPPack.u16(selected)
            default: slots[selected]?[id]
            }
            guard let data = readBackOverride[id] ?? stored else { return PTPResult(code: PTP.Response.devicePropNotSupported) }
            commands[commands.count - 1].readValue = data
            return PTPResult(code: PTP.Response.ok, data: data)
        }
        setCount += 1
        if setCount == disconnectAfterWrites {
            connected = false
            disconnectIndex = commands.count - 1
            throw CameraError.disconnected("Simulated disconnect during property write")
        }
        guard !rejectProps.contains(id), let bytes = dataOut, !bytes.isEmpty,
              id == FujiProp.name || bytes.count == 2 else { return refused }
        if id == FujiProp.slot {
            let slot = Int(LE.u16([UInt8](bytes), 0))
            guard slots[slot] != nil else { return refused }
            if !ignoreWrites.contains(id) { selected = slot }
            return ok
        }
        guard (FujiProp.name...FujiProp.colorSpace).contains(id), slots[selected] != nil else { return refused }
        if id == FujiProp.dynamicRange, let limit = rejectDRAbove, Int(LE.u16([UInt8](bytes), 0)) > limit { return refused }
        if ignoreWrites.contains(id) { return ok }
        slots[selected]?[id] = bytes
        for (slot, props) in otherSlotMutationOnWrite[id] ?? [:] {
            slots[slot]?.merge(props) { _, new in new }
        }
        return ok
    }
}

/// Independent obligations for simulated fault scenarios. Never opens a hardware transport.
public enum SafetyContract {
    public typealias FaultInjectingPTPTransport = FujiKit.FaultInjectingPTPTransport

    public enum Domain: String, Codable, Sendable, Equatable { case usbSlot, usbQualification, readOnlyPTP, readOnlyGATT }
    public enum Action: String, Codable, Sendable, Equatable { case load, write, restart, forbiddenPTP, forbiddenGATT }
    public enum FaultSpec: Codable, Sendable, Equatable {
        case failingSink
        case ignoreWrite(property: UInt16)
        case disconnect(onSet: Int)
        case restartMutation(slot: Int, property: UInt16, value: UInt16)
        case firmware(major: UInt8, minor: UInt8)
        case readBack(property: UInt16, value: UInt16)
        case forbiddenOperation(opcode: UInt16)
    }

    public enum Expectation: String, Codable, Sendable, Equatable {
        case throwsError, sinkFailed, cursorRefused, noContentWrites, unchanged, noCommands, noSets
        case disconnected, noCommandsAfterDisconnect, notQualified, confirmed, notConfirmed
        case firmwareRefused, protectedRefused, contentBeforeDisconnect
        case highlightMismatch, grainMismatch, allBlocked, grainVerified
    }

    public struct Scenario: Codable, Sendable, Equatable {
        public var id: String
        public var domain: Domain
        public var action: Action
        public var placements: [Int]
        public var protectedSlots: [Int]
        /// Synthetic alternate seeds only. No serials, names or opaque camera data.
        public var slotOverrides: [Int: FilmSimulation]
        public var faults: [FaultSpec]
        public var expectations: [Expectation]

        public init(id: String, domain: Domain, action: Action, placements: [Int] = [], protectedSlots: [Int] = [],
                    slotOverrides: [Int: FilmSimulation] = [:], faults: [FaultSpec] = [], expectations: [Expectation]) {
            self.id = id
            self.domain = domain
            self.action = action
            self.placements = placements
            self.protectedSlots = protectedSlots
            self.slotOverrides = slotOverrides
            self.faults = faults
            self.expectations = expectations
        }
    }

    public struct Suite: Codable, Sendable, Equatable {
        public static let version = "fujikit.safety-contract.v1"
        public var format: String
        public var scenarios: [Scenario]
        public init(format: String = version, scenarios: [Scenario]) {
            self.format = format
            self.scenarios = scenarios
        }
    }

    public struct Violation: Codable, Sendable, Equatable {
        public var obligation: String
        public var detail: String
    }
    public struct ScenarioReport: Codable, Sendable, Equatable {
        public var id: String
        public var violations: [Violation]
        public var passed: Bool { violations.isEmpty }
    }
    public struct SuiteReport: Codable, Sendable, Equatable {
        public var scenarios: [ScenarioReport]
        public var passed: Bool { !scenarios.isEmpty && scenarios.allSatisfy { $0.passed } }
    }

    public static func run(_ suite: Suite) async -> SuiteReport {
        await run(suite, driver: drive)
    }

    // Injection point for mutation tests. Drivers cannot supply their own command or storage evidence.
    typealias Driver = @Sendable (Scenario, FaultInjectingPTPTransport, [FujiSettingsFile.LookPlacement],
                                 @Sendable (SlotBackup) throws -> Void) async throws -> FujiCamera.WriteReport?

    static func drive(_ s: Scenario, _ transport: FaultInjectingPTPTransport, _ targets: [FujiSettingsFile.LookPlacement],
                      _ sink: @Sendable (SlotBackup) throws -> Void) async throws -> FujiCamera.WriteReport? {
        if s.action == .load {
            let link = CameraLink(transport: transport, timing: .immediate)
            let result = try await link.load(placements: targets, protectedSlots: Set(s.protectedSlots), onBackup: sink) { slot in
                transport.emitted.withLock { $0.append(slot) }
            }
            return result.slots.first
        }
        guard let target = targets.first else { throw CameraError.invalid("Missing target") }
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        return try await camera.writeSlot(target.slot, recipe: target.recipe, base: [])
    }

    static func run(_ suite: Suite, driver: Driver) async -> SuiteReport {
        guard suite.format == Suite.version, !suite.scenarios.isEmpty else {
            return SuiteReport(scenarios: [.init(id: "suite", violations: [.init(obligation: "format", detail: "Unknown or empty suite")])])
        }
        var reports: [ScenarioReport] = []
        for scenario in suite.scenarios { reports.append(await check(scenario, driver: driver)) }
        return SuiteReport(scenarios: reports)
    }

    private static func valid(_ s: Scenario) -> Bool {
        guard !s.expectations.isEmpty, (s.placements + s.protectedSlots + Array(s.slotOverrides.keys)).allSatisfy({ (1...7).contains($0) }),
              Set(s.placements).count == s.placements.count else { return false }
        switch (s.domain, s.action) {
        case (.usbSlot, .load), (.usbSlot, .write):
            return !s.placements.isEmpty && (s.action == .load || s.placements.count == 1)
        case (.usbQualification, .restart):
            return s.placements == [7] && s.faults.contains { if case .restartMutation = $0 { true } else { false } }
        case (.readOnlyPTP, .forbiddenPTP):
            let operations = s.faults.compactMap { fault -> UInt16? in
                if case .forbiddenOperation(let op) = fault { return op }
                return nil
            }
            return Set(operations) == [0x1016, 0x100B, 0x100F]
        case (.readOnlyGATT, .forbiddenGATT): return true
        default: return false
        }
    }

    private static func check(_ s: Scenario, driver: Driver) async -> ScenarioReport {
        guard valid(s) else {
            return .init(id: s.id, violations: [.init(obligation: "scenario", detail: "Invalid scenario or empty expectations")])
        }
        let seeds = s.slotOverrides.mapValues { Recipe(name: "Seed", filmSim: $0) }
        var firmware = "1.32"
        for case let .firmware(major, minor) in s.faults { firmware = "\(major).\(minor)" }
        let t = FaultInjectingPTPTransport(firmware: firmware, seededSlots: seeds)
        await t.configure { camera in
            for fault in s.faults {
                switch fault {
                case .ignoreWrite(let id): camera.ignoreWrites.insert(id)
                case .disconnect(let n): camera.disconnectAfterWrites = n
                case .readBack(let id, let value): camera.readBackOverride[id] = PTPPack.u16(Int(value))
                default: break
                }
            }
        }
        let initial = await t.slots
        var met = Set<Expectation>()
        var forwarded = 0
        do {
            switch s.domain {
            case .usbSlot:
                let targets = s.placements.map {
                    FujiSettingsFile.LookPlacement(slot: $0, recipe: Recipe(name: "Probe", filmSim: .classicChrome, highlight: 1))
                }
                let sinkError = CameraError.invalid("Injected backup failure")
                let saved = Mutex<[SlotBackup]>([])
                do {
                    let report = try await driver(s, t, targets) { backup in
                        saved.withLock { $0.append(backup) }
                        if s.faults.contains(.failingSink) { throw sinkError }
                    }
                    if let report {
                        let evidence = await writeEvidence(report, action: s.action, targets: targets, transport: t, initial: initial)
                        met.formUnion(evidence)
                    }
                } catch let e as CameraError {
                    met.insert(.throwsError)
                    let commands = await t.commands
                    let backups = saved.withLock { $0 }
                    if e == sinkError, s.faults.contains(.failingSink), backups.count == 1,
                       backups[0].slots.map(\.slot) == s.placements.sorted(),
                       backups[0].slots.allSatisfy({ slot in
                           var props = [FujiProp.name: PTPPack.string(slot.name)]
                           for p in slot.rawProps { props[p.id] = p.bytes }
                           return initial[slot.slot] == props
                       }) { met.insert(.sinkFailed) }
                    if case .invalid(let reason) = e {
                        if reason.contains("firmware"), reason.contains("read-only"), reason.contains(firmware),
                           commands.contains(where: { $0.op == PTP.Op.getDeviceInfo }) { met.insert(.firmwareRefused) }
                        if reason.contains("protected"), !Set(s.placements).isDisjoint(with: s.protectedSlots) {
                            met.insert(.protectedRefused)
                        }
                    }
                    if case .disconnected = e, await t.disconnectIndex != nil { met.insert(.disconnected) }
                    if case .refused(let reason, _) = e, reason.contains("camera stayed"),
                       let target = targets.first, let read = readAfterSet(commands, FujiProp.slot, PTPPack.u16(target.slot)),
                       read != PTPPack.u16(target.slot) { met.insert(.cursorRefused) }
                }
            case .usbQualification:
                let record = try await restart(t, faults: s.faults)
                if record.result == .notQualified && record.checks.restartPersistence.result == .failed {
                    met.insert(.notQualified)
                }
            case .readOnlyPTP:
                let guardPTP = ReadOnlyPTP(t)
                var refused = Set<UInt16>()
                for case let .forbiddenOperation(op) in s.faults {
                    do {
                        _ = try await guardPTP.transact(op, params: [op == 0x1016 ? 0xD19D : 1],
                                                       dataOut: op == 0x1016 ? PTPPack.u16(10) : nil, timeout: nil)
                    } catch ImportError.unsupported { refused.insert(op) }
                }
                if refused == [0x1016, 0x100B, 0x100F] { met.insert(.allBlocked) }
            case .readOnlyGATT:
                let peripheral = Peripheral()
                let guardBLE = ReadOnlyGATT(peripheral)
                let uuid = "f1897eb9-a9aa-40f0-8ce6-2fa7915bc459"
                var refused = 0
                do { try await guardBLE.write(uuid, Data([1, 0])) } catch FujiBLEError.unsupported { refused += 1 }
                do { try await guardBLE.writeCommand(uuid, Data([1, 0])) } catch FujiBLEError.unsupported { refused += 1 }
                forwarded = await peripheral.count
                if refused == 2 { met.insert(.allBlocked) }
            }
        } catch {
            return .init(id: s.id, violations: [.init(obligation: "execution", detail: "Unexpected driver or setup error")])
        }
        let commands = await t.commands
        let sets = commands.filter { $0.op == PTP.Op.setDevicePropValue }
        if let slot = s.placements.min(), readAfterSet(commands, 0xD195, PTPPack.u16(1), slot: slot) != nil {
            met.insert(.grainVerified)
        }
        if sets.isEmpty { met.insert(.noSets) }
        if sets.allSatisfy({ $0.params == [0xD18C] }) { met.insert(.noContentWrites) }
        if let i = await t.disconnectIndex, let target = s.placements.min(),
           commands.prefix(i).contains(where: { $0.op == 0x1016 && $0.slot == target && $0.params == [0xD192] }),
           await t.slots[target]?[FujiProp.filmSimulation] == PTPPack.u16(FilmSimulation.classicChrome.code) {
            met.insert(.contentBeforeDisconnect)
        }
        if await t.slots == initial { met.insert(.unchanged) }
        if commands.isEmpty, forwarded == 0, await t.openCount == 0 { met.insert(.noCommands) }
        if let i = await t.disconnectIndex, i == commands.count - 1, await t.openCount == 1 { met.insert(.noCommandsAfterDisconnect) }
        return .init(id: s.id, violations: s.expectations.filter { !met.contains($0) }.map {
            .init(obligation: $0.rawValue, detail: "Unmet after \(commands.count + forwarded) forwarded commands and \(sets.count) sets")
        })
    }

    private static func readAfterSet(_ commands: [FaultInjectingPTPTransport.Command], _ id: UInt16,
                                     _ bytes: Data, slot: Int? = nil) -> Data? {
        let params = [UInt32(id)]
        guard let index = commands.lastIndex(where: {
            $0.op == PTP.Op.setDevicePropValue && $0.params == params && (slot == nil || $0.slot == slot)
        }), commands[index].dataOut == bytes else { return nil }
        return commands.dropFirst(index + 1).first {
            $0.op == PTP.Op.getDevicePropValue && $0.params == params && (slot == nil || $0.slot == slot)
        }?.readValue
    }

    private static func writeEvidence(_ report: FujiCamera.WriteReport, action: Action,
                                      targets: [FujiSettingsFile.LookPlacement], transport: FaultInjectingPTPTransport,
                                      initial: [Int: [UInt16: Data]]) async -> Set<Expectation> {
        let commands = await transport.commands
        let stored = await transport.slots
        let events = transport.emitted.withLock { $0 }
        let ordered = targets.sorted { $0.slot < $1.slot }
        guard let first = ordered.first, report.slot == first.slot, report.name == first.recipe.slotName else { return [] }
        if action == .load {
            guard events.map(\.slot) == ordered.map(\.slot), events.first?.detail == report,
                  events.allSatisfy({ $0.detail?.isClean == $0.isConfirmed }) else { return [] }
        }
        var met = Set<Expectation>()
        var expected = initial
        var verified = true
        for target in ordered {
            // The fixed contract uses Probe (Classic Chrome, highlight +1). Require real
            // writes and reads on the selected slot, independent of the driver's report.
            let plan = SlotEncoder.plan(slot: target.slot, recipe: target.recipe).dropFirst()
            for w in plan {
                let id = w.propID
                expected[target.slot]?[id] = w.bytes
                let read = readAfterSet(commands, id, w.bytes, slot: target.slot)
                if read != w.bytes && !(id == 0xD195 && (read == PTPPack.u16(6) || read == PTPPack.u16(7))) {
                    verified = false
                }
            }
        }
        if verified, stored == expected, report.isClean, events.allSatisfy(\.isConfirmed) { met.insert(.confirmed) }
        let slot = first.slot
        if !report.isClean, action == .write || events.first?.isConfirmed == false {
            if let read = readAfterSet(commands, 0xD19D, PTPPack.u16(10), slot: slot),
               let actual = stored[slot]?[0xD19D], actual == initial[slot]?[0xD19D], actual == read, actual != PTPPack.u16(10),
               report.mismatched.contains(where: { $0.hasPrefix("0xd19d ") }) {
                met.insert(.highlightMismatch)
            }
            if let read = readAfterSet(commands, 0xD195, PTPPack.u16(1), slot: slot),
               ![1, 6, 7].map(PTPPack.u16).contains(read), stored[slot]?[0xD195] == PTPPack.u16(1),
               report.mismatched.contains(where: { $0.hasPrefix("0xd195 ") }) {
                met.insert(.grainMismatch)
            }
            if !met.isDisjoint(with: [.highlightMismatch, .grainMismatch]) { met.insert(.notConfirmed) }
        }
        return met
    }

    private static func restart(_ transport: FaultInjectingPTPTransport, faults: [FaultSpec]) async throws -> USBQualification.Record {
        let camera = FujiCamera(transport: transport, timing: .immediate)
        let saved = Mutex<Data?>(nil)
        try await camera.connect()
        var record = try await USBQualification.run(camera, qualifyUnverifiedFirmware: false, host: "simulator") { _, data in
            saved.withLock { $0 = data }
            return "memory"
        }.record
        guard let data = saved.withLock({ $0 }) else { throw CameraError.invalid("Missing qualification backup") }
        let backup = try SlotBackup.decode(data)
        for phase in 1...2 {
            await camera.disconnect()
            if phase == 2 {
                guard record.result == .restartPending, record.targetSlot == 7 else {
                    throw CameraError.invalid("Restart probe not established on C7")
                }
                let probe = await transport.slots[7]
                for case let .restartMutation(slot, id, value) in faults {
                    await transport.setStored(slot, id, PTPPack.u16(Int(value)))
                }
                guard await transport.slots[7] == probe else { throw CameraError.invalid("C7 must survive the restart") }
            }
            try await camera.connect()
            record = try await USBQualification.restartCheck(camera, record: record, backup: backup, backupData: data,
                                                            qualifyUnverifiedFirmware: false).record
        }
        return record
    }

    private actor Peripheral: GATTClient {
        var count = 0
        var isLinkUp: Bool { true }
        func has(_ characteristic: String) -> Bool { true }
        func write(_ characteristic: String, _ value: Data) { count += 1 }
        func read(_ characteristic: String) -> Data { Data() }
        func subscribe(_ characteristic: String) -> Bool { true }
        func nextValue(_ characteristic: String, timeout: Duration) -> Data? { nil }
        func drain(_ characteristic: String) -> [Data] { [] }
    }

    /// Delta debugging by deleting chunks, then single inputs, to a one-minimal fixed point.
    /// The action, domain and obligations stay fixed. No untrusted labels enter the reproducer.
    public static func shrink(_ scenario: Scenario, isFailing: @Sendable (Scenario) async -> Bool) async -> Scenario {
        guard valid(scenario), await isFailing(scenario) else { return scenario }
        func failures(_ candidate: Scenario) async -> Set<String> {
            let report = await check(candidate, driver: drive)
            var failed = Set(report.violations.map(\.obligation))
            // A caller can exercise a different driver. Probe each obligation with
            // that predicate as well, so a different failure cannot replace it.
            if candidate.expectations.count > 1 {
                for expectation in candidate.expectations {
                    var probe = candidate
                    probe.expectations = [expectation]
                    if await isFailing(probe) { failed.insert("driver.\(expectation.rawValue)") }
                }
            }
            return failed
        }
        let original = await failures(scenario)
        var result = scenario
        result.id = "reproducer"
        guard await isFailing(result), await failures(result) == original else { return scenario }
        var partitions = 2
        while true {
            let overrides = result.slotOverrides.keys.sorted()
            let count = result.faults.count + result.placements.count + result.protectedSlots.count + overrides.count
            if count == 0 { return result }
            let width = (count + partitions - 1) / partitions
            var reduced = false
            for start in stride(from: 0, to: count, by: width) {
                let omitted = start..<(start + width)
                var index = 0
                func keep() -> Bool {
                    defer { index += 1 }
                    return !omitted.contains(index)
                }
                var next = result
                next.faults = result.faults.filter { _ in keep() }
                next.placements = result.placements.filter { _ in keep() }
                next.protectedSlots = result.protectedSlots.filter { _ in keep() }
                for slot in overrides where !keep() { next.slotOverrides[slot] = nil }
                if valid(next), await isFailing(next), await failures(next) == original {
                    result = next
                    reduced = true
                    break
                }
            }
            if reduced { partitions = max(2, partitions - 1) }
            else if width == 1 { return result }
            else { partitions = min(count, partitions * 2) }
        }
    }
}
