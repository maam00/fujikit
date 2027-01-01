import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const cases = JSON.parse(readFileSync(new URL('./vectors.json', import.meta.url), 'utf8'));

// The simulated transport only sees commands accepted in this phase of the session.
function session(events, send = () => {}) {
  let phase = 'offer', forwarded = 0, clientState = 0, version;
  const result = state => ({ state, clientState, forwarded });
  for (const event of events) {
    switch (phase) {
      case 'offer':
        if (event !== 'D212 DF00 3') return result('refused');
        phase = 'accept';
        continue;
      case 'accept':
      case 'fallback': {
        const expected = phase === 'accept' ? '0300' : '0500';
        const match = /^1016 DF01 (0300|0500) (2001|201C|timeout)$/.exec(event);
        if (!match || match[1] !== expected) return result('refused');
        if (match[2] === '2001') {
          clientState = phase === 'accept' ? 3 : 5;
          phase = 'read';
        } else if (match[2] === '201C' && phase === 'accept') phase = 'fallback';
        else phase = 'interrupted';
        break;
      }
      case 'read':
        if (!/^1015 DF23 [0-9a-f]{8}$/.test(event)) return result('refused');
        version = event.slice(10);
        phase = 'echo';
        break;
      case 'echo':
        if (event !== '1016 DF23 ' + version) return result('refused');
        phase = 'sizes';
        break;
      case 'sizes':
        if (event !== '1016 D227 0100') return result('refused');
        phase = 'info';
        break;
      case 'info':
        if (event !== '1008') return result('refused');
        phase = 'read-file';
        break;
      case 'read-file':
        if (event !== '101B') return result('refused');
        phase = 'copying';
        break;
      case 'copying':
        if (event === '1016 D227 0000') phase = 'complete';
        else if (event !== '101B') return result('refused');
        break;
      default:
        return result('refused');
    }
    send(event);
    forwarded++;
    if (phase === 'interrupted') return result(phase);
  }
  return result(phase === 'complete' ? phase : 'incomplete');
}

function response({ response, mode, format, listed, completed }) {
  if (response === '2009') return { state: 'invalid-handle' };
  assert.equal(response, '200F');
  if (listed && completed > 0) return { state: 'interrupted' };
  if (!listed && mode === 'gallery' && format === 'RAF') return { state: 'gallery-raf-refused' };
  return { state: 'access-denied' };
}

const success = cases.find(v => v.want.clientState === 3 && v.want.state === 'complete');
const copying = success.events.slice(0, -1);
for (const vector of cases) {
  test(vector.case, () => {
    switch (vector.kind) {
      case 'session':
        return assert.deepEqual(session(vector.events), vector.want);
      case 'response':
        return assert.deepEqual(response(vector), vector.want);
      case 'firewall': {
        const baseline = session(copying);
        assert.equal(baseline.state, 'incomplete');
        assert.ok(vector.attempts.length > 0);
        for (const attempt of vector.attempts) {
          const sent = [];
          const { state } = session([...copying, attempt], command => sent.push(command));
          assert.deepEqual(sent, copying.slice(1));
          assert.deepEqual({ state, forwarded: sent.length - baseline.forwarded }, vector.want);
        }
        break;
      }
      default:
        assert.fail('unknown vector kind');
    }
  });
}

test('only the offered version can be echoed, and 5 cannot be tried first', () => {
  assert.equal(session(success.events.with(1, '1016 DF01 0500 2001')).forwarded, 0);
  assert.equal(session(success.events.with(2, '1015 DF23 ffffffff')).forwarded, 2);
  assert.equal(session(success.events.toSpliced(3, 1)).forwarded, 2);
});
