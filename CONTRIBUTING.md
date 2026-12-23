# Contributing to FujiKit

Contributions are welcome — especially **camera & firmware qualification records**, protocol observations from other Fujifilm bodies, and bug fixes.

## Ways to Help

1. **Qualify your camera or firmware:** Run `fuji qualify-usb --qualify-unverified-firmware` on an X100VI on firmware other than 1.10, 1.31, or 1.32, an X-T5 or another body listed as "Ready to qualify" in [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md), and submit an [Add Camera](.github/ISSUE_TEMPLATE/add_camera.yml) issue or PR. See [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md).
2. **Improve the protocol spec:** Corrections and hardware observations for [`docs/FUJIFILM-PROTOCOL.md`](docs/FUJIFILM-PROTOCOL.md) are always welcome. Please tag every observation with its evidence level (`VERIFIED-HW <date>`, `CODE`, `CITED`, or `HYPOTHESIS`).
3. **Fix bugs & add tests:** Run `make test` before opening a PR. Every camera-safety invariant (`ReadOnlyPTP`, `RestoreGuard`, fresh-backup-before-write) must stay covered by unit tests.

## Privacy & Hardware Rules

- **Never commit real `.dat` settings backups, camera serial numbers, pairing keys, SSIDs, or personal photographs.** Use synthetic fixtures only.
- **Never commit `.unsafeFlags` in `Package.swift`.** Keep `Info.plist` embedding in `Makefile`, `Formula/fuji.rb`, and `.github/workflows/`.
- **Never enable writes for a new body/firmware** without a passing qualification record (write, readback, exact restore, and restart persistence).
