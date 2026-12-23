# Hardware records

The evidence behind the compatibility table. Each file holds outcomes only: no serial number, no slot contents, no backup.

| Folder | What is in it | What it allows |
| --- | --- | --- |
| [`verified/`](verified/) | One record per model and firmware in `CameraCompatibility.usbVerifiedFirmware`, from a supervised run on the real camera with this project's own code, by the maintainer or the camera's owner. | USB slot writes on exactly that model and firmware. |
| [`community/`](community/) | Records people sent in that were not made with the `fuji` CLI, for example a port or a fork. | Nothing. They are listed in [`docs/COMPATIBILITY.md`](../docs/COMPATIBILITY.md) as reports. |

A test (`RecordsTests`) keeps the two in step: every verified firmware has a record here with all four checks passed, there is no record in `verified/` without a matching entry in the code, and no record in either folder carries a serial number.

## Records

| Record | Source |
| --- | --- |
| [`verified/X100VI-1.10.json`](verified/X100VI-1.10.json) | Maintainer's camera, 2026-12-02, `fuji qualify-usb --full` 0.2.2 with the restart check. It replaces the 2026-10-15 record, which predated `qualify-usb`. |
| [`verified/X100VI-1.31.json`](verified/X100VI-1.31.json) | The same camera after updating to 1.31, 2026-12-02, `fuji qualify-usb --full` with the restart check. |
| [`verified/X100VI-1.32.json`](verified/X100VI-1.32.json) | [Issue #32](https://github.com/maam00/fujikit/issues/32), 2026-12-20, by the camera's owner, `fuji qualify-usb --full` 0.2.6 on macOS with the restart check. Copied as posted. |
| [`verified/X-E5-1.12.json`](verified/X-E5-1.12.json) | [Issue #14](https://github.com/maam00/fujikit/issues/14), 2026-12-03, by the camera's owner, `fuji qualify-usb --full` 0.2.4 on macOS with the restart check. Copied as posted. |
| [`verified/X-T50-1.32.json`](verified/X-T50-1.32.json) | [Issue #26](https://github.com/maam00/fujikit/issues/26), 2026-12-11, by the camera's owner, `fuji qualify-usb --full` 0.2.6 on macOS with the restart check. Copied as posted. |
| [`verified/X-T30 III-1.10.json`](verified/X-T30%20III-1.10.json) | [Issue #29](https://github.com/maam00/fujikit/issues/29), 2026-12-19, by the camera's owner, `fuji qualify-usb --full` 0.2.6 on macOS with the restart check. Copied as posted. |
| [`verified/X100V-3.01.json`](verified/X100V-3.01.json) | [PR #30](https://github.com/maam00/fujikit/pull/30), 2026-12-19, by the camera's owner, `fuji qualify-usb --full` on macOS with the restart check. |
| [`verified/X-T4-2.12.json`](verified/X-T4-2.12.json) | [PR #28](https://github.com/maam00/fujikit/pull/28), 2026-12-13, by the camera's owner, `fuji qualify-usb --full` on macOS with the restart check. `verified_before_run` is true because the X-T4 entry was added to the code before this run; the record is what verifies it. |
| [`community/X-T5-4.32.json`](community/X-T5-4.32.json) | [Issue #6](https://github.com/maam00/fujikit/issues/6), 2026-12-02, by its author, with a TypeScript port of `qualify-usb` over WebUSB on Linux. Copied as posted. |

## Sending one

Run `fuji qualify-usb` as described in [`docs/COMPATIBILITY.md`](../docs/COMPATIBILITY.md) and post the record in an [Add Camera](https://github.com/maam00/fujikit/issues/new?template=add_camera.yml) issue. Never post the backup file: it holds your camera's serial number.
