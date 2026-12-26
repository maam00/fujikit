# Camera Compatibility & Qualification

FujiKit refuses to guess wire encodings on untested camera bodies or firmware. Read-only inspection works broadly; slot writes require an explicit, hardware-verified profile in [`CameraCompatibility.swift`](../Sources/FujiKit/CameraCompatibility.swift).

## Current Support Matrix

Building a compatibility picker? The [USB slot catalog](../records/README.md#use-the-usb-slot-catalog-in-an-app) pairs exact firmware strings with the underlying test records and known model limitations.

| Model | Firmware | USB Read & Backup | USB Slot Write (`C1`–`C7`) | BLE Backup | Wi-Fi Photo Import | BLE Modified Write |
| --- | --- | --- | --- | --- | --- | --- |
| **X100VI** | `1.10` | Verified | **Verified** | Verified (basic profile) | Verified (full-size JPEG `--last`) | Lab-only (`--lab-single-slot-trial`) |
| **X100VI** | `1.31` | Verified | **Verified** (2026-12-02) | Secure pairing implemented (needs HW check) | Hidden-SSID WPA2 implemented (needs HW check) | Blocked |
| **X100VI** | `1.32` | Verified | **Verified** (2026-12-20, owner's camera, [#32](https://github.com/maam00/fujikit/issues/32)) | Secure pairing implemented (needs HW check) | Hidden-SSID WPA2 implemented (needs HW check) | Blocked |
| **X100VI** | `1.30`, `1.33` and later | Read-only | Qualify via `fuji qualify-usb` | Secure pairing implemented (needs HW check) | Hidden-SSID WPA2 implemented (needs HW check) | Blocked |
| **X-E5** | `1.12` | Verified | **Verified** (2026-12-03, owner's camera, [#14](https://github.com/maam00/fujikit/issues/14)) | Untested | **Verified** (secure BLE wake + hidden-SSID WPA2 + full-size JPEG `--last`, [#21](https://github.com/maam00/fujikit/issues/21)) | Blocked |
| **X-E5** | Other firmware | Read-only | Qualify via `fuji qualify-usb` | Untested | Untested | Blocked |
| **X-T50** | `1.32` | Verified | **Verified** (2026-12-11, owner's camera, [#26](https://github.com/maam00/fujikit/issues/26)) | Untested | Untested | Blocked |
| **X-T50** | Other firmware | Read-only | Qualify via `fuji qualify-usb` | Untested | Untested | Blocked |
| **X-T30 III** | `1.10` | Verified | **Verified** (2026-12-19, owner's camera, [#29](https://github.com/maam00/fujikit/issues/29)) | Untested | Untested | Blocked |
| **X-T30 III** | Other firmware | Read-only | Qualify via `fuji qualify-usb` | Untested | Untested | Blocked |
| **X-T5** | `4.32` | Read-only | [Community C7 pass, native retest needed](#next-checks-for-community-reports) | Untested | Untested | Blocked |
| **GFX100S** | `2.13` | Read-only identification | [Community C6 pass, native qualification blocked](#next-checks-for-community-reports) | Untested | Untested | Blocked |
| **X-H2, X-H2S, X-S20, X-M5, GFX100 II, GFX100S II, GFX100RF** | Any | Read-only | Qualify via `fuji qualify-usb` | Untested | Untested | Blocked |
| **X100V** | `3.01` | Verified | **Verified** (2026-12-19, owner's camera, [#30](https://github.com/maam00/fujikit/pull/30)) | Untested | Untested | Blocked |
| **X100V** | Other firmware | Read-only | Qualify via `fuji qualify-usb` | Untested | Untested | Blocked |
| **X-T4** | `2.12` | Verified | **Verified** (2026-12-13, owner's camera, [#28](https://github.com/maam00/fujikit/pull/28); Smooth Skin skipped, no Reala Ace / Nostalgic Neg) | Untested | Untested | Blocked |
| **X-T4** | Other firmware | Read-only | Qualify via `fuji qualify-usb` | Untested | Untested | Blocked |
| **Other older bodies (X-Trans IV and earlier)** | Any | Read-only (`fuji info`, `fuji settings-probe`) | Blocked | Untested | Untested | Blocked |

### Verified USB Value Coverage (X100VI 1.10)

- **Film simulations:** All 20 native X100VI simulations written to slots and read back clean (Provia through Reala Ace).
- **White balance:** Auto, Daylight, and Kelvin verified on hardware; remaining presets use cited PTP codes and strict readback.
- **Hardware session 2026-12-02 (`fuji` 0.2.2 and the fixes after it):** `qualify-usb --full` with the restart check passed; all 20 film simulations, all 9 white balances including Kelvin, 5 grain and 6 chrome values were written into `C7` and read back. A slot with D-Range Priority on Weak was restored exactly. Restore now also puts back two values a slot keeps out of sight: the black-and-white tint (`D193`/`D194`) of a slot on a colour simulation, and the Kelvin number (`D19C`) of a slot on another white balance. The camera refuses both directly, so restore selects Acros, or the Kelvin white balance, for that one write and returns to the saved setting.
- **Firmware 1.31 (2026-12-02, same camera after the update):** the seven slots read back identical to the backup taken on 1.10. `qualify-usb --full` with the restart check passed with the same 40 values, and restore needed the same Acros and Kelvin steps for the two hidden values.
- **Firmware 1.32 (2026-12-20, owner's camera, [#32](https://github.com/maam00/fujikit/issues/32)):** `qualify-usb --full` (`fuji` 0.2.6 on macOS 15.6.1) with the restart check passed cleanly: all 40 values (20 film simulations, 9 white balances including Kelvin 5600, 5 grain, 6 chrome) written and read back, and all seven slots matched the backup byte for byte after restore.
- **A slot with no name (2026-12-02, [#14](https://github.com/maam00/fujikit/issues/14)):** the camera reports an unnamed slot's name as one null character (`01 00 00`), not as text. Up to 0.2.3 FujiKit read that as a different name after a restore, so `qualify-usb` and `fuji restore` reported a failure on a slot they had put back exactly. First reported from an X-E5 on firmware 1.12, reproduced on this X100VI on 1.31, fixed in 0.2.4. Records now also carry the `fuji` version that made them.
- **Grain Off restore equivalence (`0xD195`, [#31](https://github.com/maam00/fujikit/issues/31)):** a slot backed up with Grain Off stored as `6` (Off-Small) or `7` (Off-Large) can read back as the other Off code after a grain-size change (for example `testLook` writing `Weak Small`) and restore sending `1` (Off). Up to 0.2.6 `restore()` and `qualify-usb` compared raw bytes on `0xD195` unless the backup byte itself was `1`; fixed in 0.2.7 so `1`, `6`, and `7` all count as Grain Off on restore and comparison.
- **Tones & effects:** DR100/200/400, Highlight/Shadow (including half-steps), Color, Sharpness, Clarity, Grain (with `1 → 6/7` readback equivalence), Color Chrome, Color Chrome FX Blue, and High ISO NR `-4` verified on hardware.

### Verified USB Value Coverage (X-E5 1.12)

The first body verified by someone other than the maintainer, on their own camera ([#14](https://github.com/maam00/fujikit/issues/14), 2026-12-03, `fuji` 0.2.4 on macOS 27.2). `qualify-usb --full` with the restart check passed: the test look went into `C7`, read back, survived a power cycle, and all seven slots matched the backup byte for byte after restore. All 20 film simulations, all 9 white balances including Kelvin 5600, 5 grain and 6 chrome values were written into `C7` and read back. Their `C7` had no name, which is what found the 0.2.3 restore bug above.

Wi-Fi photo import was also verified on an X-E5 on 1.12 ([#21](https://github.com/maam00/fujikit/issues/21), 2026-12-06): secure BLE wake, hidden-SSID 20-character WPA2 join, and full-size JPEG download via `GetObjectInfo` fallback (`--last 10`, fixed in [#22](https://github.com/maam00/fujikit/pull/22)). Fujifilm's Wi-Fi gallery mode serves JPEGs only; `fuji import-usb` is used for `.RAF` files (also confirmed working on X-E5 1.12 in [#21](https://github.com/maam00/fujikit/issues/21)).

Not covered on the X-E5: any other firmware, and BLE settings backup/restore.

### Verified USB Value Coverage (X-T50 1.32)

Verified on the owner's camera ([#26](https://github.com/maam00/fujikit/issues/26), 2026-12-11, `fuji` 0.2.6 on macOS 26.6.2). `qualify-usb --full` with the restart check passed: all 40 values (20 film simulations, 9 white balances including Kelvin 5600, 5 grain, 6 chrome) written into `C7` and read back, kept through a power cycle, and all seven slots matched the backup byte for byte after restore.

- **Never-saved factory slot (`D18F` image quality):** On an untouched factory slot, the first save stamps the camera's live image quality into `D18F` (e.g., `2` → `4` RAW+FINE). Because FujiKit intentionally never writes `D18F`, `qualify-usb` reports an `exact_restore` mismatch on a never-saved `C7` if live image quality differs from the factory slot code. Saving/initializing `C7` once (or matching live image quality to `C7`) resolves it cleanly.

Not covered on the X-T50: other firmware, BLE backup/restore, and Wi-Fi import.

### Verified USB Value Coverage (X-T30 III 1.10)

Verified on the owner's camera ([#29](https://github.com/maam00/fujikit/issues/29), 2026-12-19, `fuji` 0.2.6 on macOS 26.7.3). Advertises all 26 slot-block properties (`D18C`–`D1A5`) and all 23 live look properties. `qualify-usb --full` with the restart check passed cleanly on an initialized `C7`: all 40 values written and read back, kept through a power cycle, and all seven slots matched the backup byte for byte after restore.

- Independently confirmed the same never-saved factory slot `D18F` initialization behavior as the X-T50 ([#26](https://github.com/maam00/fujikit/issues/26)) by diffing local `.dat` backups before/after first write (7-byte initialized-slot flag array at `0x00BC0..0x00BC6`, 70,524-byte file, 16-bit additive checksum at `0x00120`, slot records at `0xF77C` with names at `+0x23C`).

Not covered on the X-T30 III: other firmware, BLE backup/restore, and Wi-Fi import.

### Verified USB Value Coverage (X100V 3.01)

`qualify-usb --full` with the restart check passed on 2026-12-19 on the owner's camera: 36 values written into `C7` and read back, the test look kept through a power cycle, and all seven slots matched the backup byte for byte after restore. The slot block takes the X100VI encoding, with these differences:

- **Smooth Skin (`D198`)** reads but refuses a write (`0x201C`). FujiKit leaves it as it is.
- **Highlight and Shadow** take whole steps only (`-0.5` and `+1.5` were refused). A recipe with a half step is refused before anything is written, and the test look uses Highlight `-1`.
- **Refused film simulation and white balance:** Eterna Bleach Bypass and Auto Ambience. Nostalgic Neg and Reala Ace are not on this body and were never sent. Recipes using any of these are refused.
- `D18E`, `D18F`, `D1A3` and `D1A4` answer `0x200A` (FujiKit never writes them).

Not covered: other firmware, live (C0) looks, Bluetooth, and Wi-Fi import.

### Verified USB Value Coverage (X-T4 2.12)

The first X-Processor 4 body. Its GetDeviceInfo leaves out the slot block (D18C–D1A5), but the camera answers for it,
so FujiKit treats a readable slot cursor as slot editing. Reads, writes and restores use the X100VI slot encoding.
`qualify-usb --full` with the restart check passed on the owner's camera (2026-12-13): the test look went into `C7`,
read back, survived a power cycle, and all seven slots matched the backup byte for byte after restore. Coverage: 18
film simulations (the body has no Reala Ace or Nostalgic Neg, so those are refused before anything is written), every
white balance including Kelvin, grain and chrome values, 38 in all. The camera refuses image size, image quality,
lens modulation optimiser and colour space (FujiKit never writes those), and Smooth Skin (D198), which the X-T4
doesn't have, so the writer skips it on this body (`CameraCompatibility.unwritableSlotProps`). Live (C0) looks
stay X100VI-only.

### Community reports (not verified by FujiKit)

| Model | Firmware | Report | What it covers | What it doesn't |
| --- | --- | --- | --- | --- |
| **X-T5** | `4.32` | [FilmKit record](../records/community/X-T5-4.32.json) from [#6](https://github.com/maam00/fujikit/issues/6), 2026-12-02 | A TypeScript port over WebUSB on Linux reported write, readback, restore and restart persistence on C7. | Native macOS qualification and the full value sweep. The historical comparison covered nine simulated scenarios. The [current suite](../conformance/) has twelve and checks slot cursor readback. |
| **GFX100S** | `2.13` | [Fork record](../records/community/GFX100S-2.13.json), [source and notes](https://github.com/kostanye/fujikit/commit/143fee0b2dab3c0a21c4dcd2c7cfc8e09463f9bb), 2026-12-13 | A modified macOS CLI reported a C6 test look, readback and persistence across restart. All six slots matched the backup after restoration. | This project's native gate, a full sweep, other firmware or the GFX100S II. The fork enabled writes before testing. |

### Next checks for community reports

**X-T5 4.32.** A native 0.2.6 run exposed a Grain Off restore comparison issue in [#31](https://github.com/maam00/fujikit/issues/31). Version 0.2.7 fixed the comparison. A fresh owner-supervised run is still needed. On a Mac with the latest CLI, follow the [qualification guide](QUALIFICATION-GUIDE.md#x-t5-on-firmware-432). Rehearse offline, check that the attached camera reports `read_only`, and proceed only if you can spare C7. Review the final `record.json` for all four checks and any failed or skipped sweep values before sharing it on #31.

**GFX100S 2.13.** Native qualification is blocked, even with the opt-in flag. For now connect only this camera in USB RAW CONV./BACKUP RESTORE mode, run `fuji info --json` and stop. In an [Add Camera issue](https://github.com/maam00/fujikit/issues/new?template=add_camera.yml), report only the reviewed model, firmware, `slot_editing`, `slot_block_advertised` and `usb_write_status`. Omit `serial_suffix`. The [fork notes](https://github.com/kostanye/fujikit/blob/143fee0b2dab3c0a21c4dcd2c7cfc8e09463f9bb/docs/COMPATIBILITY.md#verified-usb-value-coverage-gfx100s-213) describe an unadvertised but readable D18C cursor and DeviceBusy after connection.

Before inviting a native GFX100S write test, maintainers need to check six-slot discovery, refusal of C7, cursor readback and DeviceBusy handling against a simulation. A reviewed qualification path would then need a supervised C6 run, proof that C1–C5 stayed unchanged, full value coverage results, restart persistence and restoration of all six slots. Keep ordinary writes disabled pending review.

---

## How to Qualify New Firmware or a New Body

Use the [guided workflow](QUALIFICATION-GUIDE.md) for a supervised test on an eligible body. The commands below are the manual alternative. Choose one workflow per session. An unsupported model must stop at read-only identification. A passing record does not enable writes by itself.

Both workflows temporarily replace the last custom slot, usually C7. An interruption can leave the test look on the camera. Use a charged battery and a slot you can spare. Qualification backs up all detected slots before changing the last one. A missing slot on a body with a known count stops the test.

### Step 1. Prepare your camera

1. Set **MENU → NETWORK/USB SETTING → CONNECTION MODE → USB RAW CONV./BACKUP RESTORE**.
2. Set drive mode to **Single Shot** (Clarity writes can be refused in burst/bracketing modes).
3. If your last custom slot (`C7`) has never been saved in the camera menu, save it once (or match the camera's live image quality to `C7`): on some bodies (confirmed on X-T50 [#26](https://github.com/maam00/fujikit/issues/26) and X-T30 III [#29](https://github.com/maam00/fujikit/issues/29)), the first write to a never-saved slot initializes `D18F` (Image Quality) from live shooting state, which FujiKit intentionally never writes back.
4. Connect the camera to your Mac with a USB-C **data** cable.

### Step 2. Run the manual checks

Work in a fresh private directory. Keep the same backup for all three commands. Stop on any error or unexpected result and review the camera and private backup before attempting recovery.

First run the test and restore. Expect `passed_current_session`. The optional `--full` sweep tests additional values.

```sh
fuji qualify-usb --qualify-unverified-firmware --full --backup backup.json --out initial.json
```

Before switching off, arm the restart test. Expect `restart_pending`. The last slot now contains the test look.

```sh
fuji qualify-usb --restart-check --qualify-unverified-firmware --record initial.json --backup backup.json --out pending.json
```

**Now switch the camera off and on.** Reconnect the same body in the same USB mode. Leave all settings unchanged. Use the pending record to check persistence, restore the original slot and verify all slots again.

```sh
fuji qualify-usb --restart-check --qualify-unverified-firmware --record pending.json --backup backup.json --out record.json
```

### Step 3. Review and share the final record

Expect `qualified` and all four checks passed. Review the coverage section separately for skipped or failed values. Share only a reviewed final `record.json` in an [Add Camera issue](https://github.com/maam00/fujikit/issues/new?template=add_camera.yml). Keep all backups, logs, intermediate records, serial numbers and raw `.dat` files private.

For a port or fork, include the exact tool revision and host. Maintainers review these as [community reports](../records/README.md).

`--full` covers Kelvin white balance when the camera reports the test slot's Kelvin number, as the X100VI does under every white balance, so the number can be put back afterwards. On a body that doesn't report it, Kelvin is covered only when the slot is already on a Kelvin white balance, and the record says when it was skipped.

---

## Not on a Mac?

FujiKit's `fuji` CLI runs on macOS only. Linux, Windows and ChromeOS owners can explore a community project.

- **[FilmKit Studio (stefanovazzocell's fork of FilmKit)](https://github.com/stefanovazzocell/filmkit)** runs in Chrome over WebUSB and includes a port of `qualify-usb`. Commit `25005b7` matched the core scenarios in an earlier trace. The [current trace](../conformance/) additionally requires a slot cursor read after selection. Review the port’s model checks separately before using hardware.
- A record made with it is welcome in an Add Camera issue. It is listed under "Community reports". It does not make a firmware verified here, because it did not exercise FujiKit's own code or the macOS connection FujiKit uses.

Writing your own port? [`conformance/`](../conformance/) has every command FujiKit sends, a description of the simulated camera, and a runner you can adapt.
