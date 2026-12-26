// Reference adapter for the same local validator and download used by the web editor.
import { readFileSync } from 'node:fs';
import exchange from '../../site/recipes/exchange.js';

const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(0));
let result;
try {
  result = exchange.validate(text);
} catch {
  process.stdout.write('reject\n');
}
if (result) {
  process.stdout.write(result.kind + '\n');
  process.stdout.write(new Uint8Array(await exchange.download(text).arrayBuffer()));
}
