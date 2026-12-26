# Develop a folder of RAFs on a Mac

`fuji develop` pairs each RAF with every selected look. A camera run uses one
USB session and uploads each pending RAF once. It changes the conversion
profile and triggers a render for each pending look. It never edits the
original RAFs or reads or writes custom slots C1–C7.

## Try it without a camera or photos

```sh
fuji develop --rehearse --out ./sample-batch --json
fuji develop --rehearse --out ./sample-batch --json
```

The first run generates a temporary synthetic RAF and uses Classic Chrome
and Acros as examples. The simulated camera returns grayscale placeholders
named `Sample__classic.REHEARSAL.jpg` and `Sample__acros.REHEARSAL.jpg`.
The second run should report both as `done`. Rehearsal demonstrates file
handling and recovery. It cannot establish rendering quality or hardware support.

## Plan a real batch offline

Run from the repository root with your own RAF folder and an output directory
reserved for this batch. A folder includes only its immediate, visible RAF files.
You can also list individual files or several folders.

```sh
fuji develop ./shoot --recipe examples/recipes/street-chrome.json --out ./prints --dry-run
```

Planning is the default. It reads and hashes files without opening a camera
or creating output. Review `render`, `done`, `conflict` and `skipped` entries.
Use repeated `--recipe` options or an ordered [Recipe Exchange v1](RECIPE-EXCHANGE.md)
list. Day and moment plans supply their looks in order. Shooting advice stays in
the input file. Use `--rehearse` with the same inputs to test the workflow locally.
The fake uses the first usable RAF’s model.

## Opt into USB rendering

Only after reviewing the plan, connect the matching camera in **USB RAW
CONV./BACKUP RESTORE** mode. Keep it powered and close other camera clients.

```sh
fuji develop ./shoot --recipe examples/recipes/street-chrome.json --out ./prints --camera
```

The camera must report USB mode 6 and its model. A different model’s RAF is
skipped. Matching the header alone cannot guarantee the body supports a given
RAF or setting. The default requests full conversion at the profile’s image
size (D183 = 1). `--preview` requests D183 = 0. Keep preview and full conversions
in separate folders. The resulting JPEG dimensions depend on the camera.
No aspect ratio override is applied.

## Resume after an interruption

- Press Ctrl-C once to stop between operations. Repeat the same command to
  resume. A timeout, ambiguous post-trigger response or unconfirmed cleanup
  stops further rendering. Check the camera and follow any power-cycle prompt.
- Before temporary camera-object cleanup, the batch decodes the JPEG, saves
  and synchronizes its record and JPEG, then reads both back. An interrupted
  save may leave a hidden partial file. A missing final JPEG remains pending.
- Keep `develop.json` alongside the JPEGs. It contains source filenames,
  recipe labels and checksums. JPEGs may carry camera metadata. Review both
  before sharing. Resume checks the RAF content, render settings, layout,
  preview and rehearsal flags, JPEG checksum and decodability.
- Existing JPEGs are never replaced. Choose a fresh directory for a conflict
  or an edited manifest. Leave the folder alone during a run. The folder lock
  coordinates batch writers, but other programs may ignore it. Use a local
  volume supporting directory locks, synchronization and exclusive renames.
  Limits are 512 MiB per RAF and 256 MiB or 180 megapixels per output JPEG.

## Integrate with an app

Add `--json` for a single `fujikit.develop-report.v1` receipt on stdout.
Read `mode` (`plan`, `rehearsal`, `camera`), `preview`, `jobs`, `notReached`
and optional `stopped`. Each job includes a relative `file`, `status` and
optional `reason`. A newly `rendered` job includes width, height and bytes.
A run can also report `done`, `skipped` or `failed`. Check the process status.
Skipped, failed, conflicting or interrupted work returns nonzero. A setup
error can return before any receipt. Diagnostics go to stderr.

In Swift, use `DevelopBatch.plan()` for inspection. For a run, give the batch
exclusive use of a fresh transport until it returns. A built-in
`FakeRawConvCamera` requires `Options(rehearsal: true)`. A real transport
requires explicit `allowCamera: true` following user approval.

```sh
swift test --jobs 3 --filter DevelopBatchTests
```

Adapted from [kostanye’s batch development work](https://github.com/kostanye/fujikit/pull/4)
and [resume and mode checks](https://github.com/kostanye/fujikit/pull/6).
