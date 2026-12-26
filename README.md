# FujiKit

**An open-source Swift SDK, command-line tool and protocol reference for Fujifilm cameras.** Back up recipes over USB, transfer photos, or use a connected camera’s own processor to develop RAW files.

[Camera compatibility](https://maam00.github.io/fujikit/) · [Swift starter](examples/SDKStarter) · [Wire protocol](docs/FUJIFILM-PROTOCOL.md) · [Recipe Exchange](https://maam00.github.io/fujikit/recipes/) · [CLI quickstart](#quickstart-macos-cli)

> FujiKit is independent and has no affiliation with FUJIFILM Corporation.

## Built with FujiKit

[**Koma**](https://github.com/danielzmeow/Koma) uses the Swift SDK to transfer photos and manage custom slots. [**Cassini**](https://github.com/charlesbeaumont/cassini) develops X100VI RAW files on the camera from a Mac. [**Fujui**](https://github.com/gkarolyi/fujui) builds its SwiftUI editor against a simulated camera.

Beyond Swift, a [**FilmKit Studio fork**](https://github.com/stefanovazzocell/filmkit) ported USB qualification to WebUSB, [**OpenFugaku**](https://github.com/openfugaku/openfugaku-tools) implements the recipe format in Rust and [**Darkgrade**](https://github.com/darkgrade/darkgrade) adapted the wireless connection sequence in TypeScript.

[Explore the projects and their source code](docs/ECOSYSTEM.md) · [Upgrade an existing app](docs/UPGRADING.md) · [Report an integration problem](https://github.com/maam00/fujikit/issues/new?template=integration.yml)

## Build your own client

| Goal | Start here |
| --- | --- |
| Build a camera app | [Add the Swift package](#use-fujikit-in-your-swift--ios--macos-app) · [Change and restore a simulated slot](examples/SDKStarter) |
| Develop a folder of RAFs | [Plan and resume batches in Swift or the CLI](docs/BATCH-RAW.md) · [Single-image API](Sources/FujiKit/RawConv/FujiRawConverter.swift) |
| Build a tethering client | [Simulate focus, shutter and transfer failures](docs/TETHER.md) · [Read USB capabilities](Sources/FujiKit/Tether/TetherProbe.swift) |
| Import photos over Wi-Fi | [Recover from a dropped download and skip duplicates](examples/WirelessStarter) |
| Exchange recipes between apps | [JSON format](docs/RECIPE-EXCHANGE.md) · [Test your parser and exporter](conformance/recipe-v1) · [Detect lost settings](examples/SDKStarter/#check-what-a-recipe-would-leave-out) |
| Implement another client | [Wire protocol](docs/FUJIFILM-PROTOCOL.md) · [Compare USB command traces](conformance/) |
| Check camera support | [Firmware catalog for apps](records/usb-slots-v1.json) · [Python lookup](examples/usb_catalog/) · [Hardware evidence](records/) · [Qualify a camera](docs/QUALIFICATION-GUIDE.md) |
| Back up a camera from a Mac | [Install the CLI](#quickstart-macos-cli) · [Check model and firmware](#camera-compatibility--adding-your-body) |

### The toolkit

Back up, diff, and write custom film simulation slots (`C1`-`C7`) over USB, try a look on the camera's live shooting state (experimental), pull full-size photos over camera Wi-Fi without Fujifilm's XApp, inspect `.dat` settings backups, and drive your camera's own X-Processor for authentic in-camera RAW conversion.

- **Zero third-party dependencies:** pure Swift 6 (`ImageCaptureCore`, `CoreBluetooth`, `Network`, `Foundation`)
- **Agent-native out of the box:** built-in stdio MCP server (`fuji mcp`), `--json` output, and an installable [`SKILL.md`](skills/fujikit/SKILL.md) for Claude Code, Codex, Cursor, and Claude Desktop
- **iOS 18+ & macOS 15+ Swift Package:** zero `.unsafeFlags`, ready for Xcode or SwiftPM by version tag
- **Camera safeguards** include an import-specific PTP allowlist, fresh undo backups for CLI slot changes, USB slot readback, and byte comparisons for guarded Bluetooth slot patches.
- **Canonical wire spec included:** [FUJIFILM-PROTOCOL.md](docs/FUJIFILM-PROTOCOL.md) documents USB PTP, Bluetooth LE (basic and 1.30+ secure pairing), the `FUJIFILMX-BACKUP` binary format, checksums, and Wi-Fi PTP/IP with strict evidence labels

---

## Use `FujiKit` in Your Swift / iOS / macOS App

Already using FujiKit? [Review the migration notes and test fixtures](docs/UPGRADING.md).

Add `FujiKit` via Swift Package Manager.

```swift
dependencies: [
    .package(url: "https://github.com/maam00/fujikit.git", from: "0.8.1")
]
```

Start with a simulated camera. This example loads one recipe into the mock C1 slot and reports the readback result.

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

For real hardware, `CameraLink.usb()` uses ImageCaptureCore. The `load(looks:)` convenience method starts at C1 and does not save an undo file to disk. For explicit targets and a restorable backup, use [`load(placements:protectedSlots:onBackup:onSlot:)`](Sources/FujiKit/CameraLink.swift) and save the backup in `onBackup`. Throw if saving fails so the write stops before changing any slots.

### Core Modules

| Module | What it provides |
| --- | --- |
| **USB PTP** | `FujiCamera`, `CameraLink`, `ImageCaptureTransport`, `SlotEncoder`, `LiveControl`, `SlotDiff` |
| **MCP Server** | `MCPServer` (pure Swift 6 JSON-RPC 2.0 stdio server, injectable `MCPToolExecutor`) |
| **Bluetooth LE** | `FujiBluetoothLink`, `FujiBLEFlows`, basic & 1.30+ secure pairing, settings backup & Wi-Fi wake |
| **Settings File (`.dat`)** | `FujiSettingsFile`, `SettingsLookPatch`, `RestoreGuard`: parse, probe, and narrow-patch `FUJIFILMX-BACKUP` files with incremental checksum updates |
| **Wi-Fi & USB Import** | `PhotoImporter`, `FujiPTPIPTransport`, `FujiWifiWake`, `ReadOnlyPTP`, `ExifReader` |
| **Photo metadata** | `ExifReader`, `ShotLook`, `LookCounts`: the film simulation a frame was shot with, and frames shot (and kept) per simulation |
| **In-Camera RAW Conv** | `FujiRawConverter`, `D185Profile`: drive Fujifilm's hardware X-Processor over USB |
| **Safety & Qualification** | `CameraCompatibility`, `USBQualification`, `SlotBackup`, `CameraCheck` |

---

## The Fujifilm Wire Protocol Reference

**[Read the wire protocol](docs/FUJIFILM-PROTOCOL.md)** · [Test a USB port](conformance/) · [Check recipe interoperability](conformance/recipe-v1/)

Every fact in the spec is tagged with its exact evidence level (`VERIFIED-HW`, `CODE`, `CITED`, or `HYPOTHESIS`):
- USB PTP `D18C`-`D1A4` slot registers, gating rules, monochrome skip sets, and the Grain-Off `1 -> 6/7` readback quirk
- macOS `ptpcamerad` exclusive-claim behavior
- Bluetooth LE GATT tables, basic (4-byte key) vs. secure (1.30+ LE bonding + `f557d96b` status echo), and chunked zlib backup/restore framing
- `FUJIFILMX-BACKUP` binary layout (`0xF800`-`0x11000`), volatile regions, and checksum model at `0x108`
- Wi-Fi PTP/IP gallery session handshake, handle priming (`GetObjectInfo` before `GetPartialObject`), and EXIF date probing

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

### Try a recipe without a camera

Homebrew installs the `fuji` command. To use the sample recipes below, run these commands once in an empty folder. If you built from source, the [recipes](examples/recipes) are already in your checkout. Skip the downloads and work from the repository root.

```sh
mkdir -p examples/recipes
curl -fsSL --no-clobber -o examples/recipes/classic-chrome-day.json https://raw.githubusercontent.com/maam00/fujikit/v0.4.0/examples/recipes/classic-chrome-day.json
curl -fsSL --no-clobber -o examples/recipes/street-chrome.json https://raw.githubusercontent.com/maam00/fujikit/v0.4.0/examples/recipes/street-chrome.json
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

### Inspect your camera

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
```

### Back up and change custom slots

Run `fuji backup` to save all seven slots. Both `--dry-run` previews work offline, so you can check the targets even before plugging in.

```sh
fuji backup
fuji load examples/recipes/classic-chrome-day.json --dry-run
fuji load examples/recipes/street-chrome.json --slot 7 --protect 1,2 --dry-run
```

**These commands write to your camera.** Choose one only after checking the target slots. The first replaces C1–C3. The second writes just C7 and explicitly protects C1 and C2.

```sh
fuji load examples/recipes/classic-chrome-day.json
fuji load examples/recipes/street-chrome.json --slot 7 --protect 1,2
```

### More examples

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
- **RAW conversion** — `fuji_rawconv` uploads a RAF, writes the D185 conversion profile and D183 trigger, downloads the result and requests deletion of the transient rendered object. It leaves C1–C7 alone.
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

**Inspection** with `info`, `show`, `diff`, `backup`, `settings-probe` and `props --read` leaves slot contents unchanged. Reading live slots moves the USB edit cursor (D18C).

**Verified slot writes** are strictly allowlisted by exact model + firmware so FujiKit never guesses wire encodings on an untested body:

| Body | Firmware | USB Read / Diff / Backup | USB Slot Writes (`C1`-`C7`) | BLE Backup / Wi-Fi Import | BLE Modified Writes |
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
fuji info --json
```

See **[`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md)** and open an **[Add Camera](.github/ISSUE_TEMPLATE/add_camera.yml)** issue with the output. Check it for your serial number before posting.

### Not on a Mac, or porting the qualification flow?

`fuji` is macOS-only. [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md#not-on-a-mac) points to a WebUSB port that runs in Chrome on Linux and Windows. [`conformance/`](conformance/) publishes every command `qualify-usb` sends so any port can check itself against FujiKit, and [`records/`](records/) holds the hardware records behind the table above.

---

## Safety Guarantees

The safeguards depend on the workflow. See [SAFETY.md](docs/SAFETY.md) for details.

1. **Photo import** uses `ReadOnlyPTP` to block destructive operations before transmission. It permits specific transfer session switches. RAW conversion uses a separate protocol with the temporary object cleanup described above.
2. **USB slot changes** via CLI `load`, `set`, `restore` and `apply-proposal` save a fresh slot bank before overwriting slot contents. `restore` requires a matching model, serial and firmware. These backups cover readable slot properties. They do not capture all camera settings. Low-level SDK callers must arrange their own persistence.
3. **Bluetooth slot patches** use `RestoreGuard` to restrict byte differences to selected slot records and the 16-bit checksum. Whole-camera settings replacement has a separate workflow and can overwrite unrelated settings.
4. **USB verification** compares accepted slot writes with readback, including the documented Grain Off equivalents 1, 6 and 7. Proposal execution adds a full-bank comparison. A failed or interrupted write can leave partial changes.

---

## Optional Mac reference app

**[Darkroom](Apps/Darkroom)** is our optional Mac reference app. It connects [Dial In](https://github.com/maam00/dialin-tools), the RAW converter and a local photo editor. [Try the example](https://maam00.github.io/fujikit/darkroom.html) or [install the preview](Apps/Darkroom/PACKAGING.md). It has a separate Swift package. Neither the SDK nor the CLI requires it.

---

## Development

```sh
# Run the core offline test suite without a camera
make test

# Check the public Swift API and run both sample clients
swift package diagnose-api-breaking-changes v0.7.1 --products FujiKit
swift test --package-path examples/SDKStarter
swift test --package-path examples/WirelessStarter

# Check the web examples, recipe exchange and WebUSB simulator with Node 22
node --test Tests/RecipeSite/*.test.cjs conformance/recipe-v1/check.test.mjs conformance/examples/filmkit-studio.test.mjs
node conformance/recipe-v1/check.mjs --reference
python3 -B -m unittest discover -s examples/usb_catalog -p 'test_*.py'

# Build the CLI with embedded Info.plist
make build
make verify-plist
scripts/verify-camera-examples.sh .build/release/fuji
```

---

## Credits & License

MIT Licensed. See [LICENSE](LICENSE).

Protocol discoveries build on and credit the open-source Fujifilm community: **FilmKit**, **fuji-bridge**, **libfuji**, **furble**, **fffw**, and **helios** (full upstream licenses in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and [`third_party/licenses/`](third_party/licenses/)).

*FujiKit is an independent open-source project and is not affiliated with or endorsed by FUJIFILM Corporation. FUJIFILM, X100VI, and film simulation names are trademarks of FUJIFILM Corporation.*
