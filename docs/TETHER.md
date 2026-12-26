# Rehearse one tethered frame

Use a simulated camera to test how an app handles focus failure, a lost shutter reply and incomplete transfers. The rehearsal runs entirely on the Mac. **FujiKit has no physical shutter release in this workflow.**

```sh
fuji shoot --rehearse --dest ./frames
fuji shoot --rehearse --dest ./frames --json
```

Each run creates a fresh `REHEARSAL-<UUID>` directory. The two files share the stem `REHEARSAL`. The JPEG is a decodable grayscale fixture. The RAF contains a synthetic header and filler, with no sensor image. Without `--dest`, the output goes under the system temporary directory. The JSON receipt includes `rehearsal`, `frames`, `existingObjects` and a `files` array with local paths and byte counts. Review paths before sharing.

Running `fuji shoot` alone fails. Settings overrides, deletion and live capture options are unavailable.

## Inspect a connected camera separately

`fuji shoot --inspect [--json]` uses a real USB connection for a read-only capability check. Run it separately from rehearsal. It never presses the shutter or changes camera settings. An advertised capability alone cannot establish whether a particular firmware focuses, captures and transfers files correctly.

The [GFX100S manual](https://fujifilm-dsc.com/en/manual/gfx100s/menu_setup/connection_setting/) lists USB tether shooting modes. The [X100VI manual](https://app.fujifilm-dsc.com/en-int/manual/x100vi/connections/network_usb_menu/index.html) lists card reader, webcam and RAW conversion/backup modes without a USB tether shooting option. A camera that can develop an existing RAF may have no USB remote shutter.

## Build an offline integration test

From the repository root, run `swift test -j 3 --filter TetherTests`. To try the CLI from source, use `swift run fuji shoot --rehearse --json`.

The [Swift entry point](../Sources/FujiKit/Tether/FujiTether.swift) takes only a [FakeTetherCamera](../Sources/FujiKit/Tether/FakeTetherCamera.swift). It cannot accept an ImageCapture transport. Each fake is single-use, including after cancellation or an unconfirmed release.

```swift
import Foundation
import FujiKit

func exerciseCapture(in folder: URL) async throws {
    let frame = try await FujiTether.rehearse(into: folder) { stage in
        print(stage.rawValue)
    }
    for file in frame.saved { print(file.url.lastPathComponent, file.bytes) }

    let camera = FakeTetherCamera(scenario: .releaseReplyLost)
    do {
        _ = try await FujiTether.rehearse(into: folder, using: camera)
    } catch TetherError.releaseUnconfirmed {
        // The simulated shutter fired even though the acknowledgment was lost.
        let count = await camera.framesShot
        print("Simulated frames", count)
    }
}
```

| [Test scenario](../Tests/FujiKitTests/TetherTests.swift) | Expected behavior |
| --- | --- |
| Missing mode, wrong mode, unsupported body or malformed baseline | Stop before requesting control. |
| Focus fails or stalls | Release the half press and return control. |
| Busy or missing shutter acknowledgment | Report uncertainty. Never repeat the full press. |
| Second file delayed | Poll the object list until the new pair is stable. |
| Missing file, unexpected object, changing baseline, truncated or undecodable data | Publish no pair. |
| Successful transfer | Flush and read back both files, then move the staged directory into place. Never delete a camera object. |

The simulator exchanges PTP datasets in memory. It checks mode D16E, priority D207 and the object list before a simulated half press. It sets D208 and uses InitiateCapture for each press, requires D209 focus confirmation, and identifies new handles with GetObjectHandles. The live-view handle and existing objects are excluded. Bounded polls stand in for elapsed time. The fixture expects one specific RAF/JPEG pair. A real camera could produce different names, formats, counts and focus states.

## Evidence and limits

Adapted from [kostanye/fujikit at d16c8a0](https://github.com/kostanye/fujikit/tree/d16c8a081722bcfc83a233f7d3c8681ff78f3d7b/Sources/FujiKit/Tether) under the [MIT license](https://github.com/kostanye/fujikit/blob/d16c8a081722bcfc83a233f7d3c8681ff78f3d7b/LICENSE), copyright 2026 Dial In contributors. The fork describes a GFX100S 2.13 test. Its protocol notes cite libgphoto2. This port retains the simulated sequence, object checks and verified file handoff. It excludes the fork's hardware transport, automatic deletion and exposure or recipe overrides.

No physical capture has been qualified here. Future hardware work needs separate, model-specific evidence for release acknowledgment, manual focus, interrupted transfers, shutter cancellation, restoring control and distinguishing card objects from temporary files. A successful rehearsal changes no compatibility records.
