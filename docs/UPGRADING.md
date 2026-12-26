# Upgrading an existing FujiKit client

This guide covers changes visible between [Cassini’s 0.2.4 pin](https://github.com/charlesbeaumont/cassini/blob/v0.3.0/Package.resolved#L5-L11), [Koma’s pinned revision](https://github.com/danielzmeow/Koma/blob/75af34e0048333d6b9bdbcefb7cf7e347ca61e47/Koma.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved#L5-L11) and [FujiKit 0.7.1](https://github.com/maam00/fujikit/releases/tag/v0.7.1). We compared public source and Swift API reports. We did not build either app. The examples below concern upgrading those snapshots, with no implication of faults in the released apps.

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
