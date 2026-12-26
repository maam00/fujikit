# Recover a wireless camera import in Swift

Run an import that loses its connection halfway through a JPEG. Watch the Swift SDK resume the file, then reopen the library and check that the camera sends no duplicate file data.

From the FujiKit repository root on macOS 15+ with Swift 6, run both commands.

```sh
swift run --package-path examples/WirelessStarter FujiWirelessStarter
swift test --package-path examples/WirelessStarter
```

The package links the local **FujiKit** library and uses only its public APIs. Both the client and the simulated camera use TCP on `127.0.0.1` with an ephemeral port. The demo removes its private temporary folder on exit. It never joins a network, opens Bluetooth or USB, or reads your photos.

Expected output

```text
Loopback only. Importing one synthetic JPEG with a simulated disconnect.
Resumed at byte 1048576. Verified all 2501493 bytes.
Reopened the library. Skipped 1 existing file with no new download.
```

## Reuse the import in your app

Copy [WirelessImport.swift](Sources/FujiWirelessStarter/WirelessImport.swift) into a target linked with FujiKit. Keep [Loopback.swift](Sources/FujiWirelessStarter/Loopback.swift) and [Demo.swift](Sources/FujiWirelessStarter/Demo.swift) in your test environment. The simulator uses a single immediate retry and a fixed date for repeatability. Use the SDK's normal timing and the photographer's chosen date range on hardware.

1. Once the app has joined the camera network, give `WirelessImport.run` a fresh `FujiWifiCamera`, an app-private persistent folder and `ImportOptions`. Use a separate library per camera or card to avoid mixing partial downloads. Pass your registered client name in `FujiPTPIPTransport.Config`. Forward the camera's `prompt` callback to the UI so the photographer knows when to press MENU/OK.
2. Observe `ImportEvent` for progress. The SDK handles gallery setup, read-only transfer commands, reconnects and file staging. The wrapper closes the session on completion, cancellation and thrown errors. Run one import at a time and wait for cleanup before starting another.
3. Check `summary.interrupted` and `summary.failures` even when the call returns normally. Offer a retry against the same camera, card and library. Keep the library's `.incoming` folder and manifests intact. Cancellation can leave completed files and a resumable partial file.
4. Distinguish originals from smaller camera copies. A complete JPEG can still be resized. Inspect each manifest entry's `listedSize` and `size` before labeling a file as original. The demo can compare every byte because it created the synthetic source. A duplicate match in the library is based on metadata.

The [tests](Tests/FujiWirelessStarterTests/WirelessTests.swift) also exhaust retries and start a new session, reject a wrong responder before opening a gallery, and cancel on the first progress event. For a real app using these APIs, see Koma's [transfer service](https://github.com/danielzmeow/Koma/blob/75af34e0048333d6b9bdbcefb7cf7e347ca61e47/Koma/Services/FujiKit/PhotoTransferService.swift#L868) and [wireless tests](https://github.com/danielzmeow/Koma/blob/75af34e0048333d6b9bdbcefb7cf7e347ca61e47/KomaTests/WirelessTests.swift#L320).

## iPhone integration checklist

- Link the FujiKit library in your iOS 18+ target. Explain camera access with [NSLocalNetworkUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nslocalnetworkusagedescription). For Bluetooth wake, also provide [NSBluetoothAlwaysUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsbluetoothalwaysusagedescription) and use `FujiWifiWake.run` over a registered link. Keep credentials and logs private.
- For an app-managed join, enable [Hotspot Configuration](https://developer.apple.com/documentation/networkextension/nehotspotconfigurationmanager) and call `HotspotWifiJoiner.join` in the foreground. Enable **Access Wi-Fi Information** to let iOS supply the current network when [eligible](https://developer.apple.com/documentation/networkextension/nehotspotnetwork/fetchcurrent%28completionhandler%3A%29). A matching IP prefix alone is unreliable, as the [X-T30 II report](https://github.com/maam00/fujikit/issues/39) shows.
- After closing the gallery, call `HotspotWifiJoiner.leave` for a successful join your app owns, including after cancellation or failure. Leave a manually joined network under the user's control.
- On a physical phone and camera, check permission denial, MENU/OK, a dropped connection, cancellation during the join prompt, immediate retry and return to normal connectivity. Loopback cannot validate those system prompts, radio behavior or model support. See [wireless import](../../docs/IMPORT.md) and [compatibility](../../docs/COMPATIBILITY.md).
