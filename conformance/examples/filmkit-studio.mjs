// Example: run a JavaScript/TypeScript port of `fuji qualify-usb` against the conformance trace.
// Written for the port in https://github.com/stefanovazzocell/filmkit (src/ptp/usb-qualify.ts, API at 8426c92).
// Adapt the sections marked PORT to your own port's API; the simulated camera and the comparison are generic.
//
//   node --experimental-strip-types conformance/examples/filmkit-studio.mjs /path/to/filmkit/src/ptp/usb-qualify.ts
//
// Exit code 0 when every "core" scenario matches; other features are reported but don't fail the run.
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { isDeepStrictEqual } from 'node:util'

const reference = new URL('../qualify-usb.trace.json', import.meta.url)
const required = [
  'default', 'verified-firmware-recheck', 'monochrome-last-slot', 'd-range-priority-on',
  'kelvin-last-slot', 'unnamed-last-slot', 'clarity-refused', 'highlight-does-not-stick', 'unplugged-mid-write',
]

const checkNames = ['write', 'readback', 'exact_restore', 'restart_persistence']

// Never print a pass for an empty, truncated or downgraded core suite.
function validate(trace) {
  if (trace?.format !== 'fujikit.qualify-usb.conformance.v1' || !Array.isArray(trace.scenarios))
    throw new Error('expected a v1 USB qualification trace')
  const names = new Set()
  for (const s of trace.scenarios) {
    if (!s.name || names.has(s.name)) throw new Error('missing or duplicate scenario name')
    names.add(s.name)
    if (typeof s.full !== 'boolean' || !['core', 'model-gate', 'slot-count', 'full'].includes(s.feature))
      throw new Error(`invalid scenario: ${s.name}`)
    const restart = s.phases?.[0]?.outcome?.result === 'passed_current_session'
    const phases = restart ? ['run', 'restart-check-1', 'restart-check-2'] : ['run']
    if (!Array.isArray(s.phases) || !isDeepStrictEqual(s.phases.map(p => p.phase), phases))
      throw new Error(`missing or out-of-order phases: ${s.name}`)
    for (const p of s.phases) {
      const error = new Error(`invalid phase: ${s.name} ${p.phase}`)
      if (!Array.isArray(p.commands) || !p.slots_after) throw error
      if (p.refused === true) {
        if (p.outcome || s.feature === 'core' || p.commands.length) throw error
        continue
      }
      const r = p.outcome
      if (!p.commands.length || !r?.target || !r.result || s.full !== !!r.coverage ||
          !checkNames.every(key => ['passed', 'failed', 'not_run'].includes(r.checks?.[key]))) throw error
    }
  }
  for (const name of required) {
    if (!trace.scenarios.some(s => s.name === name && s.feature === 'core'))
      throw new Error(`missing required core scenario: ${name}`)
  }
}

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
    if (id === 0xD18C) return Uint8Array.of(this.selected, 0)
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
      if (bytes.length !== 2 || wanted < 1 || wanted > c.slot_count) return false
      if (c.ignore_writes.includes(key)) return true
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

// PORT: FilmKit keeps arrays of labels for five groups and a separate list of skipped values.
const groups = ['film_simulations', 'white_balances', 'grain', 'color_chrome', 'color_chrome_fx_blue']
function outcome(record) {
  const { result, target, checks, coverage } = record
  const value = { result, target, checks: Object.fromEntries(Object.entries(checks).map(([k, c]) => [k, c.result])) }
  if (coverage != null) {
    const size = values => {
      if (!Array.isArray(values)) throw new Error('expected FilmKit coverage list')
      return values.length
    }
    const count = key => groups.reduce((total, group) => total + size(coverage[group][key]), 0)
    value.coverage = { result: coverage.result, passed: count('passed'), failed: count('failed'), skipped: size(coverage.skipped) }
  }
  return value
}

