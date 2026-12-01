# Camera Compatibility & Qualification

FujiKit refuses to guess wire encodings on untested camera bodies or firmware. Read-only inspection works broadly; slot writes require an explicit, hardware-verified profile in [`CameraCompatibility.swift`](../Sources/FujiKit/CameraCompatibility.swift).

## Current Support Matrix

| Model | Firmware | USB Read & Backup | USB Slot Write (`C1`–`C7`) | BLE Backup | Wi-Fi Photo Import | BLE Modified Write |
| --- | --- | --- | --- | --- | --- | --- |
| **X100VI** | `1.10` | Verified | **Verified** | Verified (basic profile) | Verified (full-size JPEG `--last`) | Lab-only (`--lab-single-slot-trial`) |
| **X100VI** | `1.30+` | Read-only | Qualify via `fuji qualify-usb` | Secure pairing implemented (needs HW check) | Hidden-SSID WPA2 implemented (needs HW check) | Blocked |
| **Other X-Trans V / IV / GFX bodies** | Any | Read-only (`fuji info`, `fuji settings-probe`) | Community qualification needed | Untested | Untested | Blocked |

### Verified USB Value Coverage (X100VI 1.10)

- **Film simulations:** All 20 native X100VI simulations written to slots and read back clean (Provia through Reala Ace).
- **White balance:** Auto, Daylight, and Kelvin verified on hardware; remaining presets use cited PTP codes and strict readback.
- **Tones & effects:** DR100/200/400, Highlight/Shadow (including half-steps), Color, Sharpness, Clarity, Grain (with `1 → 6/7` readback equivalence), Color Chrome, Color Chrome FX Blue, and High ISO NR `-4` verified on hardware.

---

## How to Qualify New Firmware or a New Body

> `fuji qualify-usb` runs on the X100VI only today. On any other body it refuses before writing anything; send a read-only `fuji info --json` report in an Add Camera issue instead.

Qualification tests **only slot `C7`**, takes a full backup of `C1`–`C7` first, writes a harmless test look, verifies every property on readback, checks that `C1`–`C6` did not move, restores your original `C7`, and verifies restart persistence across a power cycle.

### Step 1: Prepare your camera

1. Set **MENU → NETWORK/USB SETTING → CONNECTION MODE → USB RAW CONV./BACKUP RESTORE**.
2. Set drive mode to **Single Shot** (Clarity writes can be refused in burst/bracketing modes).
3. Connect the camera to your Mac with a USB-C **data** cable.

### Step 2: Run the qualification bar

```sh
# 1. Run write, readback, protected-slot check, and restore on C7
fuji qualify-usb --qualify-unverified-firmware \
  --backup c7-backup.json \
  --out qualify-record.json

# 2. Power the camera OFF for 5 seconds, then back ON and reconnect

# 3. Verify persistence across restart
fuji qualify-usb --restart-check \
  --record qualify-record.json \
  --backup c7-backup.json \
  --qualify-unverified-firmware
```

### Step 3: Submit a Camera Profile PR / Issue

- **Never** upload raw `.dat` backup files or serial numbers (`.dat` files contain body identifiers and paired Wi-Fi credentials).
- Open an **[Add Camera](https://github.com/maam00/fujikit/issues/new?template=add_camera.yml)** issue with your `qualify-record.json` (which redacts serials) or open a PR updating `CameraCompatibility.usbVerifiedFirmware` plus a test fixture.
