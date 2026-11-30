# Camera & Photo Safety Architecture

Writing to a camera over reverse-engineered protocols carries real risk if a library cuts corners. FujiKit enforces safety boundaries in the Swift type system and runtime guards rather than relying on documentation warnings.

## 1. Photos Are Strictly Read-Only (`ReadOnlyPTP`)

Every USB and Wi-Fi photo import transport wraps its underlying PTP connection in [`ReadOnlyPTP.swift`](../Sources/FujiKit/Import/ReadOnlyPTP.swift):

- Only an explicit allowlist of read opcodes (`GetDeviceInfo`, `GetStorageIDs`, `GetObjectHandles`, `GetObjectInfo`, `GetObject`, `GetPartialObject`, `GetThumb`, property reads, and gallery session switches `D226`, `D227`, `D22E`, `DF01`, `DF28`) can cross the wire.
- `DeleteObject`, `FormatStore`, `SendObject`, `SendObjectInfo`, `MoveObject`, `CopyObject`, and any unknown write opcode throw **before a single byte is transmitted**.
- Local imports in [`ImportLibrary.swift`](../Sources/FujiKit/Import/ImportLibrary.swift) never overwrite existing files (`DSCF0001_2.JPG`) and quarantine corrupt partial downloads rather than silently replacing them.

## 2. Mandatory Fresh Backup Before Any Slot Write

Before writing any custom slot (`C1`–`C7`), `FujiCamera` reads all seven slots and persists a backup:

- If reading any slot fails, the write aborts before touching the camera.
- Protected slots configured by the caller are rejected before connecting.
- After writing a target slot, every written property is read back and compared byte-for-byte (with the documented `Grain Off` hardware exception where writing `1` reads back `6` or `7`).
- Protected slots are re-read afterward to confirm zero unintended mutation.

## 3. Byte-Level `RestoreGuard` for `.dat` Settings Files

Full settings-file restores (`FUJIFILMX-BACKUP`) replace every setting on the camera. To prevent silent clobbering or corruption, [`RestoreGuard.swift`](../Sources/FujiKit/SlotWrite/RestoreGuard.swift) enforces:

- **Same camera only:** Header magic (`FUJIFILMX-BACKUP`), version (`0100`), model, firmware layout, and body identity must match a fresh backup taken on the same session.
- **Exact byte diffing:** Every byte outside the chosen slot record(s) and the 16-bit checksum at `0x108` must be identical to the fresh backup, or the upload is refused before anything is sent.
- **Production BLE gate:** `BLESlotWriter.wirelessWritesValidated` remains `false` until modified Bluetooth settings-file writes pass full power-cycle persistence and recovery verification on hardware. Experimental single-slot lab trials require explicit opt-in flags (`--lab-single-slot-trial --i-understand-this-is-experimental`).

## 4. Refusal of High-Risk BLE Characteristics

[`FujiBLE.swift`](../Sources/FujiKit/BLE/FujiBLE.swift) and [`ReadOnlyGATT.swift`](../Sources/FujiKit/BLE/ReadOnlyGATT.swift) refuse writes to firmware update, power control, movie record, log transfer, and proprietary app-identity (`8b5ecf55-…`) characteristics. FujiKit always identifies itself honestly via the standard client name characteristic.
