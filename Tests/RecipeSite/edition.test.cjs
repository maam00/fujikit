'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const base = path.resolve(__dirname, '../../site');
const samples = path.resolve(__dirname, '../../Apps/Darkroom/Sample');
const read = p => fs.readFileSync(path.join(base, p));
const text = p => read(p).toString();

test('the sample edit includes only the credited archive files', () => {
  const hashes = new Map();
  for (const line of text('demo/photographs/SHA256SUMS').trim().split('\n')) {
    const [hash, file] = line.split('  ');
    assert.match(file, /^iss\d+e\d+\.jpg$/);
    const photo = read('demo/photographs/' + file);
    assert.deepEqual(photo, fs.readFileSync(path.join(samples, file)));
    assert.equal(createHash('sha256').update(photo).digest('hex'), hash);
    hashes.set(file, hash);
  }
  assert.equal(hashes.size, 8);
  assert.deepEqual(fs.readdirSync(path.join(base, 'demo/photographs')).sort(), [...hashes.keys(), 'CREDITS.txt', 'SHA256SUMS'].sort());
  assert.equal(text('demo/photographs/CREDITS.txt'), fs.readFileSync(path.join(samples, 'CREDITS.txt'), 'utf8'));
  const edit = JSON.parse(text('demo/edit.json'));
  assert.equal(edit.personalized, false);
  assert.equal(edit.route, 'local');
  assert.equal(edit.picks.length, 5);
  for (const pick of edit.picks) {
    assert.ok(hashes.has(pick.source));
    assert.equal(pick.sha256, hashes.get(pick.source));
    for (const layout of ['Carousel', 'Stories']) {
      assert.equal(read('demo/' + layout + '/' + pick.file).readUInt16BE(), 0xffd8);
    }
  }
  for (let i = 1; i <= 4; ++i) {
    assert.equal(read('demo/spreads/print-' + i + '.jpg').readUInt16BE(), 0xffd8);
  }
  assert.equal(read('demo/Magazine.pdf').subarray(0, 5).toString(), '%PDF-');
});

test('the project site stays usable on a repository subpath and loads only local assets', () => {
  for (const name of ['index.html', 'recipes/index.html']) {
    const html = text(name);
    assert.match(html, /connect-src 'none'/);
    for (const [, kind, link] of html.matchAll(/\b(href|src)="([^"]+)"/g)) {
      if (link.startsWith('#')) {
        assert.ok(html.includes('id="' + link.slice(1) + '"'));
      } else if (link.startsWith('https://')) {
        assert.equal(kind, 'href');
      } else {
        const asset = path.resolve(base, path.dirname(name), link);
        assert.ok(asset === base || asset.startsWith(base + path.sep));
        assert.ok(fs.statSync(asset).isFile() || fs.statSync(path.join(asset, 'index.html')).isFile());
      }
    }
  }
});