async function compare(port, s) {
  const timing = port.IMMEDIATE_QUALIFY_TIMING
  const cam = new SimulatedCamera(s)
  const problems = []
  let last
  const got = []
  const phase = async (label, body) => {
    const start = cam.commands.length
    const p = { phase: label }
    try {
      last = await body()
    } catch {
      p.refused = true
    }
    if (!p.refused) {
      try {
        p.outcome = outcome(last.record)
      } catch {
        problems.push(`${label}: malformed port record`)
      }
    }
    p.commands = cam.commands.slice(start)
    p.slots_after = structuredClone(cam.slots)
    got.push(p)
    return !!p.outcome && last.ok === true
  }
  // PORT: the main run, then the restart check twice.
  if (await phase('run', () => port.runUSBQualification(cam.io(), {
    qualifyUnverifiedFirmware: true, host: 'conformance', date: '2026-12-02', full: s.full, timing, keepBackup: () => {},
  }))) {
    const again = () => port.runUSBRestartCheck(cam.io(), { record: last.record, backup: last.backup, backupJson: last.backupJson, qualifyUnverifiedFirmware: true, timing })
    if (await phase('restart-check-1', again)) await phase('restart-check-2', again)
  }

  for (let i = 0; i < Math.max(got.length, s.phases.length); i++) {
    const want = s.phases[i], have = got[i]
    if (!want || !have) { problems.push(`phase ${i + 1}: reference ${want?.phase ?? 'none'}, port ${have?.phase ?? 'none'}`); continue }
    const n = Math.max(want.commands.length, have.commands.length)
    let at = -1
    for (let j = 0; j < n; j++) if (want.commands[j] !== have.commands[j]) { at = j; break }
    if (at >= 0) problems.push(`${want.phase}: command #${at + 1} reference "${want.commands[at] ?? 'none'}", port "${have.commands[at] ?? 'none'}"`)
    if (!!want.refused !== !!have.refused) problems.push(`${want.phase}: reference ${want.refused ? 'refuses' : 'runs'}, port ${have.refused ? 'refuses' : 'runs'}`)
    if (want.outcome && have.outcome) {
      for (const key of ['result', 'target', 'checks', 'coverage']) {
        const expected = want.outcome[key], actual = have.outcome[key]
        if (!isDeepStrictEqual(expected, actual))
          problems.push(`${want.phase}: ${key} reference ${JSON.stringify(expected)}, port ${JSON.stringify(actual)}`)
      }
    }
    if (!isDeepStrictEqual(want.slots_after, have.slots_after)) problems.push(`${want.phase}: the camera ends in a different state`)
  }
  return problems
}

export async function runConformance(port, trace, log = console.log) {
  validate(trace)
  if (typeof port.runUSBQualification !== 'function' || typeof port.runUSBRestartCheck !== 'function')
    throw new Error('expected runUSBQualification and runUSBRestartCheck exports')
  let coreFailed = 0, optionalFailed = 0
  for (const s of trace.scenarios) {
    const problems = await compare(port, s)
    const core = s.feature === 'core'
    if (problems.length) {
      if (core) coreFailed++
      else optionalFailed++
    }
    log(`${problems.length ? (core ? 'FAIL' : 'diff') : 'ok  '}  ${s.name} [${s.feature}]`)
    for (const problem of problems) log(`        ${problem}`)
  }
  log(coreFailed ? `${coreFailed} core scenario(s) differ from the reference` : 'all core scenarios match the reference')
  if (optionalFailed) log(`${optionalFailed} optional scenario(s) differ from the reference`)
  return coreFailed ? 1 : 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [, , portPath, tracePath = reference] = process.argv
    if (!portPath) throw new Error('usage: node --experimental-strip-types filmkit-studio.mjs <path to usb-qualify.ts> [trace.json]')
    const trace = JSON.parse(readFileSync(tracePath, 'utf8'))
    process.exitCode = await runConformance(await import(pathToFileURL(portPath).href), trace)
  } catch (error) {
    console.error(error.message)
    process.exitCode = 2
  }
}
