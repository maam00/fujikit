# X100VI settings file: the candidate map (draft)

Status: **draft, 2026-12-03.** A working document for labelling the rest of the settings file
(`FUJIFILMX-BACKUP`, 70,524 bytes, [FUJIFILM-PROTOCOL.md](FUJIFILM-PROTOCOL.md) section 4). Everything here was
derived offline from files of one X100VI (firmware 1.10 and 1.31) and from the X-T5 map of the helios project
(`CITED helios (MIT)`, KyleOndy/dotfiles `nix/pkgs/helios`, `FUJI_BLOB_FORMAT.md`; facts ported, no code). No real
file, serial, slot name or byte dump is reproduced here; observations are given in general terms.

The same map as data: `Sources/FujiKit/SettingsFile/SettingsMap.swift`. Two offline, read-only commands use it:

```sh
fuji settings-map  file.dat                # C1–C7 decoded through every row below, and every floating candidate
fuji settings-diff before.dat after.dat    # every changed byte, grouped and named (section 4)
```

Status words:

| Word | Meaning |
|---|---|
| `VERIFIED-HW` | A controlled change on a real X100VI moved exactly this byte, or USB read-back matched it value for value |
| `CONSISTENT` | Decodes to legal values and agrees with independent evidence, but was never isolated by a one-setting change |
| `HYPOTHESIS` | An X-T5 offset plus a shift, or a pattern in our captures. Legal values, nothing more |
| `IMPLAUSIBLE` | The X-T5 offset plus the nearest pinned shift lands on bytes that cannot be this field: the shift is wrong there |

## Contents

