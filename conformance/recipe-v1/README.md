# Check a Recipe Exchange v1 port

Run this offline from the repository root with Node.js 18 or later. The
[reference adapter](site-adapter.mjs) uses the [web editor](../../site/recipes/exchange.js)
to validate and download a recipe. No packages, Swift installation or camera are needed.

```sh
node conformance/recipe-v1/check.mjs --reference
node --test conformance/recipe-v1/check.test.mjs
```

## Connect your parser and exporter

Write a small command in your language that decodes and re-encodes a whole
[Recipe Exchange document](../../docs/RECIPE-EXCHANGE.md). Point the runner at
your local executable. You can pass an interpreter and script as separate arguments.

```sh
node conformance/recipe-v1/check.mjs -- ./my-recipe-adapter
node conformance/recipe-v1/check.mjs -- node conformance/recipe-v1/site-adapter.mjs
```

Only run adapters you trust. The runner starts the supplied program once per case
without a shell. It neither downloads adapters nor provides a sandbox.

1. Read stdin to EOF. The runner sends one UTF-8 document without a wrapper or
   extra newline. Pass these bytes directly to your decoder. Parsing and rewriting
   them first can hide duplicate keys or round a number to a valid half step.
2. If the decoder rejects the document, print `reject` on stdout and exit 0.
3. On success print one line containing exactly `recipe`, `list`, `day_plan` or
   `moment_plan`. Write your exported UTF-8 JSON immediately after that newline
   and exit 0. The document can span multiple lines. Keep notes, plan context,
   inactive settings and list order intact.
4. Exit nonzero for a crash or other adapter error. Keep diagnostics off stdout.
   The runner captures stderr, sets a five-second timeout and allows an output
   buffer of 1 MiB plus 64 bytes for framing.

The runner sends every [published vector](vectors.json), using `raw` verbatim
where present. It also builds tests for seven and eight looks, the exact 1 MiB
limit and one extra byte, a UTF-8 BOM and a trailing comma. It checks the declared
kind, validates the serialized output and compares every value, ignoring object
key order and equivalent numeric spelling. A failure such as
`round trip changed $.looks[0].exposure.nd` points to the first difference.

Exit 0 means all cases passed. Exit 1 means a mismatch. Exit 2 means the command
or adapter could not run correctly. No test checks a physical body or grants
write permission. Even a vector with `compatible: false` can be a valid file.
Camera model and firmware checks are separate in [fuji recipe-check](../../docs/RECIPE-EXCHANGE.md#check-a-file-offline).
