# Upgrading an existing FujiKit client

## On main after 0.10.1

These optional SDK features are available on `main` after the 0.10.1 tag. Existing clients keep their current scheduling and import behavior until they opt in.

- **Selected imports.** Pass an `ImportThumbnailCache` to reuse previews fetched for the current gallery. Use `PhotoImporter.retryFailed` with the latest summary to transfer just the failed files. [Import and retry example](IMPORT-RETRIES.md)
- **RAW development.** Share a `RenderQueue` across operations on one camera. It replaces waiting previews when you move a slider again and keeps full exports in order. [Queue and cancellation example](RENDER-QUEUE.md)

## From 0.10.0 to 0.10.1

Existing calls still compile. Check these behaviors when upgrading.

- With `fastBrowse`, selection can request the exact file size before import. When the camera refuses to report it, a normal import compares the downloaded bytes with local copies. `requireOriginal` rejects files whose original size is unknown.
- A checked slot load or restore stops if the camera omitted a value it would need for undo. A targeted edit keeps the existing monochrome tint. Regenerate saved proposals if the corrected write plan differs from the one reviewed.
- A failed `rawconv --dry-run` returns a nonzero status. Inspect `renders.json` for each variant. The USB catalog checker now accepts the optional `test_look_sha256` field.
- [X-E5 FS1–FS3 editing](SETTINGS-FILE-MAP.md#x-e5-still-photo-dial-on-firmware-112) is experimental, offline and opt-in. The camera write allowlist is unchanged.

## From 0.9.2 to 0.10.0

All `v0.9.1` and `v0.9.2` public Swift declarations, CLI commands, and firmware write gates remain backwards-compatible (`swift package diagnose-api-breaking-changes v0.9.1 --products FujiKit` reports zero breaking changes).

- **iOS sandbox photo imports (#44, #45):** `ImportDirectory` and `DevelopBatch.Output` now open directories bottom-up with `O_NOFOLLOW_ANY`, resolving `Cannot safely open folder private` inside iOS app containers.
- **Apple USB & `SharedCameraSession`:** `ImageCaptureTransport` and `ImageCaptureFileSource` now match Fujifilm cameras when iOS reports `usbVendorID == 0` (`FujiUSBDeviceMatcher`), run iOS authorization status checks off `@MainActor`, expose suspension and unexpected-disconnect hooks, and support single-browser `SharedCameraSession.identifyMode()` and `withCardReader()`. Pure pre-wire local validation errors no longer retire a healthy live USB session.
- **Full-fidelity slot writes & `D185`:** Use `SlotExtraSettings`, `CameraLink.writeSlot`/`restoreSlot`, `SlotSnapshot.semanticallyEqual(to:)`, and `SlotDiagnostic` instead of falling back to raw `restore([snapshot])`. For RAW conversion, pass `layout: .recommended` (`D185Layout.full`) to avoid FilmKit’s legacy cell-4/cell-11 offsets; `.filmKit` stays the default for existing call sites.
- **BLE, Wi-Fi & media:** Adopt `BLECameraStoring` / `UserDefaultsBLECameraStore` for multi-camera pairing (existing single-camera keys migrate automatically), `FujiBluetoothLink` event streams (`FujiBLEEvent`), `FujiWifiCamera.probeLiveness()`, opt-in `config.fastBrowse = true`, `CardCatalogFingerprint`, and zero-dependency HEIF/MP4 metadata/thumbnail probes (`ExifReader`, `FujiMovieProbe`).
- **Multi-model capabilities:** Query `CameraCompatibility.capabilities(for:)` (or consume `conformance/camera-capabilities.v1.json` in non-Swift clients) for 4/6/7-slot counts, 1/2-axis monochrome toning, direct slot access, and `D185` cell counts.

## From 0.9.1 to 0.9.2

Existing public Swift declarations, CLI command names and firmware permissions are unchanged. If your UI tests use `MockCameraLink`, supply a recipe supported by the simulated model. Invalid values and unsupported simulations now fail before backup. Multiple destinations are reported in ascending slot order, matching the camera adapter. Keep using the slot number as the identifier.

`fuji help <command>` and `fuji <command> --help` display help without opening a transport. Use `fuji help all` for the full reference. Use `fuji recipe-archive check FILE` for Lab exports. A v2 archive may contain settings that v1 cannot store. Keep the original and inspect the listed losses before requesting a conversion.

The website has its own deployment. An older cached editor may still report that a v2 archive lacks a name. The archive checker works locally, independently of the website.

**Apps with RAW test doubles.** If you are coming from an older SDK and a simulated render now rejects a header-only RAF, check the outermost transport. Use `SimulatedRAWTransport` only on a fully in-memory implementation that cannot forward to hardware. For a production wrapper tested with a fake backend, use the [structured test fixture](../Tests/FujiKitTests/RawTransportTests.swift) on that fake. Never upload a synthetic file to a camera.

## From 0.9.0 to 0.9.1

`0.9.1` preserves all `0.9.0` public declarations and labeled call sites, with no new dependencies and no changes to the firmware allowlist or tether release policy. (If your code stores an unlabeled function reference like `let opener = transport.open`, disambiguate it as `transport.open(timeout:)` due to the additive `catalogTimeout:` overload.)

### Additive `ImageCaptureTransport` lifecycle hooks

- **`onChange` and `arrival`:** Observe USB camera arrival, mode-switch replacement, and departure directly from app controllers in FIFO order without polling `hasCamera`.
- **`open(timeout:catalogTimeout:)`:** Override the per-call content-catalog wait duration when opening a USB session alongside the transport’s default `catalogTimeout` (passing `.zero` skips the catalog wait).
- **Safe mode-switch replacement:** Handles device removal and re-enumeration cleanly when the owner switches USB modes (for example between card-reader import and `USB RAW CONV./BACKUP RESTORE`) without leaking stale delegates, silently hijacking a distinct body, or reusing a retired session.
- **Immediate task cancellation:** Cancelling an enclosing Swift `Task` unwinds pending waits and in-flight transport requests promptly instead of waiting for the timeout to expire.

### Core safety fixes (active automatically)

1. **Import overwrite, partial-file & symlink protection:** Pins directory traversal with `O_DIRECTORY | O_NOFOLLOW`, validates `flock`-held descriptors before modifying `.part` files, binds resume metadata to transfer identity and variant, uses exclusive `RENAME_EXCL` publication, and records SHA-256 receipts (`contentSHA256`) in `ImportLibrary`.
2. **`FujiCamera` actor lock & lossless-restore guard:** Serializes slot and cursor operations across `await` suspension points (`cursorBusy`), binds qualification workflows to one admitted session generation, confirms `D18C` immediately after selection with full readback verification (preserving `v0.9.0`'s canonical wire sequence), and refuses guarded writes to slots whose saved settings (such as `DR Auto`) cannot be losslessly restored.
3. **`FujiRawConverter` persist-before-delete & cleanup-failure preservation:** Performs structural + `CGImageSource` JPEG completeness validation (`isCompleteJPEG`), runs the caller's throwing `beforeCleanup` persistence hook (always set by `fuji rawconv`), re-confirms RAW mode (`D16E = 6`) and the unchanged handle set before `DeleteObject` (`0x100B`), and preserves the rendered JPEG + `cleanupUnconfirmed` flag through `SharedCameraSession` if deletion loses its USB reply. See [SAFETY.md](SAFETY.md#imports-and-raw-conversion).

## From 0.8.2 to 0.9.0

Existing Swift clients can keep using `CameraLink`, `FujiRawConverter` and Recipe Exchange v1. The public Swift API check against 0.8.2 passed. No change to the root package manifest, firmware allowlist or tether release policy is required.

- **Slot and RAW tabs** can share one [SharedCameraSession](SHARED-SESSION.md). Pass a fresh transport to the session. Move the entire operation inside its closure, including profile reads, upload, render and cleanup. Replace a closed session explicitly. Existing `SharedPTPTransport` clients now retain the physical USB synthetic RAF guard.
- **Recipe libraries** can add a separate [archive importer](RECIPE-ARCHIVE.md). Retain the full archive and use the effective white balance and dynamic range for display. Keep lists, plans and old consumers on v1. Show the user every downgrade loss. Preserve the original backup for exact restoration.
- **Editors** can optionally link [FujiPreviewKit](../PreviewKit/). Start with the [three-sample editor](../examples/StudioStarter/), which keeps a request ID, recipe and original RAF together. Real refinement must be an explicit operation with a compatible camera.
- **Other languages** can [check an adapter](../conformance/recipe-archive-v2/) with the same files and diagnostics as the Swift CLI.

### Client builds against 0.9.0

We compiled two public releases with their FujiKit pin changed to [0.9.0](https://github.com/maam00/fujikit/commit/cc8471837c66c251f49ab4578146e8756223d8c3). No app source edits were needed. These are local compile checks with Apple Swift 6.4.4. Neither app nor its tests were run. The checks establish source compatibility for the listed targets only. They imply no adoption or endorsement.

| Client snapshot | Original FujiKit pin | What compiled |
| --- | --- | --- |
| [Cassini 0.3.0](https://github.com/charlesbeaumont/cassini/tree/f9bd9322aaaa11f6f12e9b20e22bd51d2da7e8fd) | [0.2.4](https://github.com/charlesbeaumont/cassini/blob/v0.3.0/Package.resolved#L5-L11) | Mac app and test bundle with SwiftPM |
| [Koma 1.0.0](https://github.com/danielzmeow/Koma/tree/932bc21ac0452ea8af92e8f7309495e28d13fc91) | [7d1ceb5](https://github.com/danielzmeow/Koma/blob/v1.0.0/Koma.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved#L5-L11) | KomaMac, Koma for generic iOS and the iOS test target with code signing disabled |

### Exporting a saved look

This adapter type-checked against [Cassini’s CameraRecipe](https://github.com/charlesbeaumont/cassini/blob/v0.3.0/Sources/Cassini/Model/CameraRecipe.swift#L5-L25). Put it in the client module. It exports the fields in the saved model. Keep app-specific ISO and exposure reminders with the original record. If the saved model defaulted a missing field to Off or zero, the exported value reflects that default. Prefer [direct slot projection](RECIPE-ARCHIVE.md) for a new readback.

```swift
import Foundation
import FujiKit

extension CameraRecipe {
    func exportLook() throws -> Data {
        let priority: RecipeArchive.Priority
        switch extras.dRangePriority {
        case 0: priority = .off
        case 1: priority = .weak
        case 2: priority = .strong
        case 0x8000: priority = .auto
        default: throw CameraError.invalid("Unrecognized D-Range Priority.")
        }
        let look = try RecipeArchive(recipe: recipe, extras: .init(
            whiteBalance: extras.whitePriority == true ? .autoWhitePriority : nil,
            smoothSkin: extras.smoothSkin, dRangePriority: priority,
            monoWarmCool: extras.monoWarmCool, monoMagentaGreen: extras.monoMagentaGreen))
        return try look.encoded()
    }
}
```

On import, retain the original archive alongside any model that cannot represent every setting. An archive can contain Underwater, DR Auto or missing extras. Avoid replacing those states with a v1 fallback on save.

### Sharing a connection across tabs

[Koma’s camera service](https://github.com/danielzmeow/Koma/blob/v1.0.0/Koma/Services/FujiKit/CameraStudioService.swift#L229-L247) is a useful example of a client that keeps both a slot link and RAW converter. If adopting the session API, move ownership one workflow at a time.

1. Keep the app’s existing card-reader release callback. After it completes, create one idle session from a fresh transport. Do not wrap a client-owned open connection.
2. Keep backup, edit and readback together inside one `withSlots` call. Store the resulting snapshot and UI state. The link expires on return.
3. If an app [separates load and render](https://github.com/danielzmeow/Koma/blob/v1.0.0/Koma/Services/FujiKit/CameraStudioService.swift#L1004-L1049) across button presses, retain access to the original RAF locally. Once the user requests rendering, upload and render inside one `withRAW` closure. Do not assume that a previously uploaded RAF is still loaded after another tab takes a turn. See [StudioStarter](../examples/StudioStarter/Sources/StudioStarter/Studio.swift) for the simulated flow.
4. For a durable export, save and validate the bytes in `beforeCleanup`. For import, [close and hand off](SHARED-SESSION.md) before switching the camera to card-reader mode. Keep the original ownership model if other parts of the app still require long-lived clients on that connection.

## From 0.7.1 to 0.8.0

The public Swift API check against 0.7.1 passed. Review these behavioral changes in apps that provide a custom transport.

- Return an acknowledged, parseable `GetDeviceInfo` reply with a model and a confirmed two-byte D16E value of 6 for RAW sessions. An unknown mode now fails at connection, before a RAF can be sent. Reconnect after disconnect. Incomplete mock identities need updating.
- A camera that explicitly reports DeviceBusy can receive up to three retries for an idempotent RAW read. Uploads, profile writes, render triggers and deletes are never replayed. A missing required reply is still a failure.
- Use a dedicated transport per [batch](BATCH-RAW.md). Reserve a new output folder for each distinct preview or final run. Simulated JPEGs have separate names and cannot satisfy a real batch.
- [TetherProbe](TETHER.md) reports USB observations. No new tethered capture or slot write permission follows from any report. Existing applications need no capture or batch dependency.

## Earlier client snapshots

This guide covers changes visible between [Cassini’s 0.2.4 pin](https://github.com/charlesbeaumont/cassini/blob/v0.3.0/Package.resolved#L5-L11), [Koma’s pinned revision](https://github.com/danielzmeow/Koma/blob/75af34e0048333d6b9bdbcefb7cf7e347ca61e47/Koma.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved#L5-L11) and [FujiKit 0.7.1](https://github.com/maam00/fujikit/releases/tag/v0.7.1). That earlier comparison used public source and Swift API reports. See the separate [0.9.0 build checks](#client-builds-against-090) above. The examples below concern upgrading those snapshots, with no implication of faults in the released apps.

## Two fixture changes to make before testing

**USB custom slots.** After selecting a slot, FujiKit reads the selection back before it touches the contents. If your fake camera [stores the cursor on set](https://github.com/charlesbeaumont/cassini/blob/v0.3.0/Tests/CassiniTests/SlotTests.swift#L56-L63), add a read handler for `FujiProp.slot` (D18C). Return the stored cursor as a little-endian UInt16 with `PTPPack.u16(s.cursor)`. Start at C1. Simulate an ignored select by leaving the cursor unchanged. Verify the client stops before reading or writing the wrong slot. [See the trace and fault cases.](../conformance/)

**RAW conversion.** For a [successful full-size render](https://github.com/danielzmeow/Koma/blob/75af34e0048333d6b9bdbcefb7cf7e347ca61e47/KomaTests/USBSlotTests.swift#L42), use `FakeRawConvCamera.Config().renderBytes`. The default is a decodable 3888 × 2592 JPEG. Reserve `tinyJPEG(width:height:)` for metadata and [decode failure tests](../Tests/FujiKitTests/RawCleanupTests.swift). The default image is synthetic and gives no evidence of camera color.

## Check your app’s behavior

- **Imports** — Handle a missing `PhotoLibrarySource.model`. For model-specific filters, make the nil case explicit. Use the guarded transport directly. `ReadOnlyPTP.inner` was removed to preserve the read-only boundary.
- **Mocks** — Handle `MockCameraLink.Scenario.readOnlyFirmware` and `FujiSettingsFile.SlotField.Status.verified` in exhaustive switches. For synthetic PTP object info, remove the old `maxPartial:` argument. The current `thumbSize:` describes thumbnail bytes and has a different meaning.
- **Slots** — A growing SDK support list can widen an app’s write controls. Require both [verified firmware](../records/#use-the-usb-slot-catalog-in-an-app) and a model your own app supports. Keep the default slot-editing check on connection for slot operations. Use `requireSlotEditing: false` only for probes that don’t require slot editing. Review `allowDRStepDown` when translating dynamic range. Set `stopOnDrift: true` for a qualification restart check after a user-controlled pause.
- **Rendering** — Use the throwing `beforeCleanup` callback to validate and save final JPEG bytes before camera cleanup. Throw if persistence fails. Report unconfirmed cleanup separately. A missing required reply is a failure even if data arrived. See [FujiRawConverter](../Sources/FujiKit/RawConv/FujiRawConverter.swift).
- **Rebuilding** — New default arguments can preserve ordinary calls while changing method references and previously compiled symbols. Rebuild clients and review stored function references, especially `connect`, `writeSlot`, `render` and `restartCheck`.

## Compare revisions without connecting hardware

From a FujiKit clone with tags fetched, replace the example baseline with the revision in your app’s `Package.resolved`. The first command can exit nonzero on intentional historical changes. Inspect its diagnostics and rebuild your app with the proposed pin.

```sh
swift package diagnose-api-breaking-changes v0.7.1 --products FujiKit
swift test --package-path examples/SDKStarter
swift test --package-path examples/WirelessStarter
```

The API check only compares public Swift declarations. Run your own integration tests too. If a test exposes a regression, [report the versions and a synthetic reproduction](https://github.com/maam00/fujikit/issues/new?template=integration.yml).
