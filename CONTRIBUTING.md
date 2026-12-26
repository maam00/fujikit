# Contributing to FujiKit

Contributions are welcome — especially **camera & firmware qualification records**, protocol observations from other Fujifilm bodies, and bug fixes.

## Ways to Help

1. **Qualify your camera or firmware.** Start with [the guided test](docs/QUALIFICATION-GUIDE.md). Rehearse offline, then check the connected camera read-only. A supervised live test temporarily replaces the last slot. Only submit a reviewed, redacted hardware record. See [compatibility](docs/COMPATIBILITY.md).
2. **Improve the protocol spec:** Corrections and hardware observations for [`docs/FUJIFILM-PROTOCOL.md`](docs/FUJIFILM-PROTOCOL.md) are always welcome. Please tag every observation with its evidence level (`VERIFIED-HW <date>`, `CODE`, `CITED`, or `HYPOTHESIS`).
3. **Fix bugs & add tests:** Run `make test` before opening a PR. Every camera-safety invariant (`ReadOnlyPTP`, `RestoreGuard`, fresh-backup-before-write) must stay covered by unit tests.

## Privacy & Hardware Rules

- **Never commit real `.dat` settings backups, camera serial numbers, pairing keys, SSIDs, or personal photographs.** Use synthetic fixtures only.
- **Never commit `.unsafeFlags` in `Package.swift`.** Keep `Info.plist` embedding in `Makefile`, `Formula/fuji.rb`, and `.github/workflows/`.
- **Never enable writes for a new body/firmware** without a passing qualification record (write, readback, exact restore, and restart persistence).

### Toolkit website and reference app

The Swift library and CLI are the root package. Keep UI, personal photo preferences, and app-specific dependencies in the separate package under `Apps/Darkroom`. A CLI release can ship without a new app build.

The site source lives in `site/`. Only the `gh-pages` branch needs the generated example JPEGs and PDF under `demo/`. Keep that directory intact when copying the site source to a Pages worktree. Never publish a development checkout, private photographs, or a user's edit receipt.

Run `node --test Tests/RecipeSite/*.test.cjs` to check the browser recipe tool, verified firmware links, and gallery manifest. To preview the complete site in a clean checkout and run the additional media checks, stage the reviewed assets first.

```sh
git fetch origin gh-pages
git archive origin/gh-pages demo | tar -xf - -C site
node --test Tests/RecipeSite/*.test.cjs
```
