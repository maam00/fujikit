# Conformance trace for `fuji qualify-usb`

[`qualify-usb.trace.json`](qualify-usb.trace.json) is every `GetDevicePropValue` and `SetDevicePropValue` FujiKit sends during a qualification run, in order, for twelve scenarios against a simulated camera. If you port the qualification flow to another language or transport, run your port against the same simulated camera and compare. A port that sends the same commands and reaches the same outcomes produces records we can read the same way as our own.

A test in this repo (`ConformanceTraceTests`) regenerates the file and fails when the code and the file disagree, so the file is always what the current code sends.

This checks the command sequence against a simulated camera. It says nothing about how a real body answers.

## The file

```
format      "fujikit.qualify-usb.conformance.v1"
scenarios[] name, about, feature, full (run with --full), camera, initial_slots, phases[]
  camera        model, firmware, serial, and how the simulated camera behaves (below)
  initial_slots { "1": { "d18d": "<hex>", "d18e": "<hex>", … }, … }   property code → little-endian bytes
  phases[]      phase ("run", "restart-check-1", "restart-check-2"), commands[], outcome or refused, slots_after
    commands[]  "get d18d" or "set d18c 0700"   (property code, then the bytes sent)
    outcome     result, target (the slot written, "C7"), the four check results, and coverage counts with --full
    refused     true when the run stops before any command; message is FujiKit's wording and not part of the contract
```

`feature` says what a scenario exercises. `core` is the bar itself: a port should match all of these. `model-gate`, `slot-count` and `full` cover behaviour a port may not have.

Each phase starts a new session on the same simulated camera, as a real run does (the camera is switched off and on between the two restart checks).

## The simulated camera

- `GetDeviceInfo` reports the scenario's model, firmware and serial, and advertises properties `D16E` and `D18C`–`D1A5`.
- Slots hold `D18D` (name) and `D18E`–`D1A4`. A `get` returns the selected slot's bytes, or "not supported" when the slot has no value for that property. `D16E` reads `0600`.
- `set D18C n` selects slot `n` in the range 1 through `slot_count`. `get D18C` reads the actual selection as a little-endian 16-bit integer. The cursor starts at C1. A refused select leaves it in place. An ignored select returns OK and leaves it in place.
- Every other `set` is checked in this order:
  1. `disconnect_on_write`: when this is the Nth `set` of the scenario (counting selects), the connection drops: the transport throws.
  2. `reject_props`, `reject_values`: the camera refuses the property, or that exact value of it.
  3. `reject_color_in_monochrome`: `D19F` is refused while the selected slot's `D192` is a monochrome simulation (codes 6–10 and 12–15).
  4. `ignore_writes`: the camera answers OK and keeps its old value.
  5. `empty_name_is_one_null`: a `set D18D 00` (an empty name) is stored as `010000`, one null character. Real bodies report a slot nobody has named this way (seen on an X-E5 with firmware 1.12 and an X100VI with 1.31). It is still an empty name.
  6. Otherwise the bytes are stored in the selected slot.
- Timing is not part of the trace. Against a real camera FujiKit waits 100 ms after a select and 20 ms before each property write.

## Running a port against it

Run the [adapter tests](examples/filmkit-studio.test.mjs) from the repository root with Node 22 or newer. They replay all twelve scenarios through a synthetic caller and introduce errors to test the comparisons. They require no npm packages, external checkout or connected camera.

```sh
node --test conformance/examples/filmkit-studio.test.mjs
```

The [runner](examples/filmkit-studio.mjs) also accepts a local port. Only use a module you have reviewed and trust. Node executes the module with your user permissions. The runner supplies simulated camera I/O. Change the sections marked `PORT` to adapt another implementation.

```sh
node --experimental-strip-types conformance/examples/filmkit-studio.mjs /path/to/filmkit/src/ptp/usb-qualify.ts
```

The runner compares the first differing command in each phase, refusal, target slot, result, four checks and final slot bytes. It forwards `full` to the initial run and compares the coverage result and totals on every phase. In the full scenario the reference expects 38 passed, one failed and one skipped. The simulated camera deliberately rejects Reala Ace.

- Exit 0 means all nine required core scenarios matched. Read any `diff` lines for optional model, slot-count or full-coverage differences.
- Exit 1 means at least one core scenario differed. A correct final image of the slots cannot excuse missing safety checks.
- Exit 2 indicates a setup or trace error. An optional second argument selects another v1 trace. It must retain all required core cases and phases.

**Known difference.** The [FilmKit source at 8426c92](https://github.com/stefanovazzocell/filmkit/blob/8426c92dbc25104423f55f41abb53109a3b23f87/src/ptp/usb-qualify.ts#L646-L680) reads the slot name directly after selection. The current Swift trace expects `get d18c` before `get d18d` to check which slot was selected. The adapter reports that difference. A successful synthetic test only verifies the runner. It does not certify FilmKit or qualify a camera.

## Changing the flow

A change to what `qualify-usb` sends changes this file. Regenerate it and commit it with the change:

```sh
FUJIKIT_WRITE_CONFORMANCE=1 swift test --filter ConformanceTrace
```

## Executable safety contract

[The v1 contract](safety-contract.v1.json) specifies outcomes independently of the trace. Run it with `swift test --filter SafetyContractTests`. The runner observes the simulated transport’s command history and slot storage separately from the driver’s reports. Mutation tests exercise broken drivers. None of these tests qualifies hardware.

For Rust, TypeScript or WebUSB, decode each scenario, start a fresh simulated X100VI 1.32 with C1 selected and seven slots named C1–C7 (Provia, DR100, Grain Off, Auto WB, neutral tones). Apply any film simulation overrides. Record every attempted command, including calls after a disconnect. Use decimal property and operation IDs from the file and little-endian 16-bit values.

- For each placement use “Probe” (Classic Chrome, Highlight +1, other settings as above). A load must use the ordinary protected-slot, firmware and backup gates. A direct write starts with a known base. A failing sink throws on persistence. Ignored writes return OK without storing or moving the cursor. Count all sets from one, including cursor and name. Disconnect on the indicated set before storing it.
- For restart, run qualification and its first restart check, mutate the specified slot across a power cycle, then run the second check. C7 must still hold the qualification look before that check. Require a failed qualification.
- For import, try SetDevicePropValue on D19D (+1), DeleteObject and FormatStore. For GATT, attempt both write forms on RESTORE_REQUEST (f1897eb9-a9aa-40f0-8ce6-2fa7915bc459, bytes 01 00). Require individual refusals and zero calls to the underlying transport.
- Check the specific firmware and protected-slot refusal reasons. For a lying cursor, require a D18C set followed by a contradictory D18C read. When the sink fails, require the callback to receive the original target snapshot and propagate the injected error with zero content writes.
- In the disconnect case, verify the target received the film simulation before the disconnect. Reject any subsequent command or reopen. In the silent-drop case, require the actual load callback verdict, a non-clean write report, a D19D set to 10 and a later read on that slot matching the unchanged storage.
- For confirmed writes, check the requested contents and the rest of the simulated bank independently of the report. Grain Off must be written as 1 and verified by reading D195. Only 1, 6 and 7 are equivalent. A simulated read override can disagree with storage. Require the corresponding mismatch for a non-equivalent grain value.

Swift clients can use `FaultInjectingPTPTransport` directly and `SafetyContract.shrink` to minimize a failure. The reducer checks the original failure before replacing the label, rejects invalid candidates and keeps the same failed obligations. Keep hardware serials and backup data out of reports.
