# FujiKit

**A zero-dependency Swift 6 SDK, macOS CLI, and hardware-verified wire protocol specification for Fujifilm cameras.** Back up and write custom film simulation slots (`C1`–`C7`) over USB, transfer photos over USB or camera Wi-Fi, or drive a connected camera’s own X-Processor for in-camera RAW conversion.

[Swift 6 SDK](#use-fujikit-in-your-swift-ios--macos-app) · [macOS CLI](#quickstart-macos-cli) · [Wire protocol](docs/FUJIFILM-PROTOCOL.md) · [Compatibility](#camera-compatibility--adding-your-body) · [Safety](docs/SAFETY.md) · [Upgrading](docs/UPGRADING.md)

> FujiKit is independent and has no affiliation with FUJIFILM Corporation.

## Start here

| Destination | What you get | Start |
| --- | --- | --- |
| **1. Swift 6 SDK (`FujiKit`)** | Zero-dependency Swift package for macOS 15+ and iOS 18+ (`ImageCaptureCore`, `CoreBluetooth`, `Network`, `Foundation`). USB custom slots, photo import, in-camera RAW conversion, BLE wake/backup, and `.dat` inspection. **Note:** macOS USB hardware verification in [`records/verified/`](records/verified/) does **not** automatically verify iOS hardware (see [platform scope](docs/COMPATIBILITY.md#platform--transport-verification-scope)). | [Add `FujiKit`](#use-fujikit-in-your-swift-ios--macos-app) · [Swift starter](examples/SDKStarter) · [Shared USB session](docs/SHARED-SESSION.md) · [Upgrade to `v0.11.0`](docs/UPGRADING.md#from-0101-to-0110) |
| **2. macOS CLI (`fuji`)** | Apple Silicon binary via `brew install maam00/tap/fuji` (no Xcode required). Qualify firmware (`qualify-usb`), inspect/diff/backup/load slots (`backup`, `load`, `set`, `restore`), import photos (`import-usb`, `import-wifi`), develop RAFs (`rawconv`, `develop`), and connect agents via built-in stdio MCP (`fuji mcp`). | [Install & quickstart](#quickstart-macos-cli) · [Qualification guide](docs/QUALIFICATION-GUIDE.md) · [MCP & agent skill](#use-with-claude-code-codex-cursor-or-claude-desktop) |
| **3. Protocol spec & conformance vectors** | Evidence-tagged wire specification for USB PTP, BLE, `FUJIFILMX-BACKUP`, and Wi-Fi PTP/IP, backed by verified hardware records and language-neutral conformance suites for Rust, TypeScript, Python, and other clients. | [`docs/FUJIFILM-PROTOCOL.md`](docs/FUJIFILM-PROTOCOL.md) · [`records/verified/`](records/verified/) · [`conformance/safety-contract.v1.json`](conformance/safety-contract.v1.json) · [`conformance/`](conformance/) |

### Changes in 0.11.0

Reuse thumbnails from the current gallery and [retry only the photos that failed](docs/IMPORT-RETRIES.md) without listing the card again. When editing a RAW file, [schedule camera renders](docs/RENDER-QUEUE.md) so the newest preview replaces older waiting previews while full exports stay in order.

Both features are opt-in Swift APIs inspired by [Koma](https://github.com/danielzmeow/Koma) and [Cassini](https://github.com/charlesbeaumont/cassini). [Upgrade notes](docs/UPGRADING.md#from-0101-to-0110) · [Release details](RELEASE.md)

### Changes in 0.10.1

Fast Wi-Fi imports now distinguish a smaller Photos copy from an original. Targeted slot edits preserve monochrome tint. Checked loads and restores stop before changing the first slot if any planned write lacks an undo value. This patch also fixes short RAW profiles and USB qualification report checks.

[Experimental X-E5 dial editing](docs/SETTINGS-FILE-MAP.md#x-e5-still-photo-dial-on-firmware-112) works offline on firmware 1.12 backups with explicit opt-in. [Upgrade notes](docs/UPGRADING.md#from-0100-to-0101) · [Release details](https://github.com/maam00/fujikit/releases/tag/v0.10.1)

### Changes in 0.10.0

Fixes iOS sandbox photo imports through search-only ancestors (#44, #45), hardens Apple USB discovery (`VID == 0` fallback, off-`@MainActor` iOS auth) and `SharedCameraSession` (`identifyMode()`, single-browser `withCardReader()`, non-destructive preflight), adds full-fidelity slot editing (`SlotExtraSettings`, `semanticallyEqual`, `SlotDiagnostic`), multi-camera BLE hub & experimental shutter, Wi-Fi `probeLiveness()`/`fastBrowse`/`CardCatalogFingerprint`, HEIF/MP4 container probes, a 22-model `CameraCapabilities` JSON registry, and offline Wi-Fi Remote & `PC AUTO SAVE` conformance suites. [Upgrade notes](docs/UPGRADING.md#from-092-to-0100) · [Release details](https://github.com/maam00/fujikit/releases/tag/v0.10.0)

### What’s new in `v0.9.1`

`v0.9.1` preserves all `v0.9.0` public declarations and labeled call sites (if your code stores an unlabeled reference like `let opener = transport.open`, disambiguate it as `transport.open(timeout:)` due to the additive `catalogTimeout:` overload). It adds lifecycle hooks to `ImageCaptureTransport` (`onChange`, `arrival`, `open(timeout:catalogTimeout:)`, safe mode-switch replacement, FIFO delegate ordering, and immediate task cancellation) and ships core safety fixes across imports, slot writes, and in-camera RAW conversion. See [UPGRADING.md](docs/UPGRADING.md#from-090-to-091) and [SAFETY.md](docs/SAFETY.md).

## Built with FujiKit

[**Koma**](https://github.com/danielzmeow/Koma) uses the Swift SDK to transfer photos and manage custom slots. [**Cassini**](https://github.com/charlesbeaumont/cassini) develops X100VI RAW files on the camera from a Mac. [**Fujui**](https://github.com/gkarolyi/fujui) builds its SwiftUI editor against a simulated camera.

Beyond Swift, a [**FilmKit Studio fork**](https://github.com/stefanovazzocell/filmkit) ported USB qualification to WebUSB, [**OpenFugaku**](https://github.com/openfugaku/openfugaku-tools) implements the recipe format in Rust, and [**Darkgrade**](https://github.com/darkgrade/darkgrade) adapted the wireless connection sequence in TypeScript.

[Explore the projects and their source code](docs/ECOSYSTEM.md) · [Upgrade an existing app](docs/UPGRADING.md) · [Report an integration problem](https://github.com/maam00/fujikit/issues/new?template=integration.yml)

### Core capabilities

- **Zero third-party dependencies:** pure Swift 6 (`ImageCaptureCore`, `CoreBluetooth`, `Network`, `Foundation`), zero `.unsafeFlags`, ready for Xcode or SwiftPM by version tag
- **Hardware-verified macOS USB profiles:** exact model + firmware allowlist backed by reproducible test records in [`records/verified/`](records/verified/) and [`records/usb-slots-v1.json`](records/usb-slots-v1.json)
- **Defense-in-depth camera & file safety:** `ReadOnlyPTP` import allowlist, atomic `O_NOFOLLOW | O_EXCL` staging + SHA-256 receipts, `FujiCamera` single-slot actor cursor lock, fresh undo backups for CLI slot changes, persist-and-validate before `DeleteObject` in `FujiRawConverter`, and byte-diffed `RestoreGuard` checks for BLE slot patches
- **Agent-native out of the box:** built-in stdio MCP server (`fuji mcp`, plus `--proposal-only` with digest-bound `apply-proposal`), `--json` output, and an installable [`SKILL.md`](skills/fujikit/SKILL.md)
- **Canonical wire spec & conformance fixtures:** [`docs/FUJIFILM-PROTOCOL.md`](docs/FUJIFILM-PROTOCOL.md) with strict evidence labels (`VERIFIED-HW`, `CODE`, `CITED`, `HYPOTHESIS`), [`conformance/qualify-usb.trace.json`](conformance/qualify-usb.trace.json), and [`conformance/safety-contract.v1.json`](conformance/safety-contract.v1.json)

---

## Use `FujiKit` in Your Swift (iOS & macOS) App

Already using FujiKit? [Review the upgrade notes and test fixtures](docs/UPGRADING.md).

Add `FujiKit` via Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/maam00/fujikit.git", from: "0.11.0")
]
```

> **macOS vs. iOS hardware note:** `FujiKit` builds for both macOS 15+ and iOS 18+, and `ImageCaptureTransport` supports both platforms. However, every record in [`records/verified/`](records/verified/) was captured on **macOS** via `fuji qualify-usb`. macOS USB verification does **not** automatically verify iOS hardware: iOS `ImageCaptureCore` has separate control authorization, app-lifecycle teardown, and stricter filtering of unadvertised PTP opcodes/properties. See [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md#platform--transport-verification-scope).

Start with a simulated camera. This example loads one recipe into the mock `C1` slot and reports the readback result:

```swift
import FujiKit

let link = MockCameraLink()
let recipes: [Recipe] = [
    Recipe(
        name: "Street Chrome",
        filmSim: .classicChrome,
        grain: .weakSmall,
        colorChrome: .weak,
        colorChromeFxBlue: .off,
        whiteBalance: .daylight,
        kelvin: 0,
        wbShiftR: 2,
        wbShiftB: -3,
        dynamicRange: .dr200,
        highlight: -0.5,
        shadow: 1.0,
        color: 1,
        sharpness: -1,
        noiseReduction: -4,
        clarity: 0
    )
]

let report = try await link.load(looks: recipes) { slot in
    print("C\(slot.slot): \(slot.verdict)")
}
await link.disconnect()
```

For real hardware, `CameraLink.usb()` uses `ImageCaptureTransport` (`ImageCaptureCore`). In `v0.9.1`, `ImageCaptureTransport` exposes additive lifecycle hooks (`onChange`, `arrival`, `open(timeout:catalogTimeout:)`, safe mode-switch replacement, and immediate task cancellation). The `load(looks:)` convenience method starts at `C1` and does not save an undo file to disk. For explicit targets and a restorable backup, use [`load(placements:protectedSlots:onBackup:onSlot:)`](Sources/FujiKit/CameraLink.swift) and save the backup in `onBackup`. Throw if saving fails so the write stops before changing any slots.

### Swift Starters & Guides

| Workflow | Start here |
| --- | --- |
| Change and restore a simulated slot | [`examples/SDKStarter`](examples/SDKStarter) |
| Share USB across slot editing, RAW conversion, and card-reader import | [`docs/SHARED-SESSION.md`](docs/SHARED-SESSION.md) |
| Prioritize the newest RAW preview while keeping full exports in order | [Render queue](docs/RENDER-QUEUE.md) |
| Reuse gallery thumbnails and retry failed downloads | [Selected imports](docs/IMPORT-RETRIES.md) |
| Develop a folder of RAFs in Swift or the CLI | [`docs/BATCH-RAW.md`](docs/BATCH-RAW.md) · [`FujiRawConverter.swift`](Sources/FujiKit/RawConv/FujiRawConverter.swift) |
| Recover a dropped Wi-Fi import without duplicates | [`examples/WirelessStarter`](examples/WirelessStarter) |
| Rehearse tethering recovery & inspect USB capabilities | [`examples/TetherStarter`](examples/TetherStarter) · [`docs/TETHER.md`](docs/TETHER.md) · [`TetherProbe.swift`](Sources/FujiKit/Tether/TetherProbe.swift) |

### Core Modules

| Module | What it provides |
| --- | --- |
| **USB PTP** | `FujiCamera` (single-slot actor lock), `CameraLink`, `ImageCaptureTransport` (`onChange`, `arrival`, `open(timeout:catalogTimeout:)`), `SharedCameraSession`, `SlotEncoder`, `LiveControl`, `SlotDiff` |
| **MCP Server** | `MCPServer` (pure Swift 6 JSON-RPC 2.0 stdio server, injectable `MCPToolExecutor`) |
| **Bluetooth LE** | `FujiBluetoothLink`, `FujiBLEFlows`, basic & 1.30+ secure pairing, settings backup & Wi-Fi wake |
| **Settings File (`.dat`)** | `FujiSettingsFile`, `SettingsLookPatch`, `RestoreGuard`: parse, probe, and narrow-patch `FUJIFILMX-BACKUP` files with incremental checksum updates |
| **Wi-Fi & USB Import** | `PhotoImporter`, `ImportLibrary` (SHA-256 receipts), `FolderSource` (`O_NOFOLLOW \| O_EXCL`), `FujiPTPIPTransport`, `FujiWifiWake`, `ReadOnlyPTP`, `ExifReader` |
| **Photo metadata** | `ExifReader`, `ShotLook`, `LookCounts`: the film simulation a frame was shot with, and frames shot (and kept) per simulation |
| **In-Camera RAW Conv** | `FujiRawConverter` (persist & validate before `DeleteObject`), `D185Profile`: drive Fujifilm’s hardware X-Processor over USB |
| **Safety & Qualification** | `CameraCompatibility`, `USBQualification`, `SlotBackup`, `CameraCheck` |

---

## Quickstart (macOS CLI)

[Check your camera and firmware](#camera-compatibility--adding-your-body) · [See apps built with FujiKit](#built-with-fujikit)

### Install via Homebrew (recommended, Apple Silicon, no Xcode required)

```sh
brew install maam00/tap/fuji
```

Or build from source (embeds macOS `Info.plist` for USB, Bluetooth, and Local Network permissions):

```sh
git clone https://github.com/maam00/fujikit.git
cd fujikit
make install PREFIX="$HOME/.local"
export PATH="$HOME/.local/bin:$PATH"
```

### Core CLI commands at a glance

| Command | What it does |
| --- | --- |
| `fuji qualify-guide` / `fuji qualify-usb` | Check compatibility and run the supervised USB slot qualification test (`--rehearse` runs offline) |
| `fuji info` / `fuji show` / `fuji diff` | Read-only camera, firmware, and `C1`–`C7` slot inspection (`--json` supported) |
| `fuji backup` | Save all custom slots to a private timestamped JSON backup |
| `fuji load` / `fuji set` / `fuji restore` | Guarded USB slot writes and exact restore (takes a fresh undo backup first; `load` supports `--dry-run`, `--slot`, `--protect`; `set` supports `--dry-run`, `--slot`; `restore` supports `--slot`) |
| `fuji import-usb` / `fuji import-wifi` | Read-only photo transfer (`ReadOnlyPTP`) with local staging, resume, and SHA-256 manifest verification |
| `fuji rawconv` / `fuji develop` | In-camera X-Processor RAW conversion (`develop` defaults to an offline plan; `--camera` opts into USB; `--rehearse` runs offline) |

### Try a recipe without a camera

Homebrew installs the `fuji` command. To use the sample recipes below outside a git checkout, fetch them once into an empty folder. If you built from source, the [recipes](examples/recipes) are already in your checkout.

```sh
mkdir -p examples/recipes
curl -fsSL --no-clobber -o examples/recipes/classic-chrome-day.json https://raw.githubusercontent.com/maam00/fujikit/v0.9.1/examples/recipes/classic-chrome-day.json
curl -fsSL --no-clobber -o examples/recipes/street-chrome.json https://raw.githubusercontent.com/maam00/fujikit/v0.9.1/examples/recipes/street-chrome.json
```

Preview how the Street Chrome recipe translates to in-camera RAW settings. This runs offline and leaves your camera untouched.

```sh
fuji recipe-check examples/recipes/classic-chrome-day.json --json
fuji project examples/recipes/street-chrome.json --to rawconv --base-dr 100 --json
```

### Rehearse a batch and a tethered frame

Try both workflows without a camera or any personal photos. The sample batch saves two synthetic JPEGs. Run it twice to see the second pass verify and skip both files.

```sh
fuji develop --rehearse --out ./sample-batch --json
fuji develop --rehearse --out ./sample-batch --json
fuji shoot --rehearse --dest ./frames --json
```

[Batch development](docs/BATCH-RAW.md) defaults to an offline plan for your RAFs. Only `--camera` opts into a USB batch. This hardware path needs field testing. [Tethering](docs/TETHER.md) supports simulated capture and a separate read-only USB report. Physical shutter release is disabled.

Both workflows build on [kostanye’s FujiKit fork](https://github.com/kostanye/fujikit). See [the community directory](docs/ECOSYSTEM.md) for the original implementations and limits.

### Inspect, back up, and load custom slots

Set **MENU → NETWORK/USB SETTING → CONNECTION MODE → USB RAW CONV./BACKUP RESTORE**, then plug in over USB.

```sh
# Inspect connected body, firmware, and all C1-C7 slots (read-only, supports --json).
# show also prints the image quality each slot stores (RAW+FINE, RAW+NORMAL) and says so when the slots differ
fuji info
fuji show
fuji show --json

# Spot setting drift across C1-C7, or preview changes before writing
fuji diff
fuji diff examples/recipes/classic-chrome-day.json

# Back up all seven slots and preview writes offline before touching the camera
fuji backup
fuji load examples/recipes/classic-chrome-day.json --dry-run
fuji load examples/recipes/street-chrome.json --slot 7 --protect 1,2 --dry-run
```

**These commands write to your camera.** Choose one only after checking the target slots. The first replaces `C1`–`C3`. The second writes just `C7` and explicitly protects `C1` and `C2`.

```sh
fuji load examples/recipes/classic-chrome-day.json
fuji load examples/recipes/street-chrome.json --slot 7 --protect 1,2
```

### More CLI examples

Run individual commands as needed. Replace sample backup and photo paths with your own files.

```sh
# Compare two saved backups offline
fuji diff backup-before.json backup-after.json --json

# Inspect an offline backup JSON or export C1-C7 as a clean Recipe[] JSON array
fuji show backups/slots-2026-12-24.json --recipes

# Extract a Recipe JSON from any unedited SOOC Fujifilm JPEG or .RAF (offline, read-only)
fuji extract DSCF0001.JPG --json
fuji extract DSCF0001.JPG --recipe > extracted.json

# Read-only Bluetooth GATT fingerprint & backup check (for BLE compatibility reports)
fuji ble-check --pair --json

# Change one setting of one slot and leave the rest of it alone (backs up C1-C7 first, writes through the same
# writer as load, reads back, prints before -> after and the undo command). Keys are the recipe JSON's.
fuji set --slot 1 white_balance=Auto --dry-run
fuji set --slot 1 white_balance=Auto

# EXPERIMENTAL: try one look on the live shooting state (live codes, not the C1-C7 slot codes).
# On the X100VI only the film simulation write has been run on real hardware, and whether the
# camera folds live changes into the selected C slot is unknown. Preview with --dry-run first.
fuji look-live examples/recipes/street-chrome.json --dry-run
fuji look-live examples/recipes/street-chrome.json --snapshot live-before.json
fuji look-restore live-before.json

# Pull recent full-size photos wirelessly over BLE wake + camera Wi-Fi
# (unplug USB first; your Mac's Wi-Fi moves to the camera's network until the import ends)
fuji import-wifi --last 10

# Render a RAF file using your camera's real film-simulation engine (never touches C1-C7)
fuji rawconv DSCF0001.RAF --recipe examples/recipes/street-chrome.json

# Inspect a FUJIFILMX-BACKUP .dat file offline (read-only)
fuji settings-probe backup.dat

# Count the frames in a folder of camera files per film simulation, overall and per shooting day (offline,
# read-only; a RAF+JPG pair is one frame). With --kept (a folder of chosen files, or a list of names) every
# count is printed as kept/shot. Counts, not a verdict on a look: the report says what they do not show.
fuji look-counts ~/Pictures/shoot
fuji look-counts ~/Pictures/shoot --kept ~/Pictures/shoot-picks --json
```

Run `fuji --help` for all subcommands.

---

## The Fujifilm Wire Protocol Reference & Conformance

**[Read `docs/FUJIFILM-PROTOCOL.md`](docs/FUJIFILM-PROTOCOL.md)** · [Hardware records](records/verified/) · [Firmware catalog JSON](records/usb-slots-v1.json) · [Conformance suites](conformance/)

Every fact in the specification is tagged with its exact evidence level (`VERIFIED-HW`, `CODE`, `CITED`, or `HYPOTHESIS`):
- USB PTP `D18C`–`D1A4` slot registers, gating rules, monochrome skip sets, and the Grain-Off `1 -> 6/7` readback quirk
- macOS `ptpcamerad` exclusive-claim behavior
- Bluetooth LE GATT tables, basic (4-byte key) vs. secure (1.30+ LE bonding + `f557d96b` status echo), and chunked zlib backup/restore framing
- `FUJIFILMX-BACKUP` binary layout (`0xF800`–`0x11000`), volatile regions, and checksum model at `0x108`
- Wi-Fi PTP/IP gallery session handshake, handle priming (`GetObjectInfo` before `GetPartialObject`), and EXIF date probing

Building a client in Rust, TypeScript, Python, or another language? Verify against the canonical portable fixtures in [`conformance/`](conformance/):
- **USB qualification trace:** [`conformance/qualify-usb.trace.json`](conformance/qualify-usb.trace.json) (12 simulated scenarios)
- **Executable safety contract:** [`conformance/safety-contract.v1.json`](conformance/safety-contract.v1.json) (USB slot writes, import allowlist, BLE GATT guard)
- **Portable protocol fixtures:** [`conformance/ble-wake-v1/`](conformance/ble-wake-v1/) (BLE AP-wake state machine), [`conformance/x-t4-usb-v1/`](conformance/x-t4-usb-v1/) (X-T4 slot preflight), and [`conformance/raw-usb.v1.json`](conformance/raw-usb.v1.json) (USB RAW conversion sequence)
- **Recipe interchange:** [Recipe Exchange v1](docs/RECIPE-EXCHANGE.md) ([vectors](conformance/recipe-v1/)) and [Recipe Archive v2](docs/RECIPE-ARCHIVE.md) ([adapters](conformance/recipe-archive-v2/), [client survival matrix](conformance/clients/), or download the standalone [RecipeStarter](https://github.com/maam00/fujikit/releases/download/v0.11.0/RecipeStarter.zip))
- **Firmware lookup helpers:** [`records/usb-slots-v1.json`](records/usb-slots-v1.json), [Python lookup](examples/usb_catalog/), and [report preflight](examples/usb_catalog/preflight.py)

---

## Use with Claude Code, Codex, Cursor, or Claude Desktop

FujiKit ships a **zero-dependency stdio MCP server** inside the `fuji` binary plus a standard [`skills/fujikit/SKILL.md`](skills/fujikit/SKILL.md).

### Option A: Connect via MCP (`fuji mcp`)

Add this to your MCP config (Claude Code, Codex, Claude Desktop, or Cursor):

```json
{
  "mcpServers": {
    "fujikit": {
      "command": "fuji",
      "args": ["mcp"]
    }
  }
}
```

Exposed MCP tools (with `readOnlyHint` and `destructiveHint` annotations; `fuji_load`, `fuji_diff`, `fuji_look_live`, and `fuji_rawconv` accept inline recipe JSON as well as file paths):
- **Read-only:** `fuji_info`, `fuji_show`, `fuji_diff`, `fuji_settings_probe`, `fuji_extract`, `fuji_look_counts`, `fuji_project`
- **Proposals:** `fuji_propose_load`, `fuji_propose_set` return a review summary and a digest-bound proposal inline. They read slots or an offline backup without saving files or changing slot contents.
- **Local files** — `fuji_backup` creates a new private JSON file under `backups/`. `fuji_import_wifi` switches the Mac to the camera network for the transfer and copies photos locally.
- **RAW conversion** — `fuji_rawconv` uploads a RAF, writes the `D185` conversion profile and `D183` trigger, downloads and locally persists/validates the result, and only then requests deletion of the transient rendered object. It leaves `C1`–`C7` alone.
- **Guarded camera writes & undo:** `fuji_load` (supports `slots`, `protected_slots`, `dry_run: true`, mandatory fresh backup), `fuji_set`, `fuji_restore`
- **Experimental (live C0):** `fuji_look_live`, `fuji_look_restore`

### Offline projection and independent approval

```sh
fuji project examples/recipes/street-chrome.json --to rawconv --base-dr 100 --json
fuji project examples/recipes/street-chrome.json --to slot --model X100VI --firmware 1.33 --strict
```

`project` accepts a JPEG, RAF, recipe pack (first look) or slot backup (`--slot` defaults to 1). Use `--existing backup.json` to see what a slot keeps or resets. RAW projection uses a synthetic DR100 base by default. In Swift, supply a real profile with `LookProjection.Target.rawConv(base:)`. Strict mode exits 2 for unresolved settings. A faithful translation can still be read-only on that firmware.

For an agent that can prepare changes only, use `"args": ["mcp", "--proposal-only"]`. The server exposes nine tools and rejects direct calls to omitted tools. Give `fuji_propose_load` the usual `recipes` or `recipes_path`, `slots` and `protected_slots`, or give `fuji_propose_set` a `slot` and `changes`. Pass `backup_path` to work offline. The trusted host saves the response’s `proposal` object as `plan.json`. Keep the proposing agent separate from shell access and approval.

Review the plan with `fuji apply-proposal plan.json --dry-run`. This checks integrity and expiry offline. Keep the approved SHA-256 independently of the file. The digest detects replacement but cannot authenticate a reviewer.

Live execution requires `fuji apply-proposal plan.json --expect-digest <SHA256>`. The CLI rechecks camera identity, verified firmware and the entire bank, saves a private undo backup under `--backups` (default `backups/`), then checks expiry again. After writing, it compares the whole bank against the authorized changes, including untouched fields and slots. Default proposals expire after ten minutes. DR step-down requires both proposal permission and `--allow-dr-step-down`. If execution stops or reports drift, compare with the backup before retrying.

The [executable safety contract](conformance/README.md#executable-safety-contract) tests simulated failures across USB, import and BLE. Hardware support still requires a qualification record.

### Option B: Install the Agent Skill

```sh
npx skills add maam00/fujikit
```

---

## Camera Compatibility & Adding Your Body

**Inspection** with `info`, `show`, `diff`, `backup`, `settings-probe` and `props --read` leaves slot contents unchanged. Reading live slots moves the USB edit cursor (`D18C`).

**Verified slot writes** are strictly allowlisted by exact model + firmware so FujiKit never guesses wire encodings on an untested body. All **Verified** USB entries below come from **macOS** runs of `fuji qualify-usb`; iOS hardware, WebUSB, and Android USB are tracked separately in [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md#platform--transport-verification-scope) (zero FujiKit hardware verification on WebUSB or Android).

| Body | Firmware | macOS USB Read / Diff / Backup | macOS USB Slot Writes (`C1`-`C7`) | BLE Backup / Wi-Fi Import | BLE Modified Writes |
| --- | --- | --- | --- | --- | --- |
| **X100VI** | `1.10` | Verified | **Verified** (write, readback, exact restore, restart) | Verified (basic BLE + Wi-Fi JPEG pull) | Experimental lab only |
| **X100VI** | `1.31`, `1.32` | Verified | **Verified** (write, readback, exact restore, restart; `1.32` by owner in [#32](https://github.com/maam00/fujikit/issues/32)) | Secure BLE + hidden-SSID Wi-Fi implemented (untested on HW) | Blocked |
| **X100VI** | `1.30`, `1.33+` | Supported | Ready to qualify (`fuji qualify-usb`) | Secure BLE + hidden-SSID Wi-Fi implemented (untested on HW) | Blocked |
| **X-E5** | `1.12` | Verified | **Verified** by its owner with `fuji qualify-usb --full` (write, readback, exact restore, restart; [#14](https://github.com/maam00/fujikit/issues/14)) | Wi-Fi JPEG pull verified ([#21](https://github.com/maam00/fujikit/issues/21)); BLE backup untested | Blocked |
| **X-E5** | Other firmware | Supported | Ready to qualify (`fuji qualify-usb`) | Untested | Blocked |
| **X-T50** | `1.32` | Verified | **Verified** by its owner with `fuji qualify-usb --full` (write, readback, exact restore, restart; [#26](https://github.com/maam00/fujikit/issues/26)) | Untested | Blocked |
| **X-T30 III** | `1.10` | Verified | **Verified** by its owner with `fuji qualify-usb --full` (write, readback, exact restore, restart; [#29](https://github.com/maam00/fujikit/issues/29)) | Untested | Blocked |
| **X-T5** | `4.32` | Supported | Ready to qualify (`fuji qualify-usb`); passed in a third-party port ([#6](https://github.com/maam00/fujikit/issues/6)) | Untested | Blocked |
| **X-H2, X-H2S, X-S20, X-M5, GFX100 II, GFX100S II, GFX100RF** | Any | Supported | Ready to qualify (`fuji qualify-usb`) | Untested | Blocked |
| **X100V** | `3.01` | Verified | **Verified** by its owner with `fuji qualify-usb --full` (write, readback, exact restore, restart; [#30](https://github.com/maam00/fujikit/pull/30)) | Untested | Blocked |
| **X100V** | Other firmware | Supported | Ready to qualify (`fuji qualify-usb`) | Untested | Blocked |
| **X-T4** | `2.12` | Verified | **Verified** by its owner with `fuji qualify-usb --full` (write, readback, exact restore, restart; [#28](https://github.com/maam00/fujikit/pull/28)). No Smooth Skin, Reala Ace or Nostalgic Neg on this body | Untested | Blocked |
| **X-T4** | Other firmware | Supported | Ready to qualify (`fuji qualify-usb`) | Untested | Blocked |
| **Older bodies (X-E4, X100F, …)** | Any | Read-only probe | Blocked | Untested | Blocked |

### Own an X100VI on firmware 1.30 or 1.33+, an X-T5, or another body in the "Ready to qualify" rows?

Start with the [qualification guide](docs/QUALIFICATION-GUIDE.md). The first command rehearses the test on a simulated camera. The second checks the attached body without changing any slots.

```sh
fuji qualify-guide --rehearse
fuji qualify-guide
```

Live testing requires the owner to explicitly opt in. It **temporarily replaces the last slot**, backs up all slots first and pauses for a power cycle. If interrupted, preserve the private backup and review the guide before using the camera. Successful tests still require human review before a new model and firmware pair can be enabled.

### Own an older body (X-E4, X100F, …)?

Slot writes are blocked on these bodies today, and `fuji qualify-usb` refuses before reading or writing anything. The first step is a read-only report:

```sh
fuji info --report
```

See **[`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md)** and open an **[Add Camera](.github/ISSUE_TEMPLATE/add_camera.yml)** issue with the output. Review the report before posting. Keep backups and device identifiers private.

### Not on a Mac, or porting the qualification flow?

`fuji` is macOS-only. [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md#not-on-a-mac) points to community WebUSB work and notes the limits of FujiKit’s own experimental browser and Android prototypes. [`conformance/`](conformance/) publishes every command `qualify-usb` sends so any port can check itself against FujiKit, and [`records/`](records/) holds the hardware records behind the table above.

---

## Safety Guarantees

The safeguards depend on the workflow. See [SAFETY.md](docs/SAFETY.md) for the full `v0.9.1` invariants.

1. **Photo import** uses `ReadOnlyPTP` to block destructive camera operations before transmission, traverses directories with descriptor-pinned `O_DIRECTORY | O_NOFOLLOW` + exclusive `O_CREAT | O_EXCL` / `RENAME_EXCL` publication (`FolderSource` / `SourceDownload` / `PartialFile`), binds `.part` resume state to transfer identity, and records SHA-256 receipts (`contentSHA256`) in `ImportLibrary` manifests.
2. **USB slot changes** via CLI `load`, `set`, `restore` and `apply-proposal` save a fresh slot bank before overwriting slot contents and refuse slots whose saved settings (such as `DR Auto`) cannot be losslessly restored. `FujiCamera` enforces a single-slot actor lock (`cursorBusy`) across `await` boundaries and confirms the `D18C` edit cursor immediately after selection, followed by full readback verification. `restore` requires a matching model, serial and firmware. Low-level SDK callers must arrange their own durable backup persistence.
3. **In-camera RAW conversion (`FujiRawConverter`)** validates downloaded JPEGs structurally and through `CGImageSource` (`isCompleteJPEG`), runs any caller-supplied `beforeCleanup` persistence hook first (`fuji rawconv` always saves and verifies on disk before cleanup; SDK callers should supply `beforeCleanup` when durable persistence is required), re-verifies RAW mode (`D16E = 6`) and the unchanged handle set before sending `DeleteObject`, and preserves the rendered JPEG + `cleanupUnconfirmed` flag if deletion loses its USB reply.
4. **Bluetooth slot patches & USB readback:** `RestoreGuard` restricts BLE slot-patch byte differences to selected slot records and the 16-bit checksum (production modified BLE writes remain blocked). USB verification compares accepted slot writes with readback, including the documented Grain Off equivalents `1`, `6` and `7`. Proposal execution adds a full-bank comparison.

---

## Experimental & Research Tools

The tools below live **outside** the core `FujiKit` Swift package and `fuji` CLI. Neither the Swift SDK nor the CLI depends on them, and **none of the browser/WebUSB or Android prototypes have been hardware-verified by FujiKit** (simulator-verified only; browser and Python packages are built locally from source and are not published on npm or PyPI).

| Tool | Scope & status | Links |
| --- | --- | --- |
| **Browser Lab & WebUSB SDK** | Experimental TypeScript/WebUSB prototype and virtual X100VI workbench. **Simulator-verified only** — zero hardware verification on physical cameras; build locally from `browser/` (not on npm). | [Browser Lab](https://maam00.github.io/fujikit/lab/) · [Virtual X100VI](https://maam00.github.io/fujikit/lab/#simulator) · [`browser/`](browser/) · [Offline kit release](https://github.com/maam00/fujikit/releases/download/web-v0.1.0-preview.1/FujiKit-Web.zip) |
| **Recipe Exchange Web Editor** | Browser editor for Recipe Exchange v1 and loss-aware inspection of v2 archives. Runs entirely client-side with zero network calls. | [Recipe Exchange](https://maam00.github.io/fujikit/recipes/) · [v1 spec](docs/RECIPE-EXCHANGE.md) · [v2 archives](docs/RECIPE-ARCHIVE.md) |
| **Offline Film Simulation Previews (`PreviewKit` & `benchmarks/`)** | Approximate offline previews of 20 measured X100VI looks, plus an X-Trans sensor experiment and local Python benchmark/calibration scripts (`benchmarks/`, installed locally from checkout — not on PyPI). | [Looks gallery](https://maam00.github.io/fujikit/looks/) · [Sensor experiment](https://maam00.github.io/fujikit/sensor.html) · [`PreviewKit/`](PreviewKit/) · [`benchmarks/`](benchmarks/) · [`examples/StudioStarter`](examples/StudioStarter) ([ZIP](https://github.com/maam00/fujikit/releases/download/v0.9.1/StudioStarter.zip)) |
| **[Darkroom for Mac](https://github.com/maam00/fujikit-darkroom)** | A standalone Mac app built with FujiKit. Connect [Dial In](https://github.com/maam00/dialin-tools), render RAW photos and make local photo layouts. | [Get Darkroom](https://github.com/maam00/fujikit-darkroom/releases) · [Upgrade guide](https://github.com/maam00/fujikit-darkroom/blob/main/PACKAGING.md#moving-from-an-earlier-version) · [Earlier builds](Apps/Darkroom) |
| **Android Read-Only Starter** | Experimental read-only base-settings reader targeting X-T50 1.32. **Simulator-verified only** — zero physical camera verification and zero USB write support. | [`examples/AndroidStarter/`](examples/AndroidStarter/) |

---

## Development

```sh
# Run the core offline Swift test suite without a camera
make test

# Check the public Swift API against v0.9.1 and run sample clients
swift package diagnose-api-breaking-changes v0.9.1 --products FujiKit
swift test --package-path examples/SDKStarter
swift test --package-path examples/WirelessStarter
swift test --package-path examples/TetherStarter

# Run lightweight Node 22 and Python stdlib conformance checks (no npm install required)
node --test Tests/RecipeSite/*.test.cjs conformance/recipe-v1/check.test.mjs conformance/examples/filmkit-studio.test.mjs
node conformance/recipe-v1/check.mjs --reference
node conformance/clients/check.mjs
node --test conformance/recipe-archive-v2/check.test.mjs
node conformance/recipe-archive-v2/check.mjs --reference
python3 -B -m unittest discover -s examples/usb_catalog -p 'test_*.py'

# Build the CLI with embedded Info.plist and verify offline examples
make build
make verify-plist
scripts/verify-camera-examples.sh .build/release/fuji
```

---

## Credits & License

MIT Licensed. See [LICENSE](LICENSE).

Protocol discoveries build on and credit the open-source Fujifilm community: **FilmKit**, **fuji-bridge**, **libfuji**, **furble**, **fffw**, and **helios** (full upstream licenses in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and [`third_party/licenses/`](third_party/licenses/)).

*FujiKit is an independent open-source project and is not affiliated with or endorsed by FUJIFILM Corporation. FUJIFILM, X100VI, and film simulation names are trademarks of FUJIFILM Corporation.*
