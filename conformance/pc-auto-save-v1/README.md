# PC AUTO SAVE, version 1

[Twelve synthetic cases](vectors.json) cover version negotiation, read-only file access and refusals during
wireless import. Run `node --test conformance/pc-auto-save-v1/check.test.mjs` from the repository root with
Node 22 or newer. No camera, network or npm packages are needed.

Start each case with a fresh session after LAN discovery. Compare every outcome with `want`. Codes are hexadecimal,
property payloads are bytes in wire order and counts are decimal. `forwarded` counts commands that reach the
simulated transport, including commands the camera refuses.

| Input | Decision |
| --- | --- |
| `D212 DF00 3` | The camera offered PC AUTO SAVE. This input is a decoded event and does not count as a forwarded command. |
| `1016 DF01 HEX RESULT` | Request client state 3. Only an explicit `201C` refusal allows 5 in this fixture. Stop on timeout. `clientState` stays 0 until acceptance (`2001`). |
| `1015 DF23 HEX`, `1016 DF23 HEX` | Read the version and echo exactly the returned bytes. The values in these cases are examples. |
| `1016 D227 0100`, `1008`, `101B`, `1016 D227 0000` | Request exact sizes, read object info, read one or more parts, reset the size switch. Handle, offset and length are omitted. |
| `firewall` | Start each attempt independently after the first part of the successful state-3 case. Count only the attempted command. Reject it before transport. |
| `response` | A gallery refusal for an unlisted RAF and a refusal for a listed object during a copy have different recovery paths. `200F` alone cannot establish power loss. `2009` means invalid handle. |

The only property writes in the replay negotiate this session. File and camera-setting writes, deletion,
formatting and unknown commands are outside the allowlist. A complete replay says nothing about discovery,
registration, file integrity or support on a particular camera. See the
[protocol notes](../../docs/FUJIFILM-PROTOCOL.md#510-pc-auto-save-over-wi-fi) for sources and hardware limits.
