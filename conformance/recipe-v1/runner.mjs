import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import exchange from '../../site/recipes/exchange.js';

const maxBytes = 1024 * 1024;
const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

export function cases() {
  const suite = JSON.parse(readFileSync(new URL('vectors.json', import.meta.url), 'utf8'));
  if (suite.version !== 1 || !suite.vectors?.length) throw Error('Expected Recipe Exchange v1 vectors.');
  // Build boundary inputs instead of committing megabytes of padding to the fixture.
  const recipe = suite.vectors.find(v => v.kind === 'recipe' && v.valid).document;
  const looks = Array.from({ length: 8 }, (_, i) => ({ ...recipe, name: '朝 ' + (i + 1) }));
  const text = JSON.stringify(looks[0]);
  const limit = text + ' '.repeat(maxBytes - Buffer.byteLength(text));
  return [
    ...suite.vectors,
    { id: 'seven-looks', document: looks.slice(0, 7), valid: true, kind: 'list' },
    { id: 'eight-looks', document: looks, valid: false },
    { id: 'exact-byte-limit', raw: limit, valid: true, kind: 'recipe' },
    { id: 'over-byte-limit', raw: limit + ' ', valid: false },
    { id: 'utf8-bom', raw: '\uFEFF' + text, valid: false },
    { id: 'trailing-comma', raw: text.slice(0, -1) + ',}', valid: false },
  ];
}

// Objects can change key order and numbers can change spelling. List order, text,
// the presence of a key and the distinction between booleans and numbers matter.
function difference(expected, actual, path = '$') {
  if (expected === actual) return;
  if (!expected || !actual || typeof expected !== 'object' || typeof actual !== 'object' ||
      Array.isArray(expected) !== Array.isArray(actual)) return path;
  for (const key of new Set([...Object.keys(expected), ...Object.keys(actual)])) {
    const child = path + (Array.isArray(expected) ? '[' + key + ']' : '.' + key);
    if (!Object.hasOwn(expected, key) || !Object.hasOwn(actual, key)) return child;
    const mismatch = difference(expected[key], actual[key], child);
    if (mismatch) return mismatch;
  }
}

export function check(vector, [program, ...args]) {
  // A raw vector can contain duplicate keys or digits JS would round away.
  const input = vector.raw ?? JSON.stringify(vector.document);
  const child = spawnSync(program, args, {
    input: Buffer.from(input), timeout: 5000, killSignal: 'SIGKILL', maxBuffer: maxBytes + 64,
  });
  if (child.error) throw Error('adapter execution failed (' + child.error.code + ')');
  if (child.status !== 0) throw Error('adapter failed (' + (child.signal ?? 'exit ' + child.status) + ')');
  const output = decoder.decode(child.stdout);
  if (/^reject(?:\r?\n)?$/.test(output)) return vector.valid ? 'rejected valid input' : undefined;
  const first = output.indexOf('\n');
  if (first < 0) return 'expected reject or a kind line followed by a JSON document';
  const kind = output.slice(0, first).replace(/\r$/, '');
  if (!vector.valid) return 'expected rejection of invalid input';
  if (kind !== vector.kind) return 'expected kind ' + vector.kind;
  const encoded = output.slice(first + 1);
  // Check the *serialized* bytes before comparing values. Duplicate output keys
  // and imprecise numbers disappear in a plain JSON.parse comparison.
  try { exchange.validate(encoded); }
  catch (error) { return 'invalid export (' + error.message + ')'; }
  const mismatch = difference(vector.document ?? JSON.parse(input), JSON.parse(encoded));
  if (mismatch) return 'round trip changed ' + mismatch;
}
