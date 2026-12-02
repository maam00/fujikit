// Example: run a JavaScript/TypeScript port of `fuji qualify-usb` against the conformance trace.
// Written for the port in https://github.com/stefanovazzocell/filmkit (src/ptp/usb-qualify.ts, commit 25005b7).
// Adapt the three calls marked PORT to your own port's API; the simulated camera and the comparison are generic.
//
//   node --experimental-strip-types conformance/examples/filmkit-studio.mjs /path/to/filmkit/src/ptp/usb-qualify.ts
//
// Exit code 0 when every "core" scenario matches; other features are reported but don't fail the run.
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const portPath = process.argv[2]
if (!portPath) {
  console.error('usage: node --experimental-strip-types filmkit-studio.mjs <path to usb-qualify.ts> [trace.json]')
  process.exit(2)
}
const tracePath = process.argv[3] ?? new URL('../qualify-usb.trace.json', import.meta.url)
const port = await import(pathToFileURL(portPath).href)
const { scenarios } = JSON.parse(readFileSync(tracePath, 'utf8'))

const hex = b => Array.from(b, x => x.toString(16).padStart(2, '0')).join('')
const unhex = h => new Uint8Array((h.match(/../g) ?? []).map(x => parseInt(x, 16)))
const code = id => id.toString(16)
const isSlotProp = id => id >= 0xD18D && id <= 0xD1A4
const MONOCHROME = new Set([6, 7, 8, 9, 10, 12, 13, 14, 15])

// The simulated camera of conformance/README.md.
class SimulatedCamera {
  constructor(scenario) {
    this.camera = scenario.camera
    this.slots = structuredClone(scenario.initial_slots)
    this.global = { d16e: '0600' }
    this.selected = 1
    this.commands = []
    this.sets = 0
  }
  deviceInfo() {
    return {
      model: this.camera.model, serialNumber: this.camera.serial, manufacturer: 'FUJIFILM', deviceVersion: this.camera.firmware,
      properties: [0xD16E, ...Array.from({ length: 0xD1A5 - 0xD18C + 1 }, (_, i) => 0xD18C + i)],
      operations: [0x1001, 0x1002, 0x1003, 0x1008, 0x1009, 0x100C, 0x100D, 0x1014, 0x1015, 0x1016],
    }
  }
  get(id) {
    this.commands.push(`get ${code(id)}`)
    const v = isSlotProp(id) ? this.slots[this.selected]?.[code(id)] : this.global[code(id)]
    return v === undefined ? null : unhex(v)
  }
  set(id, bytes) {
    const c = this.camera, key = code(id), value = hex(bytes)
    this.commands.push(`set ${key} ${value}`)
    this.sets++
    if (c.disconnect_on_write && this.sets === c.disconnect_on_write) throw new Error('camera unplugged')
    if (id === 0xD18C) {
      const wanted = bytes[0] | (bytes[1] << 8)
      if (wanted > c.slot_count) return false
      this.selected = wanted
      return true
    }
    if (c.reject_props.includes(key) || c.reject_values[key]?.includes(value)) return false
    if (id === 0xD19F && c.reject_color_in_monochrome) {
      const sim = this.slots[this.selected]?.d192
      if (sim && MONOCHROME.has(parseInt(sim.slice(2, 4) + sim.slice(0, 2), 16))) return false
    }
    if (c.ignore_writes.includes(key)) return true
    if (id === 0xD18D && c.empty_name_is_one_null && value === '00') {
      this.slots[this.selected].d18d = '010000'
      return true
    }
    if (isSlotProp(id)) (this.slots[this.selected] ??= {})[key] = value
    else this.global[key] = value
    return true
  }
  io() { // PORT: the port's camera interface
    return {
      getDeviceInfo: async () => this.deviceInfo(),
      readProp: async id => this.get(id),
      writeProp: async (id, bytes) => this.set(id, bytes),
    }
  }
}

const sorted = v => (v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map(k => [k, sorted(v[k])])) : v)
const timing = port.IMMEDIATE_QUALIFY_TIMING
let coreFailed = 0

for (const s of scenarios) {
  const cam = new SimulatedCamera(s)
  let last
  const got = []
  const phase = async (label, body) => {
    const start = cam.commands.length
    const p = { phase: label }
    let go = false
    try {
      last = await body()
      const r = last.record
      p.outcome = { result: r.result, target: r.target, checks: Object.fromEntries(Object.entries(r.checks).map(([k, c]) => [k, c.result])) }
      go = last.ok
    } catch (e) {
      p.refused = true
      p.message = e.message
    }
    p.commands = cam.commands.slice(start)
    p.slots_after = structuredClone(cam.slots)
    got.push(p)
    return go
  }
  // PORT: the main run, then the restart check twice.
  if (await phase('run', () => port.runUSBQualification(cam.io(), {
    qualifyUnverifiedFirmware: true, host: 'conformance', date: '2026-12-02', timing, keepBackup: () => {},
  }))) {
    const again = () => port.runUSBRestartCheck(cam.io(), { record: last.record, backup: last.backup, backupJson: last.backupJson, qualifyUnverifiedFirmware: true, timing })
    if (await phase('restart-check-1', again)) await phase('restart-check-2', again)
  }

  const problems = []
  for (let i = 0; i < Math.max(got.length, s.phases.length); i++) {
    const want = s.phases[i], have = got[i]
    if (!want || !have) { problems.push(`phase ${i + 1}: reference ${want?.phase ?? 'none'}, port ${have?.phase ?? 'none'}`); continue }
    const n = Math.max(want.commands.length, have.commands.length)
    let at = -1
    for (let j = 0; j < n; j++) if (want.commands[j] !== have.commands[j]) { at = j; break }
    if (at >= 0) problems.push(`${want.phase}: command #${at + 1} reference "${want.commands[at] ?? 'none'}", port "${have.commands[at] ?? 'none'}"`)
    if (!!want.refused !== !!have.refused) problems.push(`${want.phase}: reference ${want.refused ? 'refuses' : 'runs'}, port ${have.refused ? 'refuses' : 'runs'}`)
    if (want.outcome && have.outcome) {
      if (want.outcome.result !== have.outcome.result) problems.push(`${want.phase}: result reference ${want.outcome.result}, port ${have.outcome.result}`)
      for (const [k, v] of Object.entries(want.outcome.checks)) if (have.outcome.checks[k] !== v) problems.push(`${want.phase}: ${k} reference ${v}, port ${have.outcome.checks[k]}`)
    }
    if (JSON.stringify(sorted(want.slots_after)) !== JSON.stringify(sorted(have.slots_after))) problems.push(`${want.phase}: the camera ends in a different state`)
  }
  const core = s.feature === 'core'
  if (problems.length && core) coreFailed++
  console.log(`${problems.length ? (core ? 'FAIL' : 'diff') : 'ok  '}  ${s.name} [${s.feature}]`)
  for (const p of problems.slice(0, 4)) console.log(`        ${p}`)
}
console.log(coreFailed ? `\n${coreFailed} core scenario(s) differ from the reference` : '\nall core scenarios match the reference')
process.exit(coreFailed ? 1 : 0)
