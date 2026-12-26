# Change one slot and undo it in Swift

Try a film simulation in **C7** and verify that all seven slots return to their original state. This standalone Swift package uses the public FujiKit library and a simulated X100VI. It never opens USB, Bluetooth or Wi-Fi.

## Run on a Mac

Use Swift 6 with macOS 15 or later. Run both commands from the FujiKit repository root.

```sh
swift run --package-path examples/SDKStarter FujiKitStarter
swift test --package-path examples/SDKStarter
```

Look for six unchanged slots and these final lines.

```text
  C7 "C7" -> "Street Chrome" (4 change(s)):
    name: C7 -> Street Chrome
    film_sim: Provia -> Classic Chrome
    grain: Off -> Weak Small
    shadow: 0 -> +1
Restored C7 from disk. All seven slots match the original bank.
```

[Demo.swift](Sources/FujiKitStarter/Demo.swift) connects, inspects the bank, prints the diff and disconnects on success or error. The automatic round trip accepts only a `MockCameraLink`. The tests also simulate a refusal, a disconnect, unverified firmware and failed backup checks.

## Use the same code in your app

In Xcode, add `https://github.com/maam00/fujikit.git` at version `0.4.0` and link the **FujiKit** library. For SwiftPM, use these entries in your package dependencies and target dependencies respectively.

```swift
.package(url: "https://github.com/maam00/fujikit.git", exact: "0.4.0")
```

```swift
.product(name: "FujiKit", package: "fujikit")
```

Copy [SlotTrial.swift](Sources/FujiKitStarter/SlotTrial.swift) into your app target. It imports only Foundation and FujiKit. Start with a mock, keep the trial and the verified bank in your app state, and let the user choose when to undo.

| App action | Swift call |
| --- | --- |
| Inspect a connected camera | `let bank = try await link.readSlots()` |
| Preview the change | `let trial = try SlotTrial(bank: bank, parent: privateFolder)` then display C7 and `trial.look` |
| Apply after approval | `let changed = try await trial.apply(to: link)` |
| Undo after separate approval | `try await trial.restore(on: link, expected: changed)` |
| End a session, including error paths | `await link.disconnect()` |

**Where the undo lives.** The demo prints a unique temporary folder containing synthetic data. For a real app, pass an existing private, persistent Application Support folder as `privateFolder`. The trial creates an owner-only subfolder and saves just the target slot plus the camera identity in each JSON file. Keep these files private. The sample holds the reviewed bank in memory, so an app supporting undo across launches must also persist and revalidate that state.

- `before-load.json` holds the original C7. The SDK calls `onBackup` before writing. The callback checks the reviewed slot, saves the fresh snapshot, synchronizes the file and reads it back. An error aborts that operation.
- `before-restore.json` captures the replacement C7 before undo. Restore reads the original from disk and checks both camera identity and slot contents. Each file is created once. Start a new trial for another change.

## Check what a recipe would leave out

[Cassini’s camera recipe adapter](https://github.com/charlesbeaumont/cassini/blob/main/Sources/Cassini/Model/CameraRecipe.swift)
keeps extra settings alongside a recipe. For a read-only preview, copy
[RecipeLossReport.swift](Sources/FujiKitStarter/RecipeLossReport.swift) into your target
and pass it a `SlotSnapshot` already in memory. The report works even when
`slot.recipe` is nil. It never connects to a camera, writes a file or includes slot names or raw bytes.

```swift
let report = RecipeLossReport(slot)
if case let .omitted(mode) = report.whiteBalance {
    print("Keep the original snapshot to preserve \(mode).")
}
```

Auto White Priority cannot be represented as Auto. Smooth Skin, D-Range Priority
and monochrome W/C and M/G have no portable fields. Active values appear as
`omitted`. Off and zero appear as `neutral`. A color simulation makes known
monochrome tint values `inactive`. Investigate `missing` and `unknown` readings before
exporting. An active D-Range Priority can also override DR, highlight and shadow.

These five checks cannot certify a complete recipe or a lossless restore. See the
[slot property map](../../docs/FUJIFILM-PROTOCOL.md) for model and evidence limits.
Run just the synthetic report tests with the following command.

```sh
swift test --package-path examples/SDKStarter --filter RecipeLossReportTests
```

## Connecting a real camera

Only create `CameraLink.usb()` on the main actor after the user requests a connection. Select **USB RAW CONV./BACKUP RESTORE** on the camera. Reading slots moves the USB edit cursor. Check [model and firmware support](../../docs/COMPATIBILITY.md) and preserve the SDK's write checks. Keep a separate full slot backup before the first trial. The two C7 files cover readable slot properties only.

Use one action at a time. Show the target and recipe before asking for approval. The example protects C1–C6, checks the write report, reads back the bank and compares the restored slots exactly. A partial report, cancellation or disconnect can leave a change in place. Stop, retain the files and inspect the camera before any further write. A mock run cannot verify hardware compatibility or persistence after a restart.
