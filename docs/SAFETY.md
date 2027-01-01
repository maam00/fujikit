# Camera and photo safety

Choose the API by the recovery guarantee you need. If you are building a slot editor, start with the [SDK starter](../examples/SDKStarter/README.md). Its rehearsal uses a simulated camera and exercises both the write and undo paths.

## Custom slots

| Entry point | What happens before a change | What the caller keeps |
| --- | --- | --- |
| `fuji load`, `write-test`, `rename`, `restore` | Reads the available bank, checks that each target has a usable undo, and saves the current settings to a new private file. | The CLI prints the path. Keep this file through the power-cycle check. |
| `CameraLink.load(placements:protectedSlots:onBackup:onSlot:)` and `restore(_:protectedSlots:onBackup:)` | Reads the target slots and invokes the throwing backup callback. Save and verify the backup there. Throwing stops the operation before the first content write. | Your app owns the durable copy. The callback receives the **targets only**. |
| `CameraLink.load(looks:)` | Starts at C1 and captures the targets in memory. | The returned report and the link's last backup are in memory. An app crash can lose them. |
| `FujiCamera.writeSlot`, `renameSlot`, `restore`, `writeProp` | Low-level protocol operations. The app must arrange consent, compatibility checks, backup and recovery. | No automatic undo file. Raw property access also bypasses the recipe writer. |
| Browser developer preview | See the [browser guide](../browser/README.md) for session, backup and device restrictions. | The simulator is useful for integration tests. It cannot establish hardware support. |

For the native checked load and restore paths, FujiKit compares the selected target with the fresh backup again just before changing it. A stale target stops the operation.

Checked recipe loads and restores compare every planned property with the backup before changing the first slot.
For example, a slot on Auto WB can omit its hidden Kelvin temperature. If the new recipe would change
that temperature, the load stops because undo would have no value to put back. A targeted clarity edit
preserves the existing monochrome tint. Loading a whole monochrome recipe resets reported tint axes to
zero unless you supply them through `SlotExtraSettings`.

**Single-slot actor lock (`FujiCamera`):** Swift actor isolation yields across `await` suspension points, while the camera exposes only one shared edit cursor (`D18C`). `FujiCamera` enforces an internal exclusive cursor lock (`cursorBusy`) across `connect`, `writeProp`, `selectSlot`, `readSlot`, `readExistingSlots`, `writeSlot`, `renameSlot`, `restore`, and `putSettingsFile`. Any overlapping operation on the same `FujiCamera` instance fails immediately with `CameraError.invalid` instead of moving `D18C` out from under an in-flight write; slot selection confirms `D18C` immediately after moving the cursor, followed by full property readback verification. The camera has no atomic transaction across slots: if `C2` fails, `C1` may already have changed.

Read the per-slot verdicts. A refusal, a value that did not stick, and a disconnect need different recovery. Slot verification accounts for equivalent Grain Off values (1, 6 and 7). Protecting a slot rejects it as a target. For a full-bank comparison, explicitly read the bank before and after the operation as the [starter](../examples/SDKStarter/README.md) does. A readback in the current session cannot establish persistence across a restart.

After an interruption, keep the original undo file, reconnect to the same camera and firmware, and inspect its current values. Restore only the intended slots. Avoid retrying a whole batch blindly.

## Imports and RAW conversion

**Photo imports (`ReadOnlyPTP`, `FolderSource`, `ImportLibrary`):** [ReadOnlyPTP](../Sources/FujiKit/Import/ReadOnlyPTP.swift) limits PTP photo imports to reads and allowlisted gallery session controls. It blocks camera-side deletion, formatting, uploads and unknown writes. On disk, [`FolderSource`](../Sources/FujiKit/Import/FolderSource.swift), [`SourceDownload`](../Sources/FujiKit/Import/SourceDownload.swift), and `PartialFile` pin trusted directory descriptors and traverse relative paths with `openat(..., O_DIRECTORY | O_NOFOLLOW)` so neither intermediate directories nor leaf filenames follow symlinks, re-verify `flock`-held `.part` descriptors against inode identity before truncating or writing, bind resume state to transfer identity and size mode, stage into private `0700` folders (`O_CREAT | O_EXCL | O_NOFOLLOW`), and publish exclusively with `renameatx_np(..., RENAME_EXCL)` / `renamex_np(..., RENAME_EXCL)`. [`ImportLibrary`](../Sources/FujiKit/Import/ImportLibrary.swift) records streaming SHA-256 receipts (`contentSHA256`) in `manifest.json` on every committed file and checks file type, byte size, JPEG completeness, and stored SHA-256 digests before skipping duplicates or relocating by EXIF date. A dry run leaves the library and its manifest unchanged. A partial transfer is never an original.

