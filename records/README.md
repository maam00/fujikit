# Hardware records

The evidence behind the compatibility table. Each file holds outcomes only: no serial number, no slot contents, no backup.

| Folder | What is in it | What it allows |
| --- | --- | --- |
| [`verified/`](verified/) | One record per model and firmware in `CameraCompatibility.usbVerifiedFirmware`, from a supervised run on the real camera with this project's own code, by the maintainer or the camera's owner. | USB slot writes on exactly that model and firmware. |
| [`community/`](community/) | Reports from other implementations, including forks of the `fuji` CLI and ports to other platforms. | Nothing. They are listed in [`docs/COMPATIBILITY.md`](../docs/COMPATIBILITY.md) as reports. |

A test (`RecordsTests`) keeps the two in step: every verified firmware has a record here with all four checks passed, there is no record in `verified/` without a matching entry in the code, and no record in either folder carries a serial number.

## Use the USB slot catalog in an app

[Download the JSON](https://raw.githubusercontent.com/maam00/fujikit/main/records/usb-slots-v1.json) or vendor [usb-slots-v1.json](usb-slots-v1.json) at a reviewed commit. Use it for a compatibility picker or to explain why an operation is unavailable. It cannot authorize writes. Keep the SDK’s live checks and restrict your app to the cameras and firmware you support.

- Require `format` equal to `fujikit.usb-slot-evidence.v1`. Match both `model` and `firmware` exactly in `verified`. Treat firmware as a string so `"1.10"` stays distinct from `"1.1"`. A missing pair is unverified.
- `tested` is the test date. Resolve `record` relative to this directory. Each current record tests C7. It covers USB slot writing, readback, restore and restart persistence. Wireless import and RAW conversion need separate evidence.
- `slot_count` gives the number of custom slots. `tone_step` is the increment for highlights and shadows. `skipped_slot_properties` lists additional hexadecimal property IDs the SDK skips for that model. `unavailable_film_simulations` and `unavailable_white_balances` list known exclusions. An empty list gives no assurance about untested values.

### Try an exact lookup from Python

The [standard library example](../examples/usb_catalog/lookup.py) reads a local checkout. It checks the catalog entries against their hardware records and returns JSON. Run it from the repository root with Python 3.9 or newer.

```sh
python3 -B examples/usb_catalog/lookup.py X100V 3.01
python3 -B examples/usb_catalog/lookup.py "X-T30 III" 1.10
python3 -B examples/usb_catalog/lookup.py GFX100S 2.13
python3 -B examples/usb_catalog/lookup.py X100VI 1.1
```

The first two commands return `verified_record` and the model limits. The X100V, for example, accepts whole tone steps. The GFX100S returns `community_only` with a link to the fork report. The last command returns `unverified` and lists the versions with evidence, including `1.10`. Only an exact catalog match exits 0. Both other statuses exit 1. Invalid input files or a failed evidence check exit 2.

Use `--records PATH` to inspect a different reviewed copy of this directory. The example checks consistency, assumes a trusted source and never communicates with a camera. Run its offline tests with `python3 -B -m unittest discover -s examples/usb_catalog -p 'test_*.py'`.

### Regenerate the catalog

After reviewing a new hardware record and its SDK changes, regenerate and check the index from the repository root.

```sh
FUJIKIT_WRITE_SLOT_CATALOG=1 swift test --filter SlotCatalogTests
swift test --filter SlotCatalogTests
```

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
| [`community/GFX100S-2.13.json`](community/GFX100S-2.13.json) | Copied byte for byte from [the fork’s record at 143fee0](https://github.com/kostanye/fujikit/blob/143fee0b2dab3c0a21c4dcd2c7cfc8e09463f9bb/records/verified/GFX100S-2.13.json). The owner ran a modified `fuji` 0.2.6 on macOS on 2026-12-13. The [preceding change](https://github.com/kostanye/fujikit/commit/42349bf7d563c9a486955fb495dad09d152bec7f) enabled this firmware in that fork before the test, which explains `verified_before_run: true`. The C6 test passed with restart. There was no full sweep. |

A `qualified` result describes the tool that ran the test. Neither community record enters the native catalog. See the [next checks for both cameras](../docs/COMPATIBILITY.md#next-checks-for-community-reports).

## Sending one

Check [eligibility](../docs/COMPATIBILITY.md) first. For an eligible body, follow the [owner-supervised guide](../docs/QUALIFICATION-GUIDE.md) and share only the reviewed final `record.json` in an [Add Camera](https://github.com/maam00/fujikit/issues/new?template=add_camera.yml) issue. Never post the backup file: it holds your camera's serial number.
