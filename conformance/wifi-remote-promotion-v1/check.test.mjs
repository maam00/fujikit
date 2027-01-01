import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const cases = JSON.parse(readFileSync(new URL('./vectors.json', import.meta.url), 'utf8'));

// Each read supplies the bytes for the next echo. No version constant can substitute.
function promotion(events) {
  let elapsedMs = 0, properties = 0;
  const commands = [];
  for (const event of events) {
    if (/^wait [0-9]+$/.test(event)) elapsedMs += Number(event.slice(5));
    else if (/^props [0-9]+$/.test(event)) {
      properties = Number(event.slice(6));
      commands.push('props');
    } else commands.push(event);
  }
  const result = state => ({ state, properties, elapsedMs });
  let next = 0;
  function take(command) {
    if (commands[next] !== command) return false;
    next++;
    return true;
  }
  function echo(property) {
    const read = commands[next];
    if (!read?.startsWith('get ' + property + ' ')) return false;
    assert.match(read, /^get [0-9A-F]{4} [0-9a-f]{8}$/);
    next++;
    return take('set' + read.slice(3));
  }

  if (!take('set DF01 1400') || !take('props')) return result('refused');
  const gallery = echo('DF28');
  if (!take('set DF00 0600') || !take('set DF01 1600')) return result('refused');
  const remote = echo('DF2A');
  const version = take('set DF24 0c000200');
  if (!take('props') || next !== commands.length) return result('refused');
  if (properties < 15) return result('limited');
  return result(gallery && remote && version ? 'ready' : 'refused');
}

function readback(events) {
  const [before, write, immediate, delay, after] = events;
  assert.match(before, /^get [0-9A-F]{4} [0-9a-f]{4}$/);
  assert.match(write, /^set [0-9A-F]{4} [0-9a-f]{4}$/);
  assert.equal(before.slice(4, 8), write.slice(4, 8));
  const requested = 'get' + write.slice(3);
  assert.notEqual(before, requested);
  assert.equal(immediate, requested);
  assert.ok(events.length === 3 || events.length === 5);
  if (delay) assert.match(delay, /^wait [0-9]+$/);
  const elapsedMs = delay ? Number(delay.slice(5)) : 0;
  if (elapsedMs < 300) return { state: 'unconfirmed', elapsedMs };
  if (after === before) return { state: 'reverted', elapsedMs };
  return { state: after === requested ? 'matched' : 'mismatch', elapsedMs };
}

for (const vector of cases) {
  test(vector.case, () => {
    const replay = { promotion, readback }[vector.kind];
    assert.deepEqual(replay(vector.events), vector.want);
  });
}

test('a large property set cannot excuse a missing, changed or misplaced echo', () => {
  const { events } = cases.find(v => v.want.state === 'ready');
  for (const property of ['DF28', 'DF2A']) {
    const i = events.findIndex(e => e.startsWith('set ' + property + ' '));
    assert.equal(promotion(events.toSpliced(i, 1)).state, 'refused');
    assert.equal(promotion(events.with(i, 'set ' + property + ' ffffffff')).state, 'refused');
    assert.equal(promotion(events.toSpliced(i - 1, 2, events[i], events[i - 1])).state, 'refused');
  }
});

test('promotion depends on the refreshed set, not the clock or DF00 alone', () => {
  const { events } = cases.find(v => v.want.state === 'ready');
  assert.equal(promotion(events.with(-1, 'props 14')).state, 'limited');
  assert.equal(promotion(events.with(-1, 'props 15')).state, 'ready');
  assert.equal(promotion(events.filter(e => !e.startsWith('wait '))).state, 'ready');
  assert.equal(promotion(events.filter(e => e !== 'set DF01 1600')).state, 'refused');
});

test('a read before the observation window closes is inconclusive', () => {
  const { events } = cases.find(v => v.want.state === 'reverted');
  assert.equal(readback(events.with(3, 'wait 299')).state, 'unconfirmed');
  assert.equal(readback(events.with(3, 'wait 300')).state, 'reverted');
});
