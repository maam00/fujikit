import { fileURLToPath } from 'node:url';
import { cases, check } from './runner.mjs';

const [mode, ...args] = process.argv.slice(2);
const usage = `Usage:
  node conformance/recipe-v1/check.mjs --reference
  node conformance/recipe-v1/check.mjs -- PROGRAM [ARG ...]

Run a trusted local Recipe Exchange v1 adapter. See conformance/recipe-v1/README.md.`;
if (mode === '--help') { console.log(usage); process.exit(0); }
if (mode === '--reference' && !args.length) {
  args.push(process.execPath, fileURLToPath(new URL('site-adapter.mjs', import.meta.url)));
} else if (mode !== '--' || !args[0]) {
  console.error(usage);
  process.exit(2);
}

const suite = cases();
let failures = 0;
for (const vector of suite) {
  try {
    const problem = check(vector, args);
    if (problem) {
      console.error('FAIL', vector.id, problem);
      failures++;
    }
  } catch (error) {
    console.error('ERROR', vector.id, error.message);
    process.exit(2);
  }
}
console.log(`Recipe Exchange v1 — ${suite.length - failures}/${suite.length} passed (file interchange only).`);
if (failures) process.exitCode = 1;
