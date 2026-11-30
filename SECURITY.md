# Security & Camera Safety Policy

## Reporting a Vulnerability or Camera-Safety Issue

If you discover:
- a bug that could corrupt camera settings, bypass `ReadOnlyPTP`, or skip `RestoreGuard`, or
- any accidental inclusion of private identifiers, serial numbers, or credentials,

please report it privately via GitHub Security Advisories on this repository before opening a public issue.

## Hardware Safety Notice

Interoperating with undocumented camera protocols carries inherent risk. FujiKit enforces read-only photo imports (`ReadOnlyPTP`), mandatory fresh backups before writes, strict readback verification, and exact-firmware write allowlists (`CameraCompatibility`), and keeps experimental modified Bluetooth writes locked behind explicit opt-in flags. Always keep an independent backup of your camera settings before running write or qualification commands.
