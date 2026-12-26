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
const media = require('./demo-manifest.json');
const digest = bytes => createHash('sha256').update(bytes).digest('hex');

test('demo links match the separate Pages assets and credited originals', () => {
  const expected = ['demo/edit.json', 'demo/Magazine.pdf'];
  for (const layout of ['Carousel', 'Stories']) {
    for (let i = 1; i <= 5; i++) expected.push('demo/' + layout + '/0' + i + '.jpg');
  }
  for (let i = 1; i <= 4; i++) expected.push('demo/spreads/print-' + i + '.jpg');
  for (const file of fs.readdirSync(samples).filter(file => !file.startsWith('.'))) {
    const name = 'demo/photographs/' + file;
    expected.push(name);
    assert.equal(media[name], digest(fs.readFileSync(path.join(samples, file))));
  }
  assert.deepEqual(expected.sort(), Object.keys(media).sort());
});

// The generated gallery lives on gh-pages. Run the extra byte checks when staged locally.
if (fs.existsSync(path.join(base, 'demo'))) test('the staged gallery matches all published hashes', () => {
  for (const [name, hash] of Object.entries(media)) assert.equal(digest(read(name)), hash);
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
  for (const name of ['index.html', 'darkroom.html', 'recipes/index.html']) {
    const html = text(name);
    assert.match(html, /connect-src 'none'/);
    for (const [, kind, link] of html.matchAll(/\b(href|src)="([^"]+)"/g)) {
      if (link.startsWith('#')) {
        assert.ok(html.includes('id="' + link.slice(1) + '"'));
      } else if (link.startsWith('https://')) {
        assert.equal(kind, 'href');
      } else {
        if (link.startsWith('demo/')) {
          assert.ok(Object.hasOwn(media, link));
          continue;
        }
        const asset = path.resolve(base, path.dirname(name), link);
        assert.ok(asset === base || asset.startsWith(base + path.sep));
        assert.ok(fs.statSync(asset).isFile() || fs.statSync(path.join(asset, 'index.html')).isFile());
      }
    }
  }
});

test('the toolkit links every verified USB record and only those records', () => {
  const directory = path.join(base, '../records/verified');
  const entries = fs.readdirSync(directory).filter(file => file.endsWith('.json')).sort();
  const links = [...text('index.html').matchAll(/href="https:\/\/github\.com\/maam00\/fujikit\/blob\/main\/records\/verified\/([^"]+)">([^<]+)</g)];
  assert.deepEqual(links.map(link => decodeURIComponent(link[1])).sort(), entries);
  for (const [, file, version] of links) {
    const record = JSON.parse(fs.readFileSync(path.join(directory, decodeURIComponent(file)), 'utf8'));
    assert.equal(record.result, 'qualified');
    assert.equal(record.firmware, version);
    for (const check of ['write', 'readback', 'exact_restore', 'restart_persistence']) {
      assert.equal(record.checks[check].result, 'passed');
    }
  }
});
