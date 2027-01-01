## FujiKit 0.10.1 · Wi-Fi originals, reversible slot edits and RAW conversion

- **Photo imports.** Fast Wi-Fi browsing checks the size of a selected file before skipping it. A smaller copy in Photos no longer hides the original. A stale selection fails individually so other files can still import.
- **Custom settings.** Editing clarity through a proposal keeps the slot’s monochrome tint. Checked loads and restores verify that every planned change has an undo value before changing the first slot.
- **RAW conversion.** `fuji rawconv` handles shorter camera profiles. If a requested setting is missing from the profile, a dry run now returns a failure status and records the reason in `renders.json`.
- **USB reports.** The offline checker accepts and validates the test look digest in current qualification reports.

### Experimental X-E5 still-photo dial

Thanks to [bethings for the firmware 1.12 measurements](https://github.com/maam00/fujikit/issues/46). The backup probe now reads the X-E5 checksum at `0x120`. With `--experimental-xe5 --firmware 1.12`, you can inspect FS1–FS3 and edit a separate backup file offline. Keep the original private for recovery.

The [dial guide](https://github.com/maam00/fujikit/blob/v0.10.1/docs/SETTINGS-FILE-MAP.md#x-e5-still-photo-dial-on-firmware-112) lists supported settings. The Swift editor was tested on synthetic files. The hardware report covers one camera using a separate editor. Camera write permissions are unchanged.

Upgrade with `brew upgrade maam00/tap/fuji` or install with `brew install maam00/tap/fuji` on Apple silicon with macOS 15 or newer.

[Upgrade notes](https://github.com/maam00/fujikit/blob/v0.10.1/docs/UPGRADING.md#from-0100-to-0101) · [Camera support](https://github.com/maam00/fujikit/blob/v0.10.1/docs/COMPATIBILITY.md) · [Recovery](https://github.com/maam00/fujikit/blob/v0.10.1/docs/SAFETY.md)
