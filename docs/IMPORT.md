# Photo Import (`fuji import-*`)

FujiKit imports photographs strictly read-only via [`ReadOnlyPTP`](SAFETY.md#1-photos-are-strictly-read-only-readonlyptp). It never modifies or deletes files on your camera card or overwrites existing local copies.

## Routes

### 1. Wireless Wi-Fi Import (BLE wake + PTP/IP)

Wakes the camera's access point over Bluetooth LE, joins the camera's Wi-Fi network, downloads full-size originals, and keeps Bluetooth alive for the session:

```sh
# First time: pair your Mac with the camera
# On camera: MENU → NETWORK/USB SETTING → Bluetooth/SMARTPHONE SETTING → PAIRING
fuji import-wifi --pair --last 10

# Subsequent imports (reuses saved pairing)
fuji import-wifi --last 10

# Specify destination directory
fuji import-wifi --last 10 --dest ~/Pictures/Fuji
```

- **Basic firmware (e.g. X100VI 1.10):** Open camera AP; `--last N` full-size JPEG download verified on hardware.
- **Secure firmware (1.30+):** Hidden WPA2 SSID + passphrase read over encrypted BLE is implemented in code (`FujiWifiWake` / `WifiJoin`) and ready for hardware verification.
- **Skip BLE wake:** If your Mac is already joined to the camera's Wi-Fi, pass `--ssid <NAME> [--password <PW>]`.

### 2. USB Import

Set **MENU → NETWORK/USB SETTING → CONNECTION MODE → USB CARD READER** (or PTP mode):

```sh
fuji import-usb --since 2026-10-16
fuji import-usb --all --dest ~/Pictures/Fuji
```

### 3. SD Card / Local Folder / macOS Photos

```sh
# From a mounted SD card reader
fuji import-folder /Volumes/UNTITLED/DCIM --since 2026-10-16

# From macOS Photos library (filters for Fujifilm captures)
fuji import-photos --since 2026-10-16
```

## Common Flags

- `--dest <dir>`: Output root directory
- `--since YYYY-MM-DD` / `--all` / `--last N`: Filter which photos to pull
- `--no-raw`: Skip `.RAF` files (JPEGs only)
- `--movies`: Include video files
- `--thumbs-only`: Download thumbnails only
- `--dry-run`: List what would be imported without writing files
- `--limit N`: Cap total files downloaded