**In-camera RAW conversion (`FujiRawConverter`):** RAW conversion is a separate, write-capable session serialized by an actor-level `busy` lock. Header-only synthetic RAF fixtures are rejected on physical transports before upload (`RAFHeader.hasPayload` checks for payload bytes beyond the header; it is not a full sensor-data integrity check), and profile headers must match the loaded RAF's base `D185` profile. Before requesting `DeleteObject` (`0x100B`), [`FujiRawConverter`](../Sources/FujiKit/RawConv/FujiRawConverter.swift) enforces a strict validate-and-persist-before-delete order:

1. Download the unique newly created object handle and validate it before calling persistence — for JPEGs, `isCompleteJPEG` requires SOI/EOI markers, positive SOF dimensions, and complete `CGImageSource` decode + thumbnail status. Unknown or incomplete payloads throw immediately with no deletion sent.
2. Run the caller's throwing `beforeCleanup` / persistence callback locally. If saving throws, `DeleteObject` is never sent and the rendered object remains on the camera. (For app exports, always supply `beforeCleanup` and throw on any save error; calling the plain in-memory overload with `beforeCleanup: nil` permits cleanup as soon as validation succeeds.)
3. Restrict cleanup strictly to full-object JPEGs (never `GetThumb` previews) in re-confirmed RAW mode (`D16E = 6`), after re-reading `GetObjectHandles` to verify the camera's object list still equals `baseline ∪ {handle}` and never passing reserved handles (`0` or `0xFFFFFFFF`).

`fuji rawconv` saves and checks each kept image via this hook before requesting cleanup and refuses to replace existing output. Use a new output directory for each run. Identical timing repeats are discarded unless you specify `--keep-repeats` (differing renders are retained). An ambiguous trigger, a timeout, or an unconfirmed deletion (`cleanupUnconfirmed`) retires the converter session (`hadUncertainOutcome`) and requires inspection before starting another job; if a post-persistence `DeleteObject` call loses its USB reply, `SharedCameraSession` retires the session while still returning the validated `RenderResult` with `cleanupUnconfirmed = true` so the saved/rendered JPEG is not discarded. Follow the power-cycle instructions if the converter reports a wedge.

## Whole-camera settings

A `.dat` restore can replace **every setting**. Keep an independent original from the same camera. A header check cannot prove that all settings, the internal checksum or the source camera are correct.

- [RestoreGuard](../Sources/FujiKit/SlotWrite/RestoreGuard.swift) limits the Bluetooth slot patch and undo paths to the selected records and the two checksum bytes. Production wireless slot writes remain disabled pending hardware validation.
- Experimental Bluetooth full restore verifies the wire transfer, decoded backup and matching header. It can change settings outside the slot records. Treat missing or malformed readback as unverified.
- `fuji settings-put` checks the file structure and connected model and requires explicit opt-in. It does not fetch another backup first. The camera can require this upload to be the first operation after a power cycle. The settings identity field can vary with firmware, so a model match alone cannot identify the body. See [the settings file map](SETTINGS-FILE-MAP.md) and [hardware observations](FUJIFILM-PROTOCOL.md).
- [ReadOnlyGATT](../Sources/FujiKit/BLE/ReadOnlyGATT.swift) allows Camera Check to pair, request a backup and start image viewing. It refuses restore, firmware update, power and shooting requests.

Backups can contain camera identifiers, personal settings and filenames. Keep them private. For an issue report, share a minimal simulated case or a redacted summary.
