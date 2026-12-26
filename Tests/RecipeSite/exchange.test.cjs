'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const tool = require('../../site/recipes/exchange.js');
const example = require('../../examples/recipes/classic-chrome-day.json');
const vectors = require('../../conformance/recipe-v1/vectors.json');
const schema = require('../../conformance/recipe-v1/schema.json');

function values(look = example[0]) {
  return Object.fromEntries(Object.entries(look).map(([key,value]) => [key, String(value)]));
}

test('bundled vocabulary and starter recipes match their sources', () => {
  assert.deepEqual(tool.presets, example);
  for (const [name, spec] of Object.entries(tool.rules)) assert.deepEqual(spec, schema.$defs[name]);
  assert.equal(schema.$defs.list.maxItems, 7);
});

test('browser downloads round-trip every starter as JSON', async () => {
  for (const look of example) {
    const blob = tool.download(tool.build(values(look)));
    assert.match(blob.type, /^application\/json/);
    assert.deepEqual(JSON.parse(await blob.text()), look);
  }
});

for (const vector of vectors.vectors) {
  test('format conformance · ' + vector.id, async () => {
    const text = vector.raw ?? JSON.stringify(vector.document);
    if (vector.valid) {
      assert.equal(tool.validate(text).kind, vector.kind);
      assert.equal(await tool.download(text).text(), text);
    } else {
      assert.throws(() => tool.download(text));
    }
  });
}

test('edits handle white balance and half steps without rounding', () => {
  const fields = { ...values(), white_balance: 'Kelvin', kelvin: '6000', highlight: '0.5' };
  assert.equal(JSON.parse(tool.build(fields)).kelvin, 6000);
  assert.equal(JSON.parse(tool.build({ ...fields, white_balance: 'Shade' })).kelvin, 0);
  for (const patch of [{ kelvin: '' }, { kelvin: '2200' }, { kelvin: '6001' }, { highlight: '0.25' },
    { name: ' ' }, { shadow: '1.000000000000001' }, { grain: 'Fake' }, { color: '2.5' }]) {
    assert.throws(() => tool.build({ ...fields, ...patch }));
  }
});

test('rejects oversized, malformed, unknown and ambiguous payloads', () => {
  const look = example[0];
  const source = JSON.stringify(look);
  for (const text of ['null', 'true', '{}', '[1]', source + ',', '\uFEFF' + source,
    JSON.stringify(Array(8).fill(look)), JSON.stringify({ ...look, why: '雪'.repeat(350000) }),
    source.replace('{', '{"__proto__":1,'), source.replace('{', '{"\\u006eame":"Other",'),
    source.replace('"Street Chrome"', '"\\uD800"')]) {
    assert.throws(() => tool.download(text));
  }
  const tricky = { ...look, why: 'Dawn: "Soft {0.5}" \\ 1e2 </script> — 雪' };
  assert.deepEqual(JSON.parse(tool.build(values(tricky))), tricky);
});

test('recipe page has no external scripts, remote requests or HTML injection sinks', () => {
  const read = file => fs.readFileSync(path.join(__dirname, '../../site/recipes', file), 'utf8');
  assert.match(read('index.html'), /connect-src 'none'/);
  assert.doesNotMatch(read('index.html'), /(?:src=|stylesheet" href=")https?:/);
  assert.doesNotMatch(read('builder.js') + read('exchange.js'), /innerHTML|insertAdjacentHTML|fetch\(|XMLHttpRequest|sendBeacon|localStorage/);
});