1. [Geometry and shifts](#1-geometry-and-shifts)
2. [The slot record](#2-the-slot-record)
3. [Outside the slot records](#3-outside-the-slot-records)
4. [The diff tool and how to label a setting](#4-the-diff-tool-and-how-to-label-a-setting)
5. [Design note: a plan that describes a whole slot](#5-design-note-a-plan-that-describes-a-whole-slot)
6. [Labelling checklist](#6-labelling-checklist)
7. [Could a script check a setting by itself?](#7-could-a-script-check-a-setting-by-itself)

---

## 1. Geometry and shifts

Offsets are relative to a slot's anchor (C1 = `0xF800`, stride `0x400`), as in FUJIFILM-PROTOCOL.md section 4.3.

**A record really starts `0x84` before its anchor** (`HYPOTHESIS`, from the shape of every capture): four identical
u32 values at −`0x84`…−`0x75`, then Kelvin at −`0x74`. A record is `0x400` long, so it ends at +`0x37C`, which is
exactly where the file ends inside C7. The tools therefore attribute `[anchor − 0x84, anchor + 0x37C)` to a slot.

One consequence for the helios map. helios lists "trailer flags" at +`0x3AE`…+`0x3D3` of slot N and notes that C7 has
none because the file ends first. Those bytes are −`0x52`…−`0x2D` of the *next* anchor, in the middle of that slot's
preamble, and one of them (+`0x3BF`) is the same byte helios lists as the next slot's AF+MF (−`0x41`). Our reading:
they belong to the slot of the anchor that follows them (`HYPOTHESIS`). This document gives them as negative offsets.

An X-T5 offset reaches the X100VI by a shift that changes along the record:

| X-T5 span | Shift | Pinned by | Evidence |
|---|---|---|---|
| −`0x74` (Kelvin) | 0 | Kelvin | `VERIFIED-HW 2026-10-09` |
| −`0x73`…−`0x19` | 0…+9, **not pinned** | | The preamble window of section 2.3 |
| −`0x18` (white balance)…+`0x29` | +9 | white balance, NR, clarity, image quality | `VERIFIED-HW 2026-10-09`, `VERIFIED-HW 2026-10-13` |
| +`0x4C`…+`0xEC` | +`0x18` | film simulation … grain, self-timer | `VERIFIED-HW 2026-10-09`; self-timer `VERIFIED-HW 2026-12-03` |
| +`0x103`…+`0x12E` | +`0x16`…+`0x1A`, **not pinned** | | The late window of section 2.3 |
| +`0x1CF` (name) | +`0x16` | name | `VERIFIED-HW 2026-10-09` |
| +`0x37C` (end) | 0 | end of file | helios reports that the X-T5 file also ends near +`0x37C` of C7 |

## 2. The slot record

### 2.1 Look fields and the name

Located by our own correlation against USB read-back (FUJIFILM-PROTOCOL.md section 4.3). Repeated here because the
diff tool labels them, with what 2026-12-03 added.

| Offset | Field | Encoding | Status | What 2026-12-03 added |
|---|---|---|---|---|
| −`0x74` | Kelvin | u16 | `VERIFIED-HW` | |
| −`0x0F` | White balance | byte, §4.4 | `VERIFIED-HW` | Auto Ambience Priority (`2`) and Fluorescent 3 (`7`) agree with a USB read-back taken minutes before a download |
| −`0x0D`…+`0x2A` | WB-shift table, 14 × `[red, 9, blue, 9]` | 9 − raw | Entries 0, 6, 7 `VERIFIED-HW`; 2, 11 agree with USB read-back; 8, 9, 10, 12 `CONSISTENT`; 1, 3, 4, 5, 13 `HYPOTHESIS` | After a USB run that wrote one test shift into one slot under every white balance in turn, that slot still holds the shift in entries 7–12 and neutral in entries 1, 3, 4, 5 and 13, the modes the run did not use |
| +`0x2B` | High ISO NR | raw − 4 | `VERIFIED-HW` (−4 only) | |
| +`0x2E` | Clarity | raw − 6 | `VERIFIED-HW` | |
| +`0x64` | Film simulation | byte, §4.4 | `VERIFIED-HW` | Classic Neg (`16`) and Eterna (`19`) agree with USB read-back |
| +`0x67` | Remembered Acros variant | film byte | `CONSISTENT` (ours) | Followed the last Acros-family simulation a slot held, like +`0x6A` does for Monochrome |
| +`0x6A` | Remembered Monochrome variant | film byte | `CONSISTENT` | |
| +`0x70` / +`0x72` | Mono magenta-green / warm-cool | raw − 18 | `HYPOTHESIS` | Neutral on every slot. +`0x71` and +`0x73` hold the same neutral value: possibly two pairs |
| +`0x74` | Dynamic range | `0` Auto, `1`–`3` | `VERIFIED-HW` | |
| +`0x76` | D-Range Priority | `4` Off, `3` Weak, `2` Strong, `0` Auto | Off `VERIFIED-HW` | |
| +`0x77` | Color | §4.3 table | `VERIFIED-HW` | +4 (`3`) agrees with USB read-back |
| +`0x79`, +`0x7B`, +`0x7D` | Sharpness, Highlight, Shadow | §4.3 | `VERIFIED-HW` | The bytes between them (+`0x7A`, +`0x7C`, +`0x7E`) hold one constant; helios marks two of them "move with edits" |
| +`0x7F`…+`0x82` | Color Chrome, CC FX Blue, grain strength, grain size | §4.3 | `VERIFIED-HW` | |
| +`0x83` | Smooth Skin | `0` Off, `1` Weak, `2` Strong | `HYPOTHESIS` | |
| +`0x1E5` | Name | 26 bytes ASCII | `VERIFIED-HW` | |
| +`0x1FF` | Post-name preset tag (X-T5 +`0x1E9`) | 4 bytes ASCII | `HYPOTHESIS` | Empty on every slot. On the X-T5 a stale tag must be cleared when renaming |

### 2.2 Behaviour fields with a pinned shift

Every helios field whose X-T5 offset lies inside a pinned span. "Legal" means every slot of the fw 1.31 captures
holds a value the field's table names.

| Offset | X-T5 | Field | Encoding | Status | What would confirm it |
|---|---|---|---|---|---|
| −`0x4B` | −`0x4C` | Image quality, RAW-mode companion | `0` JPEG only, `2` RAW+JPEG, `1` RAW only | `CONSISTENT`: the only byte in its shift window that holds `2` on seven RAW+JPEG slots | Set FINE (no RAW) on one slot: this byte and +`0x32` move together |
| +`0x2F` | +`0x26` | Image size | `0` L, `1` M, `2` S | `CONSISTENT` | Set M on one slot; USB `D18E` changes too |
| +`0x31` | +`0x28` | Aspect ratio | `1` 3:2, `2` 16:9, `3` 1:1 (4:3, 5:4 unknown) | `CONSISTENT` | Set 16:9 on one slot; USB `D18E` changes too |
| +`0x32` | +`0x29` | Image quality | `0` Fine, `1` Normal, `2` Fine+RAW, `3` Normal+RAW, `4` RAW | `2`, `3` `VERIFIED-HW 2026-10-13`, and an uploaded `3` → `2` changed USB `D18F` (`VERIFIED-HW 2026-12-03`); rest `HYPOTHESIS` | JPEG-only and RAW-only: one menu change each |
| +`0x84` | +`0x6C` | Focus area mode | `2` Single point, `3` Zone, `0` Wide/Tracking | `HYPOTHESIS`; legal. A byte at −`0x4A` differed on exactly the one slot that read Wide/Tracking, in every capture: possibly a paired flag | Set SINGLE POINT on one slot |
| +`0x88` | +`0x70` | Focus area mode ALL flag | `1` ALL | `HYPOTHESIS` | Set ALL on one slot: +`0x84` → `0`, +`0x88` → `1` |
| +`0x9C` | +`0x84` | Sports finder mode | direction unknown even on the X-T5 | `HYPOTHESIS` | Toggle it on one slot |
| +`0x9D` | +`0x85` | Pre-shot ES | direction unknown | `HYPOTHESIS` | Toggle it on one slot |
| +`0x9E` | +`0x86` | **Self-timer** | `0` Off, `1` 2 s, `2` 10 s | `VERIFIED-HW 2026-12-03`: set in the menu on two slots, exactly these two bytes moved; an uploaded `0` read back | Done |
| +`0xA0` | +`0x88` | Save self-timer setting | direction unknown | `HYPOTHESIS` | Toggle it on one slot |
| +`0xA1` | +`0x89` | Self-timer lamp | direction unknown | `HYPOTHESIS` | Toggle it on one slot |
| +`0xA2` | +`0x8A` | Pre-AF | `0` On, `1` Off | `HYPOTHESIS`; Off everywhere | Set PRE-AF ON on one slot |
| +`0xA3` | +`0x8B` | Release/focus priority AF-S | `0` Release, `1` Focus | `HYPOTHESIS`; legal | Change AF-S PRIORITY SELECTION on one slot |
| +`0xA4` | +`0x8C` | Release/focus priority AF-C | `0` Release, `1` Focus | `HYPOTHESIS`; legal | Change AF-C PRIORITY SELECTION on one slot |
| +`0xAA`…+`0xAC` | +`0x92` | AUTO ISO 1–3 default sensitivity | index 0 = 12800 … 20 = 125, in 1/3 stops | `HYPOTHESIS`; legal, and the same nine values sit in the current-settings block (section 3.3) | Set AUTO1 DEFAULT SENSITIVITY to 400 on one slot: +`0xAA` → `15` |
| +`0xAD`…+`0xAF` | +`0x95` | AUTO ISO 1–3 maximum sensitivity | 12800 >> index | `HYPOTHESIS`; legal | Set AUTO2 MAX. SENSITIVITY to 1600: +`0xAE` → `3` |
| +`0xB0`…+`0xB2` | +`0x98` | AUTO ISO 1–3 minimum shutter | helios' measured X-T5 positions: `4` 1/500, `7` 1/250, `8` 1/200, `10` 1/125, `13` 1/60, `15` 1/30, `16` 1/15, `17` 1/8, `18` 1/4, `20` 1 s, `26` AUTO | `HYPOTHESIS`; legal; the X100VI ladder may differ | Set AUTO3 MIN. SHUTTER SPEED to 1/250: +`0xB2` → `7` |
| +`0xB7` | +`0x9F` | Interlock spot AE & focus area | `1` On | `HYPOTHESIS`; On everywhere | Set it OFF on one slot |
| +`0x100` | +`0xE8` | Interval priority mode | direction unknown | `HYPOTHESIS` | Toggle it on one slot |
| +`0x101` | +`0xE9` | RAW recording | `0` Uncompressed, `1` Lossless, `2` Compressed | `HYPOTHESIS`; legal. At the name's shift (+`0x16`) the same pair would instead read Uncompressed and HEIF, so one of the two is needed | Set UNCOMPRESSED on one slot, or look at one test RAF |
| +`0x103` | +`0xEB` | JPEG/HEIF | `0` JPEG, `1` HEIF | `HYPOTHESIS` | Set HEIF on one slot, or look at the file type of one test shot |
| +`0x104` | +`0xEC` | Flicker reduction | `0` First frame, `1` All frames | `HYPOTHESIS` | Change it on one slot |
| +`0x33`, +`0x7C`, +`0x7E`, +`0xA8` | +`0x2A`, +`0x64`, +`0x66`, +`0x90` | helios: "move with edits", not decoded | | Unknown on both bodies | |

Not per slot on the X-T5 (helios; untested here): color space, AF illuminator, wrap focus point, MF assist, IS mode,
focus check, touch screen mode, drive mode, interval timer shooting.

### 2.3 Floating fields: where the X-T5 shift does not hold

**Late window (X-T5 +`0x103`…+`0x12E`).** The shift before it is +`0x18` and after it +`0x16`. Decoded at either
plain shift, part of this block is `IMPLAUSIBLE` on this body:

| X-T5 | Field | X-T5 encoding | What the fw 1.31 captures show |
|---|---|---|---|
| +`0x103`, +`0x10C` | Detection selector (two bytes): face/eye `(1,1)`, subject `(0,0)`, off `(0,1)` | | At +`0x16`…+`0x19` the first selector lands in a run of four equal bytes that are not flags: `IMPLAUSIBLE`. Its only legal offset is +`0x11D` (shift +`0x1A`). +`0x11D` held a flag that differed on one slot and +`0x124` a flag set on every slot, which fits the X-T5 truth table (face/eye on six slots, off on one) if the X100VI pair sits 7 bytes apart instead of 9 (`HYPOTHESIS`) |
| +`0x106` | Eye detection submode | `0` Auto, `1` Right, `2` Left, `3` Off | Legal at +`0x11D`…+`0x120`. +`0x121`, one byte past the window, differed on one slot (the slot whose selector read off) |
| +`0x109` | Subject detection type | `0` Animal … `5` Train | Legal at +`0x11F`…+`0x123`. +`0x127`, past the window, held three different values across slots, all within a subject type's range |
| +`0x10F` | AF point display | `1` On, `0` Off | Legal at +`0x125`…+`0x127` only |
| +`0x110` | Number of focus points | `0` 117, `1` 425 | Legal at +`0x126`, +`0x127` only |
| +`0x111` | AF-C custom settings | `0`–`4` | The X100VI may not store it |
| +`0x12B` | Instant AF setting | `0` AF-S, `1` AF-C | Legal at +`0x141` (which differed on one slot) and +`0x143` |
| +`0x12D` | Depth-of-field scale | direction unknown | Legal at +`0x143`, +`0x146`, +`0x147` |
| +`0x12E` | Shutter type | `0` Mechanical, `1` Electronic, `2` Mechanical+Electronic (X-T5 `3`–`5` are front-curtain modes this leaf-shutter body lacks) | At +`0x16` (+`0x144`) some slots hold a value outside the table: `IMPLAUSIBLE`. At +`0x17` (+`0x145`) every slot reads Mechanical+Electronic: the best candidate (`HYPOTHESIS`) |

Other bytes in this window that varied between slots or over time and have no X-T5 counterpart: +`0x112`…+`0x11C`
(two runs of equal bytes; the current-settings block holds the same pattern with values that moved between
captures: a focus-area position is one explanation), +`0x134`, +`0x144`. The cluster is evidently not a shifted copy of the X-T5's: each field needs its own one-setting diff.

**Preamble window (X-T5 −`0x52`…−`0x2D`, shift 0…+9).** One byte is placed (the RAW companion at −`0x4B`, shift +1).
The rest have several legal offsets each (`fuji settings-map` lists them):

| X-T5 | Field | Encoding | Note |
|---|---|---|---|
| −`0x52` (+`0x3AE`) | Unidentified flag | | A byte at −`0x52` varies between slots |
| −`0x4E` (+`0x3B2`) | Face/eye detection flag | | |
| −`0x4D` (+`0x3B3`) | Pre-AF flag | | helios does not write it |
| −`0x4B` (+`0x3B5`) | AF point display flag | `0` On, `1` Off (opposite its body byte) | Must be at −`0x4A` or later; −`0x4A` is the byte that tracked focus area mode |
| −`0x49` (+`0x3B7`) | Lens modulation optimizer | `0` On, `1` Off | USB `D1A3` reports the same setting per slot, so a property write can place it |
| −`0x48` | Long exposure NR | `0` On, `1` Off | |
| −`0x47` (+`0x3B9`) | D-Range Priority flag | `1` for Strong and Auto | |
| −`0x43` (+`0x3BD`) | Unidentified flag | | |
| −`0x41` | AF+MF (and helios' subject-detection flag +`0x3BF`: the same byte) | `1` On | |
| −`0x2D` (+`0x3D3`) | Depth-of-field scale flag | | |

Preamble bytes that varied between slots in every capture and are unlabelled: −`0x52`, −`0x4A`, −`0x3A`, −`0x24`.

### 2.4 What is unexplained in a record

Of the 1,024 bytes of a record about 135 have a label (56 of them the WB-shift table, 26 the name). In the fw 1.31
captures a record has about 310 non-zero bytes, of which about 100 are labelled. The larger unexplained pieces:

| Span | Size | What it looks like |
|---|---|---|
| −`0x84`…−`0x75` | 16 | Four identical u32: a record header |
| −`0x72`…−`0x10` | 99 | A second u16 beside Kelvin, four more equal u16, then single-byte settings: the preamble window above is inside it |
| +`0x33`…+`0x63` | 49 | Single-byte settings, the same on every slot; no X-T5 field maps here |
| +`0x85`…+`0x9B` | 23 | Follows focus area mode. Five of these bytes differed between slots until 2026-12-03: focus-area state (zone size, point position) is one explanation |
| +`0xB8`…+`0xFF` | 72 | A 56-byte run shaped like the WB-shift table at neutral, then seven equal bytes |
| +`0x105`…+`0x148` | 68 | The late window |
| +`0x149`…+`0x1E4`, +`0x203`…+`0x37B` | 533 | Zero on every slot |

## 3. Outside the slot records

### 3.1 What helios maps globally, on this body

| X-T5 (helios) | X100VI | Status | Evidence |
|---|---|---|---|
| Header: magic `0x00`, version `0x10`, model `0x14`, serial `0x34`, payload start `0x98`, length `0xA0` | Same | `VERIFIED-HW` | §4.1. Two characters of the identity string differ between the fw 1.10 and fw 1.31 captures of one body, so it is not only a serial |
| Checksum, u32 at `0xE8` | `0x108` (+`0x20`) | `VERIFIED-HW 2026-12-03` for incremental edits inside slot records | §4.6; the USB restores of 2026-12-03 (edited files accepted on fw 1.31, not yet written up in FUJIFILM-PROTOCOL.md) |
| "Constant `0x0243`" at `0xE4` | `0x104` (+`0x20`) | `CONSISTENT` | `0x0243` on fw 1.10, one less on fw 1.31: tied to the firmware, not a constant |
| "Volatile counters" at `0xCC`, `0xD0` | `0xEC`, `0xF0` (+`0x20`) | `CONSISTENT` | Each flips between two values when a slot is edited in the camera menu (§4.5: `0xEC`, `0xF0`, `0xF1`). Covered by the checksum |
| Save counter, u16 at `0x584` | Not found | | No byte counted up across nine downloads and three uploads |
| Drive mode at `0x700` | Not located | | Section 3.3 has one candidate for a physical-control byte |
| Lens/state block `0x7AAC`…`0x7B29` (C1 − `0x154`…C1 − `0xD7`) | `0xF6AC`…`0xF729`, the same distance before C1 | `CONSISTENT` | Holds both volatile spans of §4.5 |
| Checksum skip `0x7B1E`…`0x7B29` | `0xF71E`…`0xF72A` | `CONSISTENT` | §4.6 |
| Base64 state string near `0x7A98` | `0xF694`, 20 characters | `CONSISTENT` | Absent on fw 1.10, present since the update |

helios maps no other global setting: nothing for date and time, time difference, connection mode, sound or button
assignments on either body.

### 3.2 What our captures add (all ours, none from helios)

| Offset | What | Status | Evidence |
|---|---|---|---|
| `0xF6BC`, u32 | Camera clock at power-on, seconds since 2000-01-01 | `CONSISTENT` | On nine downloads it tracks the download time to within minutes, is constant inside one power-on session and moves after every power cycle. This explains the first volatile span |
| `0xF71E`, u16 | Frame counter | `CONSISTENT` | Rose by the number of photographs taken between two captures. A second counter at `0xF728` moved by the same amount |
| `0x8D9` | Selected or last-edited custom slot, 0-based | `HYPOTHESIS` | Only ever held 0…6; moved when slots were edited in the menu |
| `0x6E8` | A live-only byte in the focus cluster of the current-settings block | `HYPOTHESIS` | Changed across a power cycle although an identical file had been uploaded: a physical control position is one explanation |
| `0xC3D`, 8 bytes | File-name prefixes | `HYPOTHESIS` | ASCII |
| `0x15BE`, 5 bytes | Folder-name suffix | `HYPOTHESIS` | Empty until the first USB restore, the default suffix afterwards. A restore therefore changes five global bytes the uploaded file did not hold |
| `0xA8`, `0xFC`, `0x4A6`, `0xB17`…`0xB26`, `0xBDA`, `0x8544`…`0x8545` | Changed with the firmware update | | Not settings |

**The checksum model on fw 1.31.** With both volatile spans excluded (the §4.6 model), `K` is identical on all eight
fw 1.31 downloads taken over two days, across slot edits, global changes and three uploads; it differs on the fw 1.10
download. `fuji settings-diff` checks the same thing for any pair: the checksum must move by the sum of the changed
covered bytes. (Summing the whole payload without the exclusions gives a different `K` for most files, which is what
`fuji settings-probe` prints.)

### 3.3 The current-settings block

`0x428`…`0x9A7` holds the live shooting state. It **repeats the slot record's bytes in the same order, with extra
bytes in between** (`HYPOTHESIS`: byte-pattern alignment that holds on fw 1.10 and fw 1.31 captures; never confirmed
by a controlled change). Thirteen aligned spans, 299 bytes:

| Slot offsets | Current-settings offset | Contains |
|---|---|---|
| −`0x74`…−`0x71` | `0x428` | Kelvin |
| −`0x3E`…−`0x29`, −`0x26`…−`0x19` | `0x4F0`, `0x50D` | Preamble settings |
| −`0x11`…+`0x2A` | `0x62E` | White balance (`0x630`), WB-shift table (`0x632`) |
| +`0x2B`…+`0x3C` | `0x66A` | NR, clarity, image size, aspect, image quality (`0x671`) |
| +`0x3D`…+`0x63`, +`0x65`…+`0x6F` | `0x67D`, `0x6B4` | |
| +`0x84`…+`0x8B`, +`0x8E`…+`0x96` | `0x6DB`, `0x6E9` | Focus area mode (`0x6DB`) |
| +`0x9C`…+`0xA1` | `0x700` | Self-timer (`0x702`) |
| +`0xA6`…+`0xB2` | `0x717` | AUTO ISO (`0x71B`…`0x723`) |
| +`0xB8`…+`0xFF`, +`0x125`…+`0x13B` | `0x7A3`, `0x880` | |

Why it matters:

- A menu change made in the normal menus lands here, and in a slot only through EDIT/SAVE CUSTOM SETTING or AUTO
  UPDATE CUSTOM SETTING (helios reports the same split on the X-T5). `fuji settings-diff` therefore names a changed
  current-settings byte by the slot field it lines up with.
- A restore replaces this block too. Editing slots alone does not change what the camera shoots with until a slot is
  selected again: after the 2026-12-03 uploads the nine AUTO ISO bytes of this block still held their old values
  while all seven slots held new ones.

### 3.4 Still unexplained outside the records

| Region | Size | Non-zero bytes (fw 1.31) | State |
|---|---|---|---|
| u32 table `0xA8`…`0x13B` | 148 | 33 | Four entries labelled (section 3.1) |
| `0x13C`…`0x427` | 748 | 3 | Three small u32 values |
| Current-settings block `0x428`…`0x9A7` | 1,408 | about 790 | 299 bytes aligned to slot fields; the rest unlabelled. Runs of function codes around `0x5B0`…`0x624` look like button, Q-menu and menu assignments (`HYPOTHESIS`) |
| Setup tables `0x9A8`…`0xEF7` | 1,360 | about 160 | 16-entry flag arrays; file-name prefixes; otherwise unlabelled. Connection mode, sound, time difference and the other SET UP items are presumably here or in the block above; none is located |
| `0xEF8`…`0xF68F` | 59,288 | 7 | Zero fill, apart from the folder suffix and two bytes set since fw 1.31 |
| State tail `0xF690`…`0xF77B` | 236 | 58 | State string, clock, lens/state block, counters |

## 4. The diff tool and how to label a setting

`fuji settings-diff <before.dat> <after.dat> [--json] [--include-slot-names]` is offline and read-only. It prints, in
this order:

1. **Slot records**: `C<n> ±offset @absolute old → new`, then `key: old meaning → new meaning [status]` when the map
   has a field there. An unlabelled byte inside a floating window lists the X-T5 fields that could sit there with the
   shift each would need.
2. **Outside the slot records**: absolute offset, with a label for the rows of section 3 and, inside the
   current-settings block, the slot field the byte lines up with.
3. **Camera bookkeeping** (`0xEC`, `0xF0`): moves with any menu edit; not the setting.
4. **Volatile**: the two spans that differ between any two downloads.
5. **Checksum**: old → new, and whether it moved by exactly the sum of the changed covered bytes.

Exit status 0 when no setting changed, 3 when at least one change can be a setting. The header's identity string is
never printed; slot names only with `--include-slot-names`.

To label one setting:

1. `fuji settings-get before.dat`.
2. On the camera change **one** item of **one** slot in EDIT/SAVE CUSTOM SETTING (so the change lands in the slot, not
   only in the current-settings block) and save it.
3. `fuji settings-get after.dat`, then `fuji settings-diff before.dat after.dat`.
4. Expect one slot line, possibly `0x8D9`, the bookkeeping pair, volatile bytes and the checksum. Anything else in a
   slot is a companion byte: record it with the field.

## 5. Design note: a plan that describes a whole slot

**Goal.** One file says, per slot, what the slot is: the look that exists today and the behaviour only the settings
file carries. `settings-patch` turns a downloaded file plus that plan into a file to restore.

**The plan file** (`fujikit.slot-plan.v1`):

```json
{
  "schema": "fujikit.slot-plan.v1",
  "slots": [
    {
      "slot": 1,
      "look": { "name": "Street", "film_sim": "Classic Chrome", "white_balance": "Daylight", "dynamic_range": "DR200",
                "grain": "Weak Small", "color_chrome": "Weak", "color_chrome_fx_blue": "Off", "kelvin": 0,
                "wb_shift_r": 2, "wb_shift_b": -3, "highlight": -1, "shadow": 1, "color": 1, "sharpness": -1,
                "noise_reduction": -4, "clarity": 0, "why": "" },
      "behaviour": {
        "self_timer": "Off",
        "image_quality": "Fine+RAW",
        "af_mode": "Zone",
        "auto_iso1_default": "125", "auto_iso1_max": "6400", "auto_iso1_min_shutter": "1/125"
      }
    }
  ]
}
```

- `look` is a recipe exactly as today (`examples/recipes/`). `behaviour` maps a field key of section 2.2 to a value in
  the menu's words, or `raw=N`. Both are optional per slot; a slot the plan does not name is left alone.
- Keys a plan can set today: `image_size`, `aspect_ratio`, `image_quality`, `af_mode`, `af_all`, `self_timer`,
  `raw_recording`, `heif`, `pre_af`, `release_priority_afs`, `release_priority_afc`, `interlock_spot_ae`,
  `flicker_reduction`, and `auto_iso{1,2,3}_{default,max,min_shutter}`.
- Not settable: every floating field (shutter type, face/eye and subject detection, instant AF, AF point display,
  number of focus points, the preamble flags). The plan is refused by name ("not located yet"), nothing is written.

**How `settings-patch` applies it** (`FujiSettingsFile.applyingSlotPlan`, `SlotPlan.swift`; offline):

```sh
fuji settings-patch camera.dat --out planned.dat --plan slot-plan.json [--allow-inferred] [--allow-hypothesis]
fuji settings-diff camera.dat planned.dat        # read what the plan changed, by name, before any restore
```

1. Refuse the whole plan up front for: a slot named twice, a slot outside 1…7, an unknown key, a floating key, a look
   field under `behaviour`.
2. Looks go through the existing look patcher (`applyingLooks`): same bytes, same refusals. A value whose file code
   was never seen on a real file still needs `--allow-inferred`.
3. Behaviour fields go through the existing field patcher (`patched`): one byte per key, and a field that is still a
   hypothesis still needs `--allow-hypothesis`. That is the existing gate; the plan adds no way round it.
4. One incremental checksum for the whole plan: `new = old + Σ(new bytes) − Σ(old bytes)` over the edited bytes, low
   u16 at `0x108` (§4.6; accepted by an X100VI on fw 1.31 for edits inside slot records on 2026-12-03).
5. One round-trip check against the camera's own file: header, size and the checksum's high half unchanged, no byte
   changed outside the planned ones, seven zero-padded ASCII names totalling at most 95 characters, and after writing
   the file is read back from disk and compared again.

**Rules the mapping work added.**

- **Image quality never crosses a RAW family.** Fine+RAW ↔ Normal+RAW is one byte. JPEG-only and RAW-only also move
  the companion byte on the X-T5; its X100VI offset is only `CONSISTENT`. `patched` now refuses such an edit outright,
  with or without the flag, until the pair is confirmed.
- **A field with a suspected companion is flagged, not paired.** `af_mode` is written as one byte; the byte at −`0x4A`
  that tracked it is left alone. Whether a slot with the two out of step behaves correctly is not known. The seven
  slots of the 2026-12-03 upload include one in that state.
- **The patch gate is not loosened here.** `self_timer` is `VERIFIED-HW` in the map but still needs
  `--allow-hypothesis` in `FujiSettingsFile.slotFields` on this branch; promoting it is a separate, reviewed change.
- **Slots are not the live state** (section 3.3). A plan that should also change what the camera shoots with right
  after the restore must write the current-settings block as well. That is not designed yet: no byte outside the slot
  records has ever been edited and uploaded, and the alignment is a hypothesis. Until then the last step stays manual:
  select the slot once.

**Not changed:** no upload path (`settings-put`, Bluetooth restore) and no USB slot write.

## 6. Labelling checklist

For the goal "say where I am shooting today and every setting is set, nothing to open in the menus". Most valuable
first. "Person" = somebody must change or select something on the camera. "No person" = a cable and a script, with
the method named. Each step is one change followed by `settings-get` and `settings-diff`.

| # | Setting | The one change | Bytes expected to move | Person? |
|---|---|---|---|---|
| 1 | Does the camera shoot from the slot or from the current-settings block after a restore | Upload a file in which one slot's film simulation differs from the block's, then read live `D001` | None in the file. `D001` should follow the block, not the slot | **No person**: upload + `fuji props --read` |
| 2 | Selected custom slot, and the block alignment as a whole | Select another slot (Q menu) | `0x8D9` → slot − 1, and the block's aligned spans take that slot's bytes: this checks dozens of rows of section 3.3 at once | Person, one selection |
| 3 | AUTO ISO presets (bank order and all three rows) | On one slot: AUTO1 max, then AUTO2 minimum shutter, then AUTO3 default | +`0xAD`, +`0xB1`, +`0xAC` | Person. A test frame in dim light also shows max ISO and minimum shutter in its EXIF |
| 4 | Which ISO setting (AUTO1/2/3 or a value) a slot uses | Change the slot's ISO AUTO SETTING selection | Unlabelled; the bytes just before the block (+`0xA5`…+`0xA9`) are the first place to look | Person |
| 5 | Focus area mode | SINGLE POINT on one slot, then ALL | +`0x84` → `2`; then +`0x84` → `0` and +`0x88` → `1`; watch −`0x4A` | Person. A test frame's maker note also records the AF mode |
| 6 | Face/eye and subject detection | Face detection off ↔ eye auto; then subject detection on, another subject type | +`0x11D` and +`0x124`, one of +`0x11E`…+`0x121`; then +`0x121`…+`0x127` and a preamble flag | Person |
| 7 | Shutter type | MECHANICAL on one slot | +`0x145` → `0` (else +`0x144`) | Person. A test frame's maker note also records the shutter type |
| 8 | Image quality families, size, aspect | FINE (no RAW) on one slot; M; 16:9 | +`0x32` → `0` with −`0x4B` → `0`; +`0x2F` → `1`; +`0x31` → `2` | **No person** the other way round: upload the byte, read USB `D18F`/`D18E` (how image quality was confirmed on 2026-12-03). The first JPEG-only upload is the risky one: do it by menu |
| 9 | RAW recording, JPEG/HEIF | UNCOMPRESSED on one slot; HEIF on one slot | +`0x101` → `0`; +`0x103` → `1` | Person, or the files of one test frame |
| 10 | D-Range Priority and its flag, DR Auto | Write `D191` (Weak, Strong) and `D190` Auto into one slot over USB | +`0x76` → `3`, `2`; one preamble flag (−`0x47`…−`0x3E`) → `1` on Strong; +`0x74` → `0` | **No person**: USB property write, download, diff |
| 11 | Lens modulation optimizer, color space | Read `D1A3`/`D1A4` after uploading a changed candidate byte, or one menu change | One of −`0x48`…−`0x40`; color space unlabelled (global on the X-T5) | **No person** by upload + read-back, with the caution of row 8 |
| 12 | Photometry, ND filter, flash, conversion lens, digital teleconverter | One change each | Unlabelled: no X-T5 hint for any of them. Section 2.4 lists the candidate spans | Person |
| 13 | Pre-AF, AF-S and AF-C priority, interlock spot AE | One change each | +`0xA2`, +`0xA3`, +`0xA4`, +`0xB7` | Person |
| 14 | Long exposure NR, AF+MF, instant AF, AF point display, number of focus points, depth-of-field scale | One change each | Preamble window; late window | Person |
| 15 | Self-timer lamp, save self-timer, sports finder, pre-shot ES, flicker reduction, interval priority | One change each | +`0xA1`, +`0xA0`, +`0x9C`, +`0x9D`, +`0x104`, +`0x100` | Person |
| 16 | Remaining look codes: the film simulations and white balances not yet confirmed, Color −2…−4, NR −3…+4, shift entries 1, 3, 4, 5, 13, Smooth Skin, mono toning | `fuji map-codes` | The look bytes of section 2.1 | **No person**: it already writes each value over USB, downloads and diffs |
| 17 | Time difference (home/local), for travel | Switch TIME DIFFERENCE to LOCAL; change the offset | Unlabelled, setup tables or current-settings block | Person |
| 18 | Connection mode | One Bluetooth backup with the camera on USB CARD READER, one on BACKUP RESTORE | One unlabelled global byte. Every USB download necessarily holds the BACKUP RESTORE value | Person, once. Needed before automating anything that edits global bytes |
| 19 | Sound, auto power off, button and Q-menu assignments | One change each | Unlabelled; assignments probably `0x5B0`…`0x624` | Person. Low value for the goal |

Before row 2 onward: note whether AUTO UPDATE CUSTOM SETTING is on. It decides whether a change made in the normal
menus reaches the slot.

## 7. Could a script check a setting by itself?

Read from code and documents only; nothing here was run against a camera.

**What one cable and one mode can do.** In USB RAW CONV./BACKUP RESTORE (`D16E` = 6) FujiKit can already upload a
file, download it again, and read the per-slot properties `D18E`…`D1A4` and the live look properties. On 2026-12-03
that chain, run by hand, showed the camera acting on an uploaded byte (image quality: `D18F` followed). A script can
repeat it: patch a candidate byte, upload, read the property, restore the original. It covers what those properties
expose: every look value, image size and quality, D-Range Priority, Smooth Skin, mono toning, lens modulation
optimizer, color space. It needs only that mode, which the camera is in whenever a file can be uploaded at all, and a
file made from a USB download cannot move the camera out of it.

Two things are unknown and decide whether it is truly unattended: whether the properties show an uploaded value
*before* a power cycle (the file download does; the property read on 2026-12-03 came after one), and whether this
mode advertises any behaviour property at all. The catalogue lists self-timer (`5012`), AF mode (`501C`), the AUTO
ISO settings (`D115`…`D117`), face detection (`D020`) and others as tether-mode properties, and the X100VI has no
tether mode (owner's manual). One read-only `fuji props --read --all --json` answers the second question.

**What it cannot do: take a picture.** With USB connected in this mode the camera is not shooting, and the card is
not exposed (zero objects). A photograph's maker note would confirm far more than the properties do: film
simulation, grain, chrome, white balance and shift, dynamic range, tones, sharpness, NR and clarity are read from
X100VI files by an MIT project (`CITED fuji-bridge (MIT)`), and exiftool's Fujifilm tag table also lists AF mode,
focus mode, shutter type, flicker reduction and D-range priority. Getting one without a person needs every one of:

- the USB link dropped and restored by software (a hub with per-port power switching; a Mac's own ports cannot);
- the settings under test active: the slot selected, or the current-settings block written (section 3.3, never
  uploaded);
- a shutter release over Bluetooth (the characteristic is documented, `CITED furble (MIT)`; FujiKit does not use it,
  and secure pairing on fw 1.31 is implemented but not hardware-checked);
- the frame fetched over Wi-Fi (verified on fw 1.10 only), because the other USB mode that shows the card cannot be
  entered without the menu. `D15D` "SetUSBMode" is named in libfuji and libgphoto2 headers, used by neither, untested.

**Risks.** Uploading a file whose connection-mode byte differs (a Bluetooth backup taken in another mode, or an edit
to a global byte nobody has located) leaves the camera in a mode that needs the menu to leave. Edits outside the slot
records have never been uploaded. A refused upload has never been provoked on this body, so its recovery is unknown.
The camera can power itself off mid-loop; waking it needs a half-press.

**Verdict.**

| Loop | Feasible today | Confidence |
|---|---|---|
| Upload, read the slot and live properties, restore: for every setting those properties expose | Yes, with existing commands | High that it runs (about 85 %). Unattended only if no power cycle is needed between upload and read: unknown, one test settles it |
| The same for behaviour settings (AF, AUTO ISO, self-timer, shutter type) | Only if this mode advertises their properties | Low (about 20 %) |
| Upload, shoot, read the maker note, no person | No. Four unverified links in a row and extra hardware | About one in three that a week of bench work gets it running on fw 1.31 |
| A person presses the shutter and replugs the cable, never opens a menu | Plausible once row 1 and row 2 of the checklist are answered | Medium |
