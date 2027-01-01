# Wi-Fi remote promotion, version 1

[Seven synthetic cases](vectors.json) cover the gallery-to-shooting switch and delayed property readback.
Run `node --test conformance/wifi-remote-promotion-v1/check.test.mjs` from the repository root with Node 22 or
newer. No camera, network, packages or real-time waits are needed.

Start each case with a fresh session. Replay `events` in order and compare the result with `want`. In
`get CODE HEX` the camera supplied the bytes. In `set CODE HEX` the client sent them and received OK.
Property codes are hexadecimal, values are bytes in wire order and `wait N` advances a fake clock by N ms.

| Input | Decision |
| --- | --- |
| `promotion` | Enter gallery (`DF01` = 20), refresh properties, read and echo `DF28`. Set `DF00` = 6 and `DF01` = 22, read and echo `DF2A`, then set `DF24` as in [Shutterline #78](https://github.com/ReVaas/shutterline/pull/78). Compare each echo byte for byte. |
| `props N` | N is the accumulated number of distinct live properties. A final count below 15 is limited. A high count needs the complete sequence. Reject changed or misplaced echoes. |
| `readback` | Start from the first read. After an immediate match, a return to the previous value on a read at least 300 ms later is a silent revert. An immediate match alone is unconfirmed. |

The 12 s delay is synthetic elapsed time during promotion. There is no mandatory sleep. The 15-property
threshold belongs to Shutterline. The independent readback cases model [Darkgrade #180](https://github.com/darkgrade/darkgrade/pull/180).
**Do not apply the Shutterline `DF24` step to Darkgrade's X100VI sequence.** See the
[protocol notes](../../docs/FUJIFILM-PROTOCOL.md#59-wi-fi-remote-promotion).

This replay checks order, values and decisions. It does not launch an access point, verify a camera or enable shooting.
