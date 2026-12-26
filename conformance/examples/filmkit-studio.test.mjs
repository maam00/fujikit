import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { runConformance } from './filmkit-studio.mjs'

const reference = JSON.parse(readFileSync(new URL('../qualify-usb.trace.json', import.meta.url), 'utf8'))

// A scripted caller exercises the adapter against every committed Swift command.
// It supplies FilmKit-shaped results, not a second implementation of qualification.
function scriptedPort(trace, mutate) {
  let index = 0, scenario, step, selected
  async function replay(io) {
    const phase = structuredClone(scenario.phases[step++])
    if (phase.refused) throw new Error('unsupported model')
    const { result, target, checks } = phase.outcome
    const record = { result, target, checks: Object.fromEntries(Object.entries(checks).map(([k, result]) => [k, { result }])) }
    if (scenario.full) {
      const group = count => ({ passed: Array(count).fill('value'), failed: [] })
      record.coverage = {
        result: 'failed', skipped: ['Kelvin'], film_simulations: { ...group(19), failed: ['Reala Ace'] },
        white_balances: group(8), grain: group(5), color_chrome: group(3), color_chrome_fx_blue: group(3),
      }
    }
    mutate?.(scenario.name, phase, record)
    for (const command of phase.commands) {
      const [verb, key, payload] = command.split(' ')
      const id = parseInt(key, 16)
      if (verb === 'get') {
        const value = await io.readProp(id)
        if (id === 0xd18c) assert.deepEqual(value, Uint8Array.of(selected, 0))
      } else {
        const bytes = Buffer.from(payload, 'hex')
        try {
          if (await io.writeProp(id, bytes) && id === 0xd18c) selected = bytes.readUInt16LE()
        } catch (error) {
          if (scenario.name !== 'unplugged-mid-write' || error.message !== 'camera unplugged') throw error
        }
      }
    }
    return { ok: result !== 'not_qualified', record, backup: {}, backupJson: '{}' }
  }
  return {
    async runUSBQualification(io, options) {
      scenario = trace.scenarios[index++]
      step = 0
      selected = 1
      assert.equal(options.full, scenario.full)
      return replay(io)
    },
    runUSBRestartCheck: replay,
  }
}

async function check(mutate, trace = reference) {
  const messages = []
  const code = await runConformance(scriptedPort(trace, mutate), trace, message => messages.push(message))
  return { code, log: messages.join('\n') }
}

test('the simulated camera replays all twelve scenarios and reports every cursor read', async () => {
  const { code, log } = await check()
  assert.equal(code, 0, log)
  assert.equal(log.match(/^ok /gm)?.length, 12, log)
  assert.doesNotMatch(log, /FAIL|diff/)
})

test('missing D18C readback and a wrong target fail even when checks and slot bytes match', async () => {
  const { code, log } = await check((name, phase, record) => {
    if (name === 'default' && phase.phase === 'run') phase.commands.splice(1, 1)
    if (name === 'verified-firmware-recheck' && phase.phase === 'restart-check-2') record.target = 'C1'
  })
  assert.equal(code, 1)
  assert.match(log, /command #2 reference "get d18c", port "get d18d"/)
  assert.match(log, /restart-check-2: target reference "C7", port "C1"/)
  assert.match(log, /2 core scenario/)
})

test('full coverage and four-slot target differences are visible but optional', async () => {
  const { code, log } = await check((name, phase, record) => {
    if (name === 'four-slot-body') record.target = 'C7'
    if (name !== 'full-coverage') return
    if (phase.phase === 'run') record.coverage.grain.passed.pop()
    else if (phase.phase === 'restart-check-1') record.coverage.skipped = []
    else delete record.coverage
  })
  assert.equal(code, 0)
  assert.match(log, /target reference "C4", port "C7"/)
  assert.match(log, /run: coverage reference .*"passed":37/)
  assert.match(log, /restart-check-1: coverage reference .*"skipped":0/)
  assert.match(log, /restart-check-2: coverage reference .*port undefined/)
  assert.match(log, /2 optional scenario/)
})

test('an incomplete or relabeled core suite cannot pass, optional scenarios may be omitted', async () => {
  const core = { ...reference, scenarios: reference.scenarios.filter(s => s.feature === 'core') }
  assert.equal((await check(null, core)).code, 0)
  for (const change of [
    t => { t.format = 'unexpected' },
    t => { t.scenarios = [] },
    t => t.scenarios.pop(),
    t => { t.scenarios[0].feature = 'full' },
    t => t.scenarios.push(t.scenarios[0]),
    t => t.scenarios[0].phases.pop(),
    t => { delete t.scenarios[0].phases[0].outcome },
    t => { delete t.scenarios[0].phases[0].outcome.checks.write },
    t => { t.scenarios[0].phases[0].commands = [] },
  ]) {
    const trace = structuredClone(core)
    change(trace)
    await assert.rejects(check(null, trace), /trace|scenario|phase/)
  }
})

test('malformed port records and unexpected early refusals fail the core run', async () => {
  const { code, log } = await check((name, phase, record) => {
    if (name === 'default') delete record.checks
    if (name === 'monochrome-last-slot') throw new Error('early refusal')
  })
  assert.equal(code, 1)
  assert.match(log, /malformed port record/)
  assert.match(log, /reference runs, port refuses/)
  assert.match(log, /2 core scenario/)
})
