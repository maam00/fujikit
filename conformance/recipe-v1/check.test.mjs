import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { cases, check } from './runner.mjs';

const suite = cases();
const vector = id => suite.find(v => v.id === id);
const adapter = script => [process.execPath, '-e', script];
const reply = output => adapter("require('node:fs').readFileSync(0); process.stdout.write(" + JSON.stringify(output) + ')');
const run = (...args) => spawnSync(process.execPath, [
  fileURLToPath(new URL('check.mjs', import.meta.url)), ...args,
], { encoding: 'utf8', timeout: 30000 });

test('the local site adapter checks all vectors, including camera-incompatible documents', () => {
  const result = run('--reference');
  assert.equal(result.status, 0, result.stderr);
  assert.ok(result.stdout.includes(suite.length + '/' + suite.length + ' passed'));
  assert.ok(suite.some(v => v.valid && v.compatible === false));
  assert.equal(Buffer.byteLength(vector('exact-byte-limit').raw), 1048576);
  assert.equal(Buffer.byteLength(vector('over-byte-limit').raw), 1048577);
});

test('the adapter receives raw duplicate keys and numeric tokens byte for byte', () => {
  for (const id of ['duplicate-key', 'nested-duplicate', 'double-rounding', 'exponent', 'utf8-bom']) {
    const item = vector(id);
    const exact = adapter(`
      const bytes = require('node:fs').readFileSync(0);
      if (!bytes.equals(Buffer.from(${JSON.stringify(item.raw)}))) process.exit(7);
      console.log('reject');
    `);
    assert.equal(check(item, exact), undefined, id);
  }
});

test('loss of dormant values, empty notes, list order or dial advice identifies the field', () => {
  for (const [id, change, path] of [
    ['inactive-kelvin', doc => { doc.kelvin = 0; }, '$.kelvin'],
    ['absent-and-empty-notes', doc => { delete doc[1].why; }, '$[1].why'],
    ['absent-and-empty-notes', doc => { doc[0].why = ''; }, '$[0].why'],
    ['absent-and-empty-notes', doc => doc.reverse(), '$[0].name'],
    ['day-with-dials', doc => { doc.looks[0].exposure.nd = true; }, '$.looks[0].exposure.nd'],
  ]) {
    const item = vector(id);
    const out = structuredClone(item.document);
    change(out);
    assert.equal(check(item, reply(item.kind + '\n' + JSON.stringify(out))), 'round trip changed ' + path);
  }
});

test('valid formatting changes pass, while invalid or misclassified exports fail', () => {
  const item = vector('inactive-kelvin');
  const out = JSON.stringify(Object.fromEntries(Object.entries(item.document).reverse()), null, 2);
  assert.equal(check(item, reply('recipe\r\n' + out + '\n')), undefined);
  assert.match(check(item, reply('list\n' + out)), /expected kind/);
  assert.match(check(item, reply('recipe\n' + vector('duplicate-key').raw)), /invalid export/);
  assert.match(check(item, reply('recipe\n' + vector('double-rounding').raw)), /invalid export/);
  assert.match(check(item, reply('reject')), /rejected valid/);
  assert.match(check(vector('duplicate-key'), reply('recipe\n' + out)), /expected rejection/);
  assert.match(check(vector('unknown-field'), reply('')), /expected reject/);
});

test('CLI reports failed cases and never treats a crashed adapter as a valid rejection', () => {
  const rejectAll = run('--', ...reply('reject'));
  assert.equal(rejectAll.status, 1, rejectAll.stderr);
  assert.match(rejectAll.stderr, /FAIL inactive-kelvin rejected valid input/);
  assert.equal(run().status, 2);
  const crash = run('--', ...adapter('process.exit(13)'));
  assert.equal(crash.status, 2);
  assert.match(crash.stderr, /exit 13/);
  assert.throws(() => check(vector('unknown-field'), adapter('process.exit(1)')), /exit 1/);
});
