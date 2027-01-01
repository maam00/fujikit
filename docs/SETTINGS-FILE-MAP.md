# X100VI settings file: the verified map

For the X-E5 still-photo dial, see [FS1–FS3 on firmware 1.12](#x-e5-still-photo-dial-on-firmware-112). The X100VI offsets below apply only to the X100VI.

Status: **hardware-verified on X100VI fw 1.31 (2026-12-03 / 2026-12-04).** Maps the Fujifilm settings backup file
(`FUJIFILMX-BACKUP`, 70,524 bytes, [FUJIFILM-PROTOCOL.md](FUJIFILM-PROTOCOL.md) section 4). The initial candidate map
was derived offline from one X100VI (fw 1.10 and 1.31) and the X-T5 map of the helios project (`CITED helios (MIT)`,
KyleOndy/dotfiles `nix/pkgs/helios`, `FUJI_BLOB_FORMAT.md`; facts ported, no code). Four hardware sessions on fw 1.31
(one manual single-slot round + three combinatorial coded-slot menu-video rounds testing 259 byte hypotheses across
`[-0x52…+0x15C]`) then verified **30+ per-slot behaviour fields** on top of the 18 look fields, promoted them out of
the hypothesis gate in `FujiSettingsFile.slotFields` / `SlotPlan`, and bounded which remaining menu items are not stored
as standalone top-level C1–C7 bytes. No real file, serial, slot name, photo or personal byte dump is reproduced here.

The same map as data: `Sources/FujiKit/SettingsFile/SettingsMap.swift`. Two offline, read-only commands use it:

```sh
fuji settings-map  file.dat                # C1–C7 decoded through every row below, and every floating candidate
fuji settings-diff before.dat after.dat    # every changed byte, grouped and named (section 4)
fuji settings-check-photos folder --settings file.dat   # what the photos record against the slots (section 10)
fuji settings-session [--round N]          # the confirmation session; with two downloads, the check of a round (section 9)
```

Status words:

| Word | Meaning |
|---|---|
| `VERIFIED-HW` | A controlled change on a real X100VI moved exactly this byte, or USB read-back matched it value for value |
| `CONSISTENT` | Decodes to legal values and agrees with independent evidence, but was never isolated by a one-setting change |
| `HYPOTHESIS` | An X-T5 offset plus a shift, or a pattern in our captures. Legal values, nothing more |
| `IMPLAUSIBLE` | The X-T5 offset plus the nearest pinned shift lands on bytes that cannot be this field, or photographs taken with known slots contradict it: the shift is wrong there |
| candidate (high, medium, low) | A ranked label for a byte no field owns (section 8). Never a status, never writable |

## Contents

1. [Geometry and shifts](#1-geometry-and-shifts)
2. [The slot record](#2-the-slot-record)
3. [Outside the slot records](#3-outside-the-slot-records)
4. [The diff tool and how to label a setting](#4-the-diff-tool-and-how-to-label-a-setting)
5. [Design note: a plan that describes a whole slot](#5-design-note-a-plan-that-describes-a-whole-slot)
6. [Labelling checklist](#6-labelling-checklist)
7. [Could a script check a setting by itself?](#7-could-a-script-check-a-setting-by-itself)
8. [Menu-order alignment and ranked candidates](#8-menu-order-alignment-and-ranked-candidates)
9. [The confirmation session](#9-the-confirmation-session)
10. [The photo check](#10-the-photo-check)
11. [Corrections to the draft restore notes](#11-corrections-to-the-draft-restore-notes)
12. [Appendix: the still-photography menu tree](#12-appendix-the-still-photography-menu-tree)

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

### 2.2 Hardware-verified behaviour fields (X100VI fw 1.31)

Every per-slot shooting, AF, and setup behaviour byte verified on an X100VI (fw 1.31) via controlled single-slot menu
diffs (2026-12-03) and three combinatorial coded-slot menu-video sweeps (2026-12-03/04). Unlike the X-T5, the X100VI
stores 14 behaviour settings in the negative preamble (`-0x52`…`-0x22`). All `VERIFIED-HW` single-byte fields below are
directly writable via `fuji settings-patch` and `SlotPlan` without `--allow-hypothesis`.

| Offset | X-T5 | Key | Field | Encoding | Status | Evidence |
|---|---|---|---|---|---|---|
| −`0x52` | −`0x52` | `is_mode` | IS mode | `0` Continuous, `1` Shooting only | `VERIFIED-HW` | Coded video (2026-12-03); uploaded & read back (2026-12-04) |
| −`0x4E` | | `wrap_focus_point` | Wrap focus point | `0` Enable, `1` Disable | `VERIFIED-HW` | Coded video (2026-12-04) |
| −`0x4D` | | `af_illuminator` | AF illuminator | `0` On, `1` Off | `VERIFIED-HW` | Single-slot menu diff (2026-12-03) |
| −`0x4B` | −`0x4C` | `image_quality_raw_mode` | Image quality RAW companion | `0` JPEG only, `1` RAW only, `2` RAW+JPEG | `CONSISTENT` | Family-crossing guard stays active until JPEG/RAW-only diff |
| −`0x4A` | | `focus_check` | Focus check | `0` On, `1` Off | `VERIFIED-HW` | Coded video (2026-12-03) |
| −`0x48` | | `color_space` | Color space | `0` sRGB, `1` Adobe RGB | `VERIFIED-HW` | Coded video (2026-12-03); uploaded & read back (2026-12-04) |
| −`0x47` | −`0x48` | `long_exposure_nr` | Long exposure NR | `0` On, `1` Off | `VERIFIED-HW` | Coded video (2026-12-04) |
| −`0x45` | | `corrected_af_frame` | Corrected AF frame | `0` On, `1` Off | `VERIFIED-HW` | Coded video (2026-12-03) |
| −`0x44` | | `mf_assist` | MF assist | `0` Off, `1` Split (other modes untested) | `VERIFIED-HW` | Coded video (2026-12-04) |
| −`0x3E` | | `interlock_mf_assist` | Interlock MF assist & focus ring | `0` Off, `1` On | `VERIFIED-HW` | Coded video (2026-12-04) |
| −`0x3A` | −`0x41` | `af_mf` | AF+MF | `0` Off, `1` On | `VERIFIED-HW` | Single-slot menu diff (2026-12-03); uploaded & read back (2026-12-04) |
| −`0x27` | | `nd_filter` | ND filter | `0` On, `1` Off | `VERIFIED-HW` | Coded video + shooting-screen ND badge (2026-12-03) |
| −`0x25` | | `conversion_lens` | Conversion lens | `0` Off, `1` Wide (Tele untested) | `VERIFIED-HW` | Coded video (2026-12-04) |
| −`0x24` | | `touch_screen_mode` | Touch screen mode | `1` Touch Shooting, `3` AF (Area/Off untested) | `VERIFIED-HW` | Coded video (2026-12-03); uploaded & read back (2026-12-04) |
| −`0x22` | | `operation_sound` | Operation sound (dial click) | `1` On, `2` Off (silent) | `VERIFIED-HW` | Video audio transient/FFT match across all 7 slots (2026-12-03) |
| +`0x2F` | +`0x26` | `image_size` | Image size | `0` L, `1` M, `2` S | `CONSISTENT` | Agrees with USB `D18E` and Sports Finder M crop |
| +`0x31` | +`0x28` | `aspect_ratio` | Aspect ratio | `1` 3:2, `2` 16:9, `3` 1:1 | `CONSISTENT` | Agrees with USB `D18E` (4:3 and 5:4 codes unknown) |
| +`0x32` | +`0x29` | `image_quality` | Image quality | `0` Fine, `1` Normal, `2` Fine+RAW, `3` Normal+RAW, `4` RAW | `VERIFIED-HW` | `2`, `3` verified via USB restore + `D18F` (2026-12-03) |
| +`0x83` | +`0x6B` | `smooth_skin` | Smooth Skin | `0` Off, `1` Weak, `2` Strong | `VERIFIED-HW` | `0`, `1` verified via coded video (2026-12-04) |
| +`0x84` | +`0x6C` | `af_mode` | Focus area mode | `0` Wide/Tracking, `2` Single point, `3` Zone | `VERIFIED-HW` | Single-slot menu diff (2026-12-03): Zone → Single point (`3 → 2`) |
| +`0x88` | +`0x70` | `af_all` | Focus area mode ALL flag | `0` Off, `1` On | `VERIFIED-HW` | Coded video (2026-12-03): `0 → 1` displayed ALL |
| +`0x9C` | +`0x84` | `sports_finder` | Sports finder mode | `0` On, `1` Off | `VERIFIED-HW` | Coded video (2026-12-03): `1 → 0` turned On (forced M crop) |
| +`0x9D` | +`0x85` | `preshot_es` | Pre-shot ES | raw (unconfirmed) | `HYPOTHESIS` | `0 → 1` showed no change under mechanical shutter |
| +`0x9E` | +`0x86` | `self_timer` | Self-timer | `0` Off, `1` 2s, `2` 10s | `VERIFIED-HW` | Menu diff (`1`, `2`) + uploaded `0` read back (2026-12-03) |
| +`0xA0` | +`0x88` | `save_self_timer` | Save self-timer setting | `0` Off, `1` On | `VERIFIED-HW` | Coded video (2026-12-03) |
| +`0xA1` | +`0x89` | `self_timer_lamp` | Self-timer lamp | `0` Off, `1` On | `VERIFIED-HW` | Coded video (2026-12-03) |
| +`0xA2` | +`0x8A` | `pre_af` | Pre-AF | `0` On, `1` Off | `VERIFIED-HW` | Single-slot menu diff (2026-12-03): `1 → 0` turned On |
| +`0xA3` | +`0x8B` | `release_priority_afs` | Release/focus priority AF-S | `0` Release, `1` Focus | `VERIFIED-HW` | Single-slot menu diff (2026-12-03): Focus → Release (`1 → 0`), superseding the earlier photo-based `IMPLAUSIBLE` note |
| +`0xA4` | +`0x8C` | `release_priority_afc` | Release/focus priority AF-C | `0` Release, `1` Focus | `HYPOTHESIS` | Agrees with 14 frames; still behind `--allow-hypothesis` |
| +`0xAA`…+`0xB2` | +`0x92`…+`0x9A` | `auto_iso{1..3}_{default,max,min_shutter}` | AUTO ISO 1–3 presets | default `20`=125…`0`=12800; max `12800 >> i`; min shutter `10`=1/125, `13`=1/60, `26`=AUTO | `VERIFIED-HW` | Shooting screens + EXIF confirmed 125, 6400/12800, 1/125 & 1/60 (2026-12-03) |
| +`0xB7` | +`0x9F` | `interlock_spot_ae` | Interlock spot AE & focus area | `0` Off, `1` On | `VERIFIED-HW` | Controlled upload + menu video (2026-12-03) |
| +`0x100` | +`0xE8` | `interval_priority` | Interval priority mode | `0` Off, `1` On | `VERIFIED-HW` | Coded video (2026-12-03) |
| +`0x101` | +`0xE9` | `raw_recording` | RAW recording | `0` Uncompressed, `1` Lossless, `2` Compressed | `VERIFIED-HW` | Coded video (2026-12-03): `1 → 0` Uncompressed |
| +`0x103` | +`0xEB` | `heif` | Select JPEG/HEIF | `0` JPEG, `1` HEIF | `VERIFIED-HW` | Coded video (2026-12-04): `0 → 1` HEIF |
| +`0x104` | +`0xEC` | `flicker_reduction` | Flicker reduction | `0` Off, `1` All frames (First frame untested) | `VERIFIED-HW` | Coded video (2026-12-03): `0 → 1` Off → All frames |
| +`0x11D` | +`0x103` | `face_eye_detection` | Face/eye detection | `0` Off, `1` On | `VERIFIED-HW` | Single-slot menu diff (2026-12-03); `0` un-greys Photometry & Subject detection |
| +`0x123` | +`0x10C` | `subject_detection` | Subject detection | `0` On, `1` Off (active when `+0x11D = 0`) | `VERIFIED-HW` | Coded video with Face/Eye Off (2026-12-04): `1 → 0` turned Subject detection On (Animal) |
| +`0x125` | +`0x10F` | `af_point_display` | AF point display | `0` Off, `1` On | `VERIFIED-HW` | Controlled upload + menu video (2026-12-03) |
| +`0x126` | +`0x110` | `num_focus_points` | Number of focus points | `0` 117, `1` 425 | `VERIFIED-HW` | Controlled upload + menu video (2026-12-03) |
| +`0x127` | +`0x111` | `afc_custom` | AF-C custom settings set | `0`…`4` Set 1…5, `5` Set 6 (custom) | `VERIFIED-HW` | Single-slot menu diff (2026-12-03): Set 1 → Set 4 (`0 → 3`); tables at `+0x128`…`+0x13A` |
| +`0x141` | +`0x12B` | `instant_af` | Instant AF setting | `0` AF-S, `1` AF-C | `VERIFIED-HW` | Controlled upload + menu video (2026-12-03) |
| +`0x143` | +`0x12D` | `dof_scale` | Depth-of-field scale | `0` Pixel, `1` Film format | `VERIFIED-HW` | Coded video (2026-12-04) |
| +`0x144` | +`0x12E` | `shutter_type` | Shutter type | `0` (and legacy `3`) Mechanical, `1` Electronic (`MS+ES` untested) | `VERIFIED-HW` | Coded video (2026-12-04): `3 → 1` switched MS → ES in menu and shooting screen |

**Combinatorial video method & exhaustive negative boundary (2026-12-03 / 2026-12-04):**

Instead of editing menus one setting at a time, each unknown byte is assigned a unique non-empty subset of `{C1…C7}`
(up to 98 unique bytes per upload using weights 1–4 when baseline values are known), uploaded once with `fuji settings-put`,
and read off a single ~3-minute menu scroll video. Turning `face_eye_detection` (`+0x11D`) to `0` across all 7 slots
unmasks `PHOTOMETRY`, `SUBJECT DETECTION`, and `AF RANGE LIMITER`.

Across Rounds 2, 3, and 4 (259 total byte tests covering every non-table byte in `[-0x52…+0x15C]`), seven visible menu
items never changed on any slot: **PHOTOMETRY**, **DIGITAL TELE-CONV.**, **ISO AUTO SETTING (active bank)**,
**STORE AF MODE BY ORIENTATION**, **INTERVAL TIMER SHOOTING EXPOSURE SMOOTHING**, **AF RANGE LIMITER**, and the
**FLASH SETTING** rows (`FLASH FUNCTION`, `RED EYE REMOVAL`, `TTL-LOCK MODE`, `Built-In Flash`). Either they are stored
camera-wide outside C1–C7, inside sub-tables not exercised by `0 ↔ 1`, or controlled by physical/paired states.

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
| +`0x111` | AF-C custom settings | `0`–`4` | **Placed at +`0x127`** (shift +`0x16`, the name's shift), section 8.3. With it, AF point display and number of focus points are expected at +`0x125` and +`0x126` |
| +`0x12B` | Instant AF setting | `0` AF-S, `1` AF-C | Legal at +`0x141` (which differed on one slot) and +`0x143`. +`0x141` is its place at shift +`0x16`; the same byte also fits AF-S release priority as the photographs show it (section 8.4) |
| +`0x12D` | Depth-of-field scale | direction unknown | Legal at +`0x143`, +`0x146`, +`0x147` |
| +`0x12E` | Shutter type | `0` Mechanical, `1` Electronic, `2` Mechanical+Electronic (X-T5 `3`–`5` are front-curtain modes this leaf-shutter body lacks) | At +`0x16` (+`0x144`) some slots hold a value outside the table: `IMPLAUSIBLE`. At +`0x17` (+`0x145`) every slot reads Mechanical+Electronic: the best candidate (`HYPOTHESIS`). Second pass: +`0x16` is the shift of everything else placed in this window, so +`0x144` with codes of this body (`0` and `3` seen) is ranked beside it |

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

Counted on the current capture, over the 321 positions of a record that are non-zero in at least one slot:

| | Positions | After the first pass |
|---|---|---|
| Owned by a field of sections 2.1–2.2 | 120 (154 bytes labelled in all, zero ones included) | 107 (135) |
| With a ranked candidate (section 8.4) | 15 (25 bytes in all) | 0 |
| Unexplained | 186 | 214 |

The unexplained pieces, with what they look like. None has a candidate label; section 8.5 says which menu items
still need a home among them.

| Span | Non-zero | What it looks like |
|---|---|---|
| −`0x84`…−`0x77` | 8 | Four identical u32: a record header |
| −`0x72`, −`0x5E`…−`0x53` | 10 | A second u16 beside Kelvin holding the top of the Kelvin range, then four equal u16; the current-settings block holds the same run with two more values |
| −`0x51`, −`0x49`, −`0x45`…−`0x3F`, −`0x35`…−`0x10` | 27 | Single-byte settings and flags, the same on every slot except −`0x24`. The X-T5 has eight bytes fewer here: this is one place where items the X-T5 lacks must sit |
| +`0x2C`, +`0x34`, +`0x3A`…+`0x61` | 28 | Single-byte settings, the same on every slot. The X-T5 has fifteen bytes fewer here |
| +`0x65`…+`0x75`, +`0x7A`, +`0x7C`, +`0x7E` | 14 | Between the look fields: four more film codes beside the two remembered variants, a repeated triple, two neutral mono values, three equal constants |
| +`0x85`…+`0x9B`, +`0x9F`, +`0xA5`…+`0xA7` | 20 | After focus area mode. Five of these bytes differed between slots until they were levelled on 2026-12-03; the frames record three zone sizes inside one outing, so zone size and focus-area position are the first explanation |
| +`0xB8`…+`0xFE` | 64 | A 56-byte run shaped like the WB-shift table at neutral, then seven equal bytes |
| +`0x10A`, +`0x10D`, +`0x112`…+`0x11C`, +`0x123` | 12 | Before the detection bytes: two runs of equal bytes that the current-settings block repeats with values that moved while shooting |
| +`0x13B`, +`0x142`, +`0x148` | 3 | After the AF-C tables |
| +`0x149`…+`0x1E4`, +`0x203`…+`0x37B` | 0 | Zero on every slot |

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
| `0x8D9` | Selected custom setting, 0-based | `CONSISTENT` | Only ever held 0…6. A download taken minutes after an outing read `1`, and the last eight frames of that outing carry C2's look. What it holds with NOTHING SELECTED is not known |
| `0x5B0`…`0x5FF` | Quick-menu layouts | `HYPOTHESIS` | 80 function codes that split into lists of 16, 12, 8 and 4, twice (stills, then movie); each shorter list repeats items of the longer one. The codes are not named. The 32 equal codes after them (`0x605`…`0x624`) are a second table of the same code space |
| `0x81E`, `0x82D`…`0x832`, `0x85A` | State that moved while shooting | `HYPOTHESIS` | Five bytes changed across an outing of 14 frames with no menu edit. The frames record three zone sizes and many focus positions: focus-area state is the first explanation |
| `0x6E8` | A live-only byte in the focus cluster of the current-settings block | `HYPOTHESIS` | Changed across a power cycle although an identical file had been uploaded: a physical control position is one explanation |
| `0xC3D`, 8 bytes | File-name prefixes | `HYPOTHESIS` | ASCII |
| `0x15BE`, 5 bytes | Folder-name suffix | `HYPOTHESIS` | Empty until the first USB restore, the default suffix afterwards. A restore therefore changes five global bytes the uploaded file did not hold |
| `0xA8`, `0xFC`, `0x4A6`, `0xB17`…`0xB26`, `0xBDA`, `0x8544`…`0x8545` | Changed with the firmware update | | Not settings |

**The checksum model on fw 1.31.** With both volatile spans excluded (the §4.6 model), `K` is identical on all ten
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

What the block is, after the second pass. Two readings; the first pass assumed the first.

| Reading | For | Against |
|---|---|---|
| The live state: what the camera shoots with | A menu change made in the normal menus lands here on the X-T5 (helios) | Across eleven downloads over two days only eight of its 1,408 bytes changed (the selection, five that moved while shooting, one live-only byte, one with the firmware), while the selected custom setting changed twice and 14 frames were taken with the looks of three different slots. Its look matches no slot |
| The base settings, used when SELECT CUSTOM SETTING is NOTHING SELECTED, plus everything that is not per slot | The same downloads. The menu has that entry; `0x8D9` names the selected slot | Never observed with NOTHING SELECTED |

Under the second reading the camera shoots from the selected slot's record, and an uploaded slot edit is live as soon
as that slot is selected. Row 1 of the checklist (section 6) and the first step of the session (section 9) decide it.

Either way:

- A menu change made in the normal menus lands here, and in a slot only through EDIT/SAVE CUSTOM SETTING or AUTO
  UPDATE CUSTOM SETTING (helios reports the same split on the X-T5). `fuji settings-diff` therefore names a changed
  current-settings byte by the slot field it lines up with.
- A restore replaces this block too. After the 2026-12-03 uploads the nine AUTO ISO bytes of this block still held
  their old values while all seven slots held new ones: the block does not follow the slots.
- The bytes of the block that no slot span lines up with are where camera-wide settings sit. The alignment of
  section 8.2 gives their positions: about 480 non-zero bytes.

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

- `look` is a recipe exactly as today (`examples/recipes/`). `behaviour` maps any writable field key of section 2.2 to a value in
  the menu's words, or `raw=N`. Both are optional per slot; a slot the plan does not name is left alone.
- **Keys a plan can set without `--allow-hypothesis` (all `VERIFIED-HW` / `CONSISTENT`):** `image_size`, `aspect_ratio`,
  `image_quality` (within a RAW family), `is_mode`, `wrap_focus_point`, `af_illuminator`, `focus_check`, `color_space`,
  `long_exposure_nr`, `corrected_af_frame`, `mf_assist`, `interlock_mf_assist`, `af_mf`, `nd_filter`, `conversion_lens`,
  `touch_screen_mode`, `operation_sound`, `smooth_skin`, `af_mode`, `af_all`, `sports_finder`, `self_timer`,
  `save_self_timer`, `self_timer_lamp`, `pre_af`, `release_priority_afs`, `interlock_spot_ae`, `interval_priority`,
  `raw_recording`, `heif`, `flicker_reduction`, `face_eye_detection`, `subject_detection`, `af_point_display`,
  `num_focus_points`, `afc_custom`, `instant_af`, `dof_scale`, `shutter_type`, and `auto_iso{1,2,3}_{default,max,min_shutter}`.
- **Behind `--allow-hypothesis`:** `release_priority_afc`.
- **Not settable:** remaining unlocated floating fields (`eye_detection`, `subject_detection_type`, preamble helper flags). The plan is refused by name ("not located yet"), nothing is written.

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

Section 9 turns rows 3 to 15 into a session of seven downloads. The photo check (section 10) already answered part
of rows 3, 5 and 13 from 14 frames: the AUTO1 minimum shutter code `10` is 1/125 (seven frames with ISO raised and
the shutter held there), and the AF-S priority byte is not where the X-T5 has it.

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

## 8. Menu-order alignment and ranked candidates

Second pass, desk only. Inputs: the camera's menu tree (section 12), the fields already pinned, every value the
captures hold, and 14 photographs whose slots are known (section 10). A candidate is a ranked guess with its
reasoning; it is never a status and never writable.

### 8.1 Where menu order holds, and where it does not

"Fujifilm stores settings in menu order" was tested against the fields already pinned and the best candidates.

| Run in the record | Menu run | Holds? |
|---|---|---|
| +`0x9C`…+`0xA1`: sports finder, pre-shot, **self-timer** (`VERIFIED-HW`), one unnamed byte, save self-timer, lamp | SHOOTING SETTING page 1, items 1–5 | Yes, with one extra byte. The four `HYPOTHESIS` neighbours of the verified self-timer gain this as support |
| +`0x125`, +`0x126`: AF point display, number of focus points (candidates, section 8.4) | AF/MF SETTING: adjacent but for WRAP FOCUS POINT, which the X-T5 does not store per slot | Yes |
| +`0x141`, +`0x143`: instant AF, depth-of-field scale (candidates) | AF/MF SETTING page 3, adjacent | Yes |
| +`0x64`…+`0x83`: film simulation, monochromatic color, dynamic range, D-Range Priority, color, sharpness, highlight, shadow, color chrome, FX blue, grain, smooth skin | IMAGE QUALITY SETTING | The order of an older menu: tone and color before the effects that newer bodies added |
| −`0x0D`…+`0x2A`: the 14 WB-shift entries | WHITE BALANCE: the same 14 options in the same order, but for the first two | Yes. This is independent support for entries 3, 4, 5 (Custom 1–3) and 13 (Underwater), which were never written |
| Across runs: look, focus area mode, self-timer run, pre-AF, AUTO ISO, interlock, RAW recording, flicker, detection, AF-C, instant AF, shutter type | Three different menus, interleaved | **No.** Runs follow each other in the order features joined the firmware family, not in today's menu order |

The same test on value codes: dynamic range, D-Range Priority, image quality, RAW recording, JPEG/HEIF, grain
roughness, subject type and AF-C set count in menu order; color chrome, grain size, self-timer, focus area mode,
flicker reduction and the eye setting do not. So menu order is a prior for a code table, worth about a coin toss: the
session sets two different values wherever a table has more than two entries.

**Consequence.** Menu order can extend a pinned run by a neighbour or two. It cannot place a whole menu. Items the
X-T5 map does not have (PHOTOMETRY, ND FILTER, CONVERSION LENS, DIGITAL TELE-CONV., the flash items, bracketing) get no
offset from it; section 8.5 lists them.

### 8.2 The current-settings block, realigned

A sequence alignment of the record against `0x428`…`0x9A7` (equal non-zero bytes score, extra block bytes are cheap,
a missing record byte is expensive) gives the first pass's long spans back, and three structural facts:

- **Film simulation in the block is `0x6B3`**, one byte before the span that starts at +`0x65`: the six film-code
  bytes that follow it in a record (+`0x67`…+`0x6C`) are at `0x6B6`…`0x6BB`. Its value matches no slot. Together with
  section 3.3 this is why the block is now read as a separate bank.
- **`0x6BC`…`0x6C1` holds the triple of +`0x6D`…+`0x6F` twice.** Wherever the block repeats a record group once more
  than the record does, a stills and a movie copy is the first explanation.
- **The gaps are the camera-wide settings.** About 480 non-zero block bytes fall between the aligned spans. The
  large gaps: a 72-entry flag array at `0x555`…`0x59C`, all set but one (the display-item checkboxes of DISP. CUSTOM
  SETTING are one explanation), `0x5B0`…`0x624` (quick-menu layouts and a second code table, section 3.2), `0x724`…`0x78C`
  after AUTO ISO, and `0x8B1`…`0x98B` after the AF-C tables. None is labelled.

Value constraint used throughout: a byte can only be an item with more options than its highest observed value.
It removed candidates and confirmed none.

### 8.3 What the second pass placed

| Offset | Field | Evidence | Status |
|---|---|---|---|
| +`0x128`…+`0x12C`, +`0x12F`…+`0x133`, +`0x135`…+`0x139` | AF-C CUSTOM SETTINGS, sets 1–5: tracking sensitivity, speed tracking sensitivity, zone area switching | The fifteen bytes are, on every slot of every capture, the three columns of the manual's Set Values table (2 3 2 0 3, 0 0 2 1 2, auto center auto front auto). One byte (+`0x12E`, value 2) sits between the first two tables and is unexplained | `CONSISTENT` |
| +`0x127` | The selected set, `0`…`5` | Directly before the tables; X-T5 +`0x111` at the name's shift. Took `0`, `2` and `5` across slots. The frame from the slot holding `5` records a parameter triple that no shipped set has and that equals that slot's sixth table entries; 13 frames from two slots holding `0` record set 1's triple | `CONSISTENT` |
| +`0x134` | Set 6 speed tracking sensitivity | `1` on one slot, `0` on six; that slot's frame records speed 1 | `CONSISTENT` |
| +`0x12D`, +`0x13A` | Set 6 tracking sensitivity, zone area switching | Sixth entries of their tables; never varied | `HYPOTHESIS` |
| +`0xA3` | **Not** AF-S release priority | Section 10: contradicted by 13 frames | `IMPLAUSIBLE` |
| +`0xB0` code `10` | AUTO ISO minimum shutter 1/125 | Seven frames from one slot with ISO raised from 640 to 1250 and the shutter held at 1/125; only AUTO1 of that slot held code `10`, so that slot used AUTO1. The offset stays `HYPOTHESIS` (one slot, one value) | value agrees |
| `0x8D9` | Selected custom setting | Section 3.2 | `CONSISTENT` |

### 8.4 Ranked candidates

Printed with the seven slots' bytes by `fuji settings-map`, and as hints by `fuji settings-diff`. Confidence: medium
is roughly 35–60 %, low is under 30 %. Nothing unconfirmed is ranked high.

| Offset | Rank | Candidate | Confidence | Reasoning |
|---|---|---|---|---|
| −`0x52` | 1 | The X-T5's unidentified per-slot flag (+`0x3AE`) | low | X-T5 −`0x52` at shift 0; differs between slots as helios reports for the X-T5 byte |
| −`0x52` | 2 | AF-S release priority (`1` Release) | low | Fits the three photographed slots; so do four other bytes |
| −`0x4D` | 1 | Face/eye detection flag | low | X-T5 flag run at shift +1 (the shift of the RAW companion next to it); but `1` on every slot, also the one read as detection off |
| −`0x4C` | 1 | Pre-AF flag (`1` On) | low | Same run; `0` everywhere, and 14 frames record pre-AF off |
| −`0x4A` | 1 | Focus area mode companion (`0` with Wide/Tracking) | medium | `0` on exactly the one slot that read Wide/Tracking, in every capture; no body byte differed on that slot alone except +`0x84` |
| −`0x4A` | 2 | AF point display flag (`0` On) | low | Same run at shift +1 |
| −`0x48` | 1 | The X-T5's lens modulation optimizer flag (no menu item on this body) | low | Same run |
| −`0x48`, −`0x47` | 2, 1 | Long exposure NR | low | Shift 0 reads Off everywhere, shift +1 reads On (the default) everywhere |
| −`0x46` | 1 | D-Range Priority flag | low | Same run; `0` everywhere while +`0x76` reads Off |
| −`0x40` | 1 | AF+MF (`1` On) | low | Same run; reads Off, the default |
| −`0x3A` | 1 | AF-S release priority (`1` Release) | low | Fits the three photographed slots |
| +`0x33` | 1 | The X-T5's undecoded byte that moves with edits (+`0x2A`) | low | Shift +9, right after image quality |
| +`0x35`…+`0x37` | 1 | Film simulation bracket, films 1–3 | low | Three bytes in a row that are legal film codes, equal on every slot. They are not the default bracket |
| +`0xA8`, +`0xA9` | 1 | ISO AUTO SETTING: which preset is in use | low | The two bytes before the nine AUTO ISO bytes; +`0xA8` is where the X-T5 has a byte that moves with edits |
| +`0x11D`, +`0x124` | 1 | Detection selector, first and second byte | medium | First pass, plus: a frame from a slot reading face/eye records a detected face |
| +`0x121` | 1, 2 | Eye setting; subject type | low | `2` on the one slot whose selector read off; legal for both |
| +`0x125` | 1 | AF point display (`1` On) | medium | X-T5 neighbour of AF-C custom settings at the same shift; menu-adjacent to +`0x126` |
| +`0x126` | 1 | Number of focus points (`0` 117) | medium | As +`0x125`; reads the default |
| +`0x12E` | 1 | Unexplained byte between two AF-C tables | low | |
| +`0x141` | 1 | Instant AF setting | medium | X-T5 +`0x12B` at shift +`0x16`, like AF-C custom settings before it and the name after it |
| +`0x141` | 2 | AF-S release priority (`1` Focus) | medium | `1` on the one slot whose frame records Focus, `0` on the two whose frames record Release |
| +`0x143` | 1 | Depth-of-field scale | low | X-T5 +`0x12D` at shift +`0x16` |
| +`0x144` | 1 | Shutter type with codes of this body | medium | Shift +`0x16` like its neighbours; holds `0` on two slots and `3` on five |
| +`0x145` | 1 | Shutter type (`2` Mechanical+Electronic) | medium | The only offset where every value is one this body's menu has; shift +`0x17` |

**In numbers.** 19 more bytes are placed (17 `CONSISTENT`, 2 `HYPOTHESIS`), 25 more have a ranked candidate (8 with
a medium first rank, 17 low), and one first-pass field is withdrawn.

### 8.5 What stays unexplained

The spans of section 2.4: 186 non-zero positions per record. The per-slot menu items that still have **no** candidate
byte, and so will show up as "the one slot byte that moved" in the session:

PHOTOMETRY, ND FILTER, CONVERSION LENS, DIGITAL TELE-CONV., AE BKT SETTING, FOCUS BKT SETTING, FLICKERLESS S.S. SETTING,
INTERVAL TIMER SHOOTING EXPOSURE SMOOTHING, the six FLASH SETTING items, AF RANGE LIMITER, CORRECTED AF FRAME, STORE AF
MODE BY ORIENTATION, ZONE CUSTOM SETTING, AF MODE ALL SETTING, INTERLOCK MF ASSIST & FOCUS RING, the focus-area position
and zone size, and the subject type.

Why the desk cannot go further: almost every behaviour byte holds one value on all seven slots in all fifteen
captures. A constant byte fits any item whose current setting it could encode.

## 9. The confirmation session

One round = a different menu item changed on each of the seven slots through EDIT/SAVE CUSTOM SETTING, plus one
camera-wide change, then one download. Seven slot records cannot be confused with each other, and a camera-wide
change lands outside them, so one download labels up to eight items.

| | |
|---|---|
| Rounds | 7, plus an optional eighth |
| Time | About 9 minutes a round (eight changes of about 50 seconds, the cable, `settings-get`, the check), plus 7 for the first download and the closing restore: **about 70 minutes**. Rounds 1–3 alone, which cover focus, detection, shutter type, metering, ND filter and AUTO ISO: about 34 |
| Changes | 49 slot changes covering 40 different items (seven items get a second value to read a code table), and 7 camera-wide ones, in rounds 1–7 |
| Tools | `fuji settings-session` prints this script. `fuji settings-session --round N before.dat after.dat` reads a round's two downloads and says, step by step, whether the expected byte moved and what moved instead |

Before round 1:

1. IMAGE QUALITY SETTING > SELECT CUSTOM SETTING = NOTHING SELECTED, so a change made in the normal menu cannot land
   in a slot. (The download then also shows what `0x8D9` holds in that state.)
2. Note whether AUTO UPDATE CUSTOM SETTING is ENABLE or DISABLE. With DISABLE an edit shows a red dot until it is saved
   with Q or SAVE THE CHANGES; an unsaved edit moves nothing.
3. Download the baseline.

After the last round, restore the baseline: one upload undoes every change, including the looks that round 5 disturbs.

**Round 1: Focus area and detection**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | AF/MF SETTING > AF MODE | SINGLE POINT | +`0x84` → `2` | Focus area mode is not at +0x84: the X-T5 shift +0x18 fails here and the byte that moved is the mode |
| C2 | AF/MF SETTING > AF MODE | WIDE/TRACKING | +`0x84` → `0`, −`0x4A` → `0` | Only +0x84 moves: -0x4A is not the mode's companion, read it as the AF point display flag |
| C3 | AF/MF SETTING > AF MODE | ALL | +`0x84` → `0`, +`0x88` → `1` | +0x88 stays 0: the ALL flag is the second byte that moved |
| C4 | AF/MF SETTING > FACE/EYE DETECTION SETTING | OFF | +`0x11D` → `0` | +0x124 or a preamble flag (-0x4D) moves instead: that byte is the face/eye switch and +0x11D is something else |
| C5 | AF/MF SETTING > SUBJECT DETECTION SETTING | SUBJECT DETECTION ON, BIRD | +`0x11D` → `0`, +`0x124` → `0` | The selectors do not both go to 0: the X-T5 truth table does not hold on this body. Note: a third byte should move to 1 (BIRD is the second type): that byte is the subject type |
| C6 | AF/MF SETTING > FACE/EYE DETECTION SETTING | FACE DETECTION ON, RIGHT EYE PRIORITY | +`0x121` changes | Another byte of +0x11E…+0x123 moves: that one is the eye setting, and +0x121 is the subject type |
| C7 | AF/MF SETTING > AF-C CUSTOM SETTINGS | SET 4 | +`0x127` → `3` | This would overturn the AF-C table reading: stop and look at the diff |
| camera-wide | on the body > focus mode selector | from S to C | A byte outside the slot records | 0x6E8 moves: it is the selector's position. Nothing moves: a control position is not kept in the file |

**Round 2: Focus behaviour**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | AF/MF SETTING > NUMBER OF FOCUS POINTS | 425 POINTS | +`0x126` → `1` | Another byte of +0x11E…+0x127 moves: that is the item. Note: C1 is SINGLE POINT since round 1, which this item needs |
| C2 | AF/MF SETTING > RELEASE/FOCUS PRIORITY, AF-S PRIORITY SELECTION | the value it does not show now | +`0x141` changes | +0xA3 moves: the photographs misled and the X-T5 place stands. -0x3A or -0x52 moves: that byte is AF-S priority |
| C3 | AF/MF SETTING > RELEASE/FOCUS PRIORITY, AF-C PRIORITY SELECTION | FOCUS | +`0xA4` → `1` | Another byte moves: AF-C priority sits away from the X-T5 place, like AF-S priority |
| C4 | AF/MF SETTING > AF+MF | ON | −`0x40` → `1` | Another preamble byte goes to 1 (-0x41, -0x3F): its distance from -0x41 is the shift of the whole X-T5 flag run |
| C5 | AF/MF SETTING > INSTANT AF SETTING | AF-C | +`0x141` → `1` | +0x143 moves: instant AF is there and +0x141 is AF-S priority (see C2) |
| C6 | AF/MF SETTING > AF POINT DISPLAY | ON | +`0x125` → `1`, −`0x4A` → `0` | Only one of the two moves: that one is AF point display. -0x4A still: it belongs to the focus area mode alone |
| C7 | AF/MF SETTING > PRE-AF | ON | +`0xA2` → `0` | Another body byte moves: the +0x18 shift fails at +0xA2 as it did at +0xA3. Note: a preamble flag may go to 1 as well (-0x4C first) |
| camera-wide | DRIVE button > drive mode | CH HIGH SPEED BURST | A byte outside the slot records | One byte of the current-settings block moves: the drive mode (0x700 on the X-T5) |

**Round 3: Shutter, metering, ND filter, AUTO ISO**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | SHOOTING SETTING > SHUTTER TYPE | MECHANICAL SHUTTER | +`0x145` → `0` | +0x144 goes to 0 instead: shutter type is +0x144 with codes of this body, and 3 was MECHANICAL + ELECTRONIC |
| C2 | SHOOTING SETTING > SHUTTER TYPE | ELECTRONIC SHUTTER | +`0x145` → `1` | +0x144 moves: its new value is the ELECTRONIC code |
| C3 | SHOOTING SETTING > PHOTOMETRY | SPOT | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves (the same byte as C4, another value) |
| C4 | SHOOTING SETTING > PHOTOMETRY | CENTER WEIGHTED | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves; with C3 this gives three of the four codes |
| C5 | SHOOTING SETTING > ND FILTER | ON | No candidate: the slot byte that moves is this item | No slot byte moves and one outside does: the ND filter is camera-wide |
| C6 | SHOOTING SETTING > ISO AUTO SETTING | AUTO2 as the setting in use | +`0xA9` → `1` | +0xA8 moves: that byte selects the preset, note its numbering. Neither: the choice is camera-wide |
| C7 | SHOOTING SETTING > ISO AUTO SETTING, AUTO3 | DEFAULT SENSITIVITY 400, MAX. SENSITIVITY 1600, MIN. SHUTTER SPEED 1/250 | +`0xAC` → `15`, +`0xAF` → `3`, +`0xB2` → `7` | Another of the nine bytes: the order is not default ×3, maximum ×3, minimum ×3. Another value: this body's ladder differs |
| camera-wide | IMAGE QUALITY SETTING > COLOR SPACE | Adobe RGB | A byte outside the slot records | A slot byte moves: it is stored per slot on this body, unlike on the X-T5 |

**Round 4: Flicker, bracketing, flash**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | SHOOTING SETTING > FLICKER REDUCTION | ALL FRAMES | +`0x104` changes | Another byte moves: flicker reduction is not at the X-T5 place. Note: with C2: the slot where nothing moves already held that option, whose code is the value both started with |
| C2 | SHOOTING SETTING > FLICKER REDUCTION | FIRST FRAME | +`0x104` changes | As C1 |
| C3 | SHOOTING SETTING > AE BKT SETTING, FRAMES/STEP SETTING | FRAMES and STEP each to its last option | No candidate: the slot byte that moves is this item | Two bytes move: frames and step |
| C4 | SHOOTING SETTING > FILM SIMULATION BKT | the first film to Velvia/VIVID | +`0x35` → `4` | Another byte takes 4: the bracket films are there and +0x35…+0x37 are something else |
| C5 | FLASH SETTING > FLASH FUNCTION SETTING | flash control mode M | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C6 | FLASH SETTING > RED EYE REMOVAL | the value it does not show now | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C7 | SHOOTING SETTING > SELF-TIMER LAMP | OFF | +`0xA1` → `0` | Another byte moves: the lamp is not at the X-T5 place although the self-timer beside it is |
| camera-wide | AF/MF SETTING > AF ILLUMINATOR | OFF | A byte outside the slot records | A slot byte moves: it is stored per slot on this body, unlike on the X-T5 |

**Round 5: RAW, HEIF, image size**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | IMAGE QUALITY SETTING > IMAGE QUALITY | FINE | +`0x32` → `0`, −`0x4B` → `0` | -0x4B stays 2: the RAW companion is the second byte that moved; the patcher keeps refusing family changes until it is known |
| C2 | IMAGE QUALITY SETTING > IMAGE QUALITY | RAW | +`0x32` → `4`, −`0x4B` → `1` | As C1. Note: the look sliders of this slot may be zeroed (helios saw it on the X-T5); the closing restore brings them back |
| C3 | IMAGE QUALITY SETTING > RAW RECORDING | UNCOMPRESSED | +`0x101` → `0` | +0xFF moves instead: this block sits at the name's shift +0x16 |
| C4 | IMAGE QUALITY SETTING > SELECT JPEG/HEIF | HEIF | +`0x103` → `1` | +0x101 goes to 1 instead: the block sits at shift +0x16 and +0x101 is JPEG/HEIF. Note: HEIF disables CLARITY: +0x2E may move too |
| C5 | IMAGE QUALITY SETTING > IMAGE SIZE | M 16:9 | +`0x2F` → `1`, +`0x31` → `2` | Another pair of bytes: size and aspect are not at the X-T5 place |
| C6 | IMAGE QUALITY SETTING > IMAGE SIZE | L 4:3 | +`0x31` changes | The new value of +0x31 is the 4:3 code |
| C7 | IMAGE QUALITY SETTING > IMAGE SIZE | S 5:4 | +`0x2F` → `2`, +`0x31` changes | The new value of +0x31 is the 5:4 code |
| camera-wide | SHOOTING SETTING > IS MODE | SHOOTING ONLY | A byte outside the slot records | A slot byte moves: it is stored per slot on this body, unlike on the X-T5 |

**Round 6: Exposure helpers and lens**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | IMAGE QUALITY SETTING > LONG EXPOSURE NR | the value it does not show now | −`0x47` changes | -0x48 moves: long exposure NR is at the X-T5 offset and the flag run did not shift by one |
| C2 | IMAGE QUALITY SETTING > D RANGE PRIORITY | STRONG | +`0x76` → `2`, −`0x46` → `1` | Another preamble byte goes to 1: that byte is the flag |
| C3 | SHOOTING SETTING > CONVERSION LENS | WIDE | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves; none: camera-wide |
| C4 | SHOOTING SETTING > DIGITAL TELE-CONV. | 50mm | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves; none: camera-wide |
| C5 | AF/MF SETTING > DEPTH-OF-FIELD SCALE | the value it does not show now | +`0x143` changes | +0x146, +0x147 or a preamble byte moves: that one is the scale (the X-T5 pairs a body byte with a flag) |
| C6 | AF/MF SETTING > INTERLOCK SPOT AE & FOCUS AREA | OFF | +`0xB7` → `0` | Another byte moves: it is not at the X-T5 place |
| C7 | SHOOTING SETTING > SAVE SELF-TIMER SETTING | ON | +`0xA0` changes | Another byte moves: it is not at the X-T5 place |
| camera-wide | AF/MF SETTING > MF ASSIST | another option | A byte outside the slot records | A slot byte moves: it is stored per slot on this body, unlike on the X-T5 |

**Round 7: The rest of the shooting menus**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | SHOOTING SETTING > SPORTS FINDER MODE | ON | +`0x9C` changes | Another byte moves: it is not at the X-T5 place. Note: IMAGE SIZE is fixed at M in this mode: +0x2F may move too |
| C2 | SHOOTING SETTING > INTERVAL PRIORITY MODE | the value it does not show now | +`0x100` changes | Another byte moves: it is not at the X-T5 place |
| C3 | SHOOTING SETTING > FLICKERLESS S.S. SETTING | ON | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C4 | AF/MF SETTING > AF RANGE LIMITER | PRESET1 | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C5 | AF/MF SETTING > CORRECTED AF FRAME | ON | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C6 | AF/MF SETTING > STORE AF MODE BY ORIENTATION | ON | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C7 | AF/MF SETTING > INTERLOCK MF ASSIST & FOCUS RING | the value it does not show now | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| camera-wide | AF/MF SETTING > TOUCH SCREEN MODE | OFF | A byte outside the slot records | A slot byte moves: it is stored per slot on this body, unlike on the X-T5 |

**Round 8: Optional: items the goal can live without**

| Slot | Menu path | Set it to | Expected to move | If a different byte moves |
|---|---|---|---|---|
| C1 | SHOOTING SETTING > INTERVAL TIMER SHOOTING EXPOSURE SMOOTHING | the value it does not show now | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C2 | IMAGE QUALITY SETTING > MONOCHROMATIC COLOR | WARM +2 | +`0x72` → `20` | +0x70 or +0x71 moves: the warm-cool byte is that one. Note: needs a slot whose film simulation is ACROS or MONOCHROME; use whichever slot has one |
| C3 | SHOOTING SETTING > FOCUS BKT SETTING | MANUAL with another FRAMES value | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C4 | SHOOTING SETTING > PRE-SHOT | ON | +`0x9D` changes | Another byte moves: it is not at the X-T5 place. Note: offered only with ELECTRONIC SHUTTER and CH burst; skip it when greyed out |
| C5 | AF/MF SETTING > ZONE CUSTOM SETTING | another size for ZONE CUSTOM 1 | No candidate: the slot byte that moves is this item | The bytes that move hold the zone's width and height |
| C6 | AF/MF SETTING > AF MODE ALL SETTING | one mode fewer for AF-S | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| C7 | FLASH SETTING > TTL-LOCK MODE | the value it does not show now | No candidate: the slot byte that moves is this item | Its home is the one slot byte that moves |
| camera-wide | SET UP, USER SETTING > TIME DIFFERENCE | LOCAL | A byte outside the slot records | The byte that moves is home/local; the local zone is next to it |

**Riders.** Round 3 gives C7 three sub-settings of one item because their three bytes are predicted exactly. The
same trick can fold round 8 into earlier rounds: give a slot whose step is predicted exactly (round 1 C1, C3, C7;
round 3 C7; round 5 C3, C5) a second, unpredicted item. If the predicted byte moves as predicted, the other byte that
moved is the second item. This saves the eighth download and costs one repeat when a prediction fails.

### 9.1 What cannot be per slot, and how to confirm it

| Group | Items | Why | How to confirm |
|---|---|---|---|
| Controls on the body | Focus mode selector, ISO dial, shutter-speed dial, aperture ring, exposure compensation dial, viewfinder selector, drive mode (DRIVE button) | A position, not a menu value. The X-T5 keeps drive mode at one byte of the block | Riders in rounds 1 and 2. A photograph records focus mode, drive and exposure mode (section 10) |
| Listed in EDIT/CHECK but stored once (X-T5, helios) | COLOR SPACE, AF ILLUMINATOR, WRAP FOCUS POINT, MF ASSIST, IS MODE, FOCUS CHECK, TOUCH SCREEN MODE | On the X-T5 changing them in a slot moves no slot byte | Riders in rounds 3–7. If a slot byte does move on this body, the item is per slot after all |
| Not offered in a slot | INTERVAL TIMER SHOOTING, PIXEL MAPPING, SELECT / EDIT/SAVE / AUTO UPDATE CUSTOM SETTING | Actions or greyed out | `0x8D9` for the selection; AUTO UPDATE: one change, one download |
| SET UP | USER SETTING (time difference, language, sound & flash), SOUND SETTING, SCREEN SETTING, BUTTON/DIAL SETTING, POWER MANAGEMENT, SAVE DATA SETTING | Camera-wide by nature | One change per download (about 3 minutes each), or as the rider of a round. Worth doing for the goal: TIME DIFFERENCE (rider of round 8), the two shutter-sound items, AUTO POWER OFF, IMAGE DISP., the function-button and quick-menu assignments (their tables are located, section 3.2: one changed assignment names a code) |
| NETWORK/USB SETTING | CONNECTION MODE and the rest | Camera-wide; every USB download necessarily holds the BACKUP RESTORE value | One Bluetooth backup taken in another mode (checklist row 18). Do this before anything edits a global byte |
| Movie menus | All of them | Not covered: this map is for stills | |

## 10. The photo check

Each photograph records how it was taken, so a folder of photographs can check slot bytes with nobody at the menus.

```sh
fuji settings-check-photos <folder> --settings <file.dat> [--json]
```

Offline and read-only: the first bytes of each RAF and JPEG are read; nothing is written. Exit 0, or 3 when a field
is contradicted.

**What it reads** (`ExifReader`; tag numbers and code tables are facts from EXIF 2.32 and from the public exiftool
FujiFilm tag documentation, `CITED`, no code): ISO, shutter time, f-number, exposure program, metering, flash, pixel
size; from the Fujifilm maker note the film simulation, JPEG quality, white balance and its shift, dynamic range,
highlight, shadow, clarity, grain, color chrome and FX blue, focus mode, focus area mode, pre-AF, the two release
priorities, the three AF-C parameters, the shutter that fired, drive, crop, faces found, and the body's running frame
number. The body's internal serial number is skipped at the reader.

**Which slot a frame belongs to.** Exactly one slot of the file must hold the frame's film simulation, and the rest
of the frame's recorded look (dynamic range, white balance and shift, grain, color chrome, FX blue, highlight, shadow,
clarity) must match that slot. Frames whose look differs were taken under other settings and are left out, with the
differences listed. A RAF, its JPEG and renamed copies are one frame (same frame number and capture time).

**What it compares.**

| Field | Photo | Slot |
|---|---|---|
| AUTO ISO maximum, per preset | Highest ISO among the slot's frames | +`0xAD`…+`0xAF`. Confirmed: at least three frames exactly at the maximum and none above. Contradicted: a frame above it |
| AUTO ISO minimum shutter, per preset | Frames in program or aperture priority whose ISO is above its floor (the default, or 250 / 500 for DR200 / DR400) and below the maximum | +`0xB0`…+`0xB2`. Confirmed: at least three such frames with the shutter held at the minimum (or up to a third of a stop faster). Contradicted: a shutter slower than the minimum while ISO was below the maximum |
| Image quality (JPEG part) | Maker-note quality | +`0x32` |
| Image size, aspect ratio | Pixel size of the JPEG, uncropped frames only | +`0x2F`, +`0x31` |
| Focus area mode | AF mode | +`0x84` (skipped when the ALL flag is set) |
| Pre-AF, AF-S and AF-C release priority | Focus settings, priority settings | +`0xA2`, +`0xA3`, +`0xA4` |
| AF-C custom settings | The three recorded parameters | The entries of the selected set in the slot's own tables (+`0x127` and the tables after it) |
| Shutter type (candidate +`0x145`) | The shutter that fired | Only Mechanical or Electronic compare; Mechanical+Electronic allows both |

It also prints what every frame records for which the file has no located byte: focus mode, metering, exposure
mode, drive, flash, faces found, crop. Which AUTO ISO preset a slot uses is not located, so each preset gets its own
lines; presets holding the same values are printed once.

**The verdicts**, and why there are five:

| Verdict | Means |
|---|---|
| confirmed | No frame disagrees, and at least three frames stand behind each of two different values held by different slots. The byte follows the setting |
| agrees, weak | No frame disagrees, but every photographed slot holds the same value (or the second value has fewer than three frames). Any byte that never varies would agree just as well |
| contradicted | At least one frame records another value. The frames are named |
| not enough frames | Fewer than three comparable frames, or (AUTO ISO) the limit never came into play |
| not applicable | No frame can be tied to a slot, or the field cannot be compared |

Assumptions it prints every time: the settings file describes the camera at the time of the photos; the ISO dial was
on A; a photo records the shutter that fired and the faces found, not the menu setting behind them.

**First results** (14 JPEGs from one evening, read against two captures):

- Against the capture taken minutes after the outing: 14 frames tied to three slots (8, 5 and 1). **Contradicted:**
  AF-S release priority at +`0xA3`. **Confirmed:** the AUTO ISO minimum shutter of one slot's first preset. **Agrees,
  weak:** image quality (the second value rests on one frame), image size, aspect ratio, focus area mode, pre-AF, AF-C
  release priority, AF-C custom settings (again one frame for the second value). Recorded without a byte to compare:
  multi metering, single drive, AF-S, program mode, the mechanical shutter, no flash on all 14; a face found in one;
  eight frames cropped by the digital teleconverter.
- Against the current capture, written after the outing: **not applicable**, as it should be. Two slots hold the
  frames' film simulations but with another look (13 frames left out), and no slot holds the third simulation.

For the trip: seven looks with seven different film simulations make every frame attributable. A slot whose AUTO ISO
maximum should be confirmed needs three frames in light dim enough to reach it.

## 11. Corrections to the draft restore notes

The draft notes on the first USB restore (a local draft section 4.8 for FUJIFILM-PROTOCOL.md, not on main) are
corrected here only; the draft itself is untouched.

1. **"13 bytes differed, all … the checksum's low half and the volatile spans."** Thirteen bytes did differ after the
   unchanged upload, but only seven of them are the checksum (2) and volatile bytes (5). Five are the folder-name
   suffix at `0x15BE`, empty before the first restore and filled by the camera after it, and one is the live-only byte
   `0x6E8`. A restore therefore changes global bytes the uploaded file did not hold (section 3.2).
2. **"`K` itself was not the same in every capture that evening."** That holds for the whole-payload sum, which is what
   `fuji settings-probe` prints. With the two volatile spans excluded, as section 4.6 of the protocol document defines
   the checksum, `K` is identical on all ten fw 1.31 downloads across slot edits and three uploads, and differs
   only on the fw 1.10 capture (section 3.2). On one firmware it behaves as a constant; the incremental update stays
   the safer way to write it.

## 12. Appendix: the still-photography menu tree

`CITED FUJIFILM X100VI owner's manual`, online edition (menu list, the four shooting-menu pages for still
photography, and the autofocus, sensitivity, metering and flash pages they point to). Options in the manual's order.
The manual states a default for one item only (ISO AUTO SETTING). "Per slot?" is what is known for this body: **yes**
(a field of section 2 or a pinned look field), **X-T5: no** (helios: stored once on the X-T5), blank (unknown until the
session).

**IMAGE QUALITY SETTING**

| # | Item | Options, in order | Per slot? |
|---|---|---|---|
| 1 | IMAGE SIZE | L, M, S, each in 3:2, 4:3, 16:9, 5:4, 1:1 | yes |
| 2 | IMAGE QUALITY | FINE, NORMAL, FINE+RAW, NORMAL+RAW, RAW | yes |
| 3 | RAW RECORDING | UNCOMPRESSED, LOSSLESS COMPRESSED, COMPRESSED | yes |
| 4 | SELECT JPEG/HEIF | JPEG, HEIF | yes |
| 5 | FILM SIMULATION | PROVIA/STANDARD, Velvia/VIVID, ASTIA/SOFT, CLASSIC CHROME, REALA ACE, PRO Neg. Hi, PRO Neg. Std, CLASSIC Neg., NOSTALGIC Neg., ETERNA/CINEMA, ETERNA BLEACH BYPASS, ACROS (plain, +Ye, +R, +G), MONOCHROME (plain, +Ye, +R, +G), SEPIA | yes |
| 6 | MONOCHROMATIC COLOR | WARM–COOL axis, G–M axis | yes |
| 7 | GRAIN EFFECT | ROUGHNESS: STRONG, WEAK, OFF. SIZE: LARGE, SMALL | yes |
| 8 | COLOR CHROME EFFECT | STRONG, WEAK, OFF | yes |
| 9 | COLOR CHROME FX BLUE | STRONG, WEAK, OFF | yes |
| 10 | SMOOTH SKIN EFFECT | STRONG, WEAK, OFF | yes |
| 11 | WHITE BALANCE | WHITE PRIORITY, AUTO, AMBIENCE PRIORITY, CUSTOM 1, CUSTOM 2, CUSTOM 3, COLOR TEMPERATURE (2500–10000 K), DAYLIGHT, SHADE, FLUORESCENT LIGHT-1, -2, -3, INCANDESCENT, UNDERWATER; each with a fine-tuning shift | yes |
| 12 | DYNAMIC RANGE | AUTO, 100%, 200%, 400% | yes |
| 13 | D RANGE PRIORITY | AUTO, STRONG, WEAK, OFF | yes |
| 14 | TONE CURVE | HIGHLIGHTS −2…+4, SHADOWS −2…+4 | yes |
| 15–18 | COLOR, SHARPNESS, HIGH ISO NR, CLARITY | −4…+4 (CLARITY −5…+5) | yes |
| 19 | LONG EXPOSURE NR | ON, OFF | yes on the X-T5 |
| 20 | COLOR SPACE | sRGB, Adobe RGB | X-T5: no |
| 21 | PIXEL MAPPING | action | no |
| 22 | SELECT CUSTOM SETTING | NOTHING SELECTED, CUSTOM 1…7 | no (`0x8D9`) |
| 23 | EDIT/SAVE CUSTOM SETTING | action: EDIT/CHECK, COPY, ERASE, rename | no |
| 24 | AUTO UPDATE CUSTOM SETTING | ENABLE, DISABLE | no |

**AF/MF SETTING**

| # | Item | Options, in order | Per slot? |
|---|---|---|---|
| 1 | FOCUS AREA | position and frame size (six sizes for a single point) | |
| 2 | AF MODE | SINGLE POINT, ZONE, WIDE/TRACKING, ALL | yes |
| 3 | ZONE CUSTOM SETTING | ZONE CUSTOM 1, 2, 3 (zones are 7×7, 5×5, 3×3 or one of these) | |
| 4 | AF MODE ALL SETTING | which modes ALL cycles through, for AF-S and for AF-C | |
| 5 | AF-C CUSTOM SETTINGS | SET 1…5, SET 6 CUSTOM (TRACKING SENSITIVITY 0–4, SPEED TRACKING SENSITIVITY 0–2, ZONE AREA SWITCHING FRONT, AUTO, CENTER). Set values: 2/0/AUTO, 3/0/CENTER, 2/2/AUTO, 0/1/FRONT, 3/2/AUTO | yes |
| 6 | STORE AF MODE BY ORIENTATION | OFF, FOCUS AREA ONLY, ON | |
| 7 | AF POINT DISPLAY | ON, OFF | yes on the X-T5 |
| 8 | WRAP FOCUS POINT | ENABLE, DISABLE | X-T5: no |
| 9 | NUMBER OF FOCUS POINTS | 117 POINTS, 425 POINTS | yes on the X-T5 |
| 10 | PRE-AF | ON, OFF | yes |
| 11 | AF ILLUMINATOR | ON, OFF | X-T5: no |
| 12 | FACE/EYE DETECTION SETTING | FACE DETECTION ON (EYE OFF, EYE AUTO, RIGHT EYE PRIORITY, LEFT EYE PRIORITY), OFF | yes on the X-T5 |
| 13 | SUBJECT DETECTION SETTING | SUBJECT DETECTION ON (ANIMAL, BIRD, AUTOMOBILE, MOTORCYCLE&BIKE, AIRPLANE, TRAIN), OFF | yes on the X-T5 |
| 14 | AF+MF | ON, OFF | yes on the X-T5 |
| 15 | MF ASSIST | DIGITAL SPLIT IMAGE, DIGITAL MICROPRISM, FOCUS PEAK HIGHLIGHT, OFF | X-T5: no |
| 16 | INTERLOCK MF ASSIST & FOCUS RING | ON, OFF | |
| 17 | FOCUS CHECK | ON, OFF | X-T5: no |
| 18 | INTERLOCK SPOT AE & FOCUS AREA | ON, OFF | yes |
| 19 | INSTANT AF SETTING | AF-S, AF-C | yes on the X-T5 |
| 20 | DEPTH-OF-FIELD SCALE | PIXEL BASIS, FILM FORMAT BASIS | yes on the X-T5 |
| 21 | RELEASE/FOCUS PRIORITY | AF-S: RELEASE, FOCUS. AF-C: RELEASE, FOCUS | yes on the X-T5 |
| 22 | AF RANGE LIMITER | OFF, CUSTOM, PRESET1, PRESET2 | |
| 23 | TOUCH SCREEN MODE | TOUCH SHOOTING, AF, AREA, OFF | X-T5: no |
| 24 | CORRECTED AF FRAME | ON, OFF | |

**SHOOTING SETTING**

| # | Item | Options, in order | Per slot? |
|---|---|---|---|
| 1 | SPORTS FINDER MODE | ON, OFF | yes |
| 2 | PRE-SHOT | ON, OFF (electronic shutter and CH burst only) | yes |
| 3 | SELF-TIMER | 2 SEC, 10 SEC, OFF | yes (`VERIFIED-HW`) |
| 4 | SAVE SELF-TIMER SETTING | ON, OFF | yes |
| 5 | SELF-TIMER LAMP | ON, OFF | yes |
| 6 | INTERVAL TIMER SHOOTING | interval, number of shots, start time | X-T5: no |
| 7 | INTERVAL TIMER SHOOTING EXPOSURE SMOOTHING | ON, OFF | |
| 8 | INTERVAL PRIORITY MODE | ON, OFF | yes |
| 9 | AE BKT SETTING | FRAMES/STEP SETTING, 1 FRAME/CONTINUOUS, SEQUENCE SETTING | |
| 10 | FILM SIMULATION BKT | three film simulations | |
| 11 | FOCUS BKT SETTING | AUTO, MANUAL (FRAMES, STEP, INTERVAL) | |
| 12 | PHOTOMETRY | MULTI, CENTER WEIGHTED, SPOT, AVERAGE | |
| 13 | SHUTTER TYPE | MECHANICAL SHUTTER, ELECTRONIC SHUTTER, MECHANICAL + ELECTRONIC | yes on the X-T5 |
| 14 | FLICKER REDUCTION | ALL FRAMES, FIRST FRAME, OFF | yes |
| 15 | FLICKERLESS S.S. SETTING | ON, OFF | |
| 16 | IS MODE | CONTINUOUS, SHOOTING ONLY, OFF | X-T5: no |
| 17 | ISO AUTO SETTING | AUTO1, AUTO2, AUTO3, each: DEFAULT SENSITIVITY 125–12800, MAX. SENSITIVITY 400–12800, MIN. SHUTTER SPEED 1/2000–30 SEC or AUTO. **Default:** 125; 800 / 3200 / 12800; AUTO | yes |
| 18 | CONVERSION LENS | WIDE, TELE, OFF | |
| 19 | DIGITAL TELE-CONV. | 70mm, 50mm, OFF | |
| 20 | ND FILTER | ON, OFF | |

**FLASH SETTING**

| # | Item | Options, in order | Per slot? |
|---|---|---|---|
| 1 | FLASH FUNCTION SETTING | Control mode TTL, M, commander, OFF; compensation or output; TTL mode FLASH AUTO, STANDARD, SLOW SYNC.; sync 1ST CURTAIN, 2ND CURTAIN | |
| 2 | RED EYE REMOVAL | FLASH, OFF | |
| 3 | TTL-LOCK MODE | LOCK WITH LAST FLASH, LOCK WITH METERING FLASH | |
| 4 | LED LIGHT SETTING | CATCHLIGHT, AF ASSIST, AF ASSIST+CATCHLIGHT, OFF | |
| 5 | COMMANDER SETTING | Gr A, Gr B, Gr C, OFF | |
| 6 | CH SETTING | CH1…CH4 | |
| 7 | Built-In Flash | ON, OFF | |

Camera-wide menus (items only; section 9.1 says how to confirm them). USER SETTING: FORMAT, AREA SETTING, DATE/TIME,
TIME DIFFERENCE (LOCAL, HOME), language, MY MENU SETTING, SENSOR CLEANING, SHUTTER COUNT, SOUND & FLASH (ON, OFF),
FIRMWARE UPDATE, RESET, REGULATORY. SOUND SETTING: AF BEEP VOL., SELF-TIMER BEEP VOL., OPERATION VOL., REC START/STOP
VOLUME, mechanical-shutter volume and sound, electronic-shutter volume and sound (volumes: high, medium, low, mute;
sounds: 1–3), PLAYBACK VOLUME 0–10. SCREEN SETTING: 26 items from VIEW MODE SETTING to Q MENU BACKGROUND. BUTTON/DIAL
SETTING: 19 items from FOCUS LEVER SETTING to LOCK. POWER MANAGEMENT: AUTO POWER OFF (5 MIN, 2 MIN, 1 MIN, 30 SEC, 15
SEC, OFF), PERFORMANCE (BOOST, NORMAL, ECONOMY), EVF/LCD BOOST SETTING, AUTO POWER OFF TEMP. SAVE DATA SETTING: FRAME
NO., EDIT FILE NAME, SELECT FOLDER, COPYRIGHT INFO, GEOTAGGING. NETWORK/USB SETTING: Bluetooth/SMARTPHONE SETTING,
AIRPLANE MODE, NETWORK SETTING, Frame.io Camera to Cloud, CONNECTION MODE, USB POWER SUPPLY/COMM SETTING, INFORMATION,
RESET NETWORK/USB SETTING.

## X-E5 still-photo dial on firmware 1.12

**Experimental, offline only.** Opt in with `--experimental-xe5` in the CLI or
`try XE5FilmDial(data, experimentalFirmware: "1.12")` in Swift.
FS1, FS2 and FS3 are independent of C1–C7. Confirm **1.12** on the camera. The backup header
records the file version (`0100`) and cannot confirm the camera firmware. Start with a fresh,
unaltered backup from that camera. Keep the original for rollback. Both files contain private
camera settings.

Read all three positions, then put only the changes you want in `dial.json`. For example, this
sets FS1 sharpness to −2 and FS3 grain strength to Strong, leaving the grain size alone.

```json
{"FS1":{"sharpness":-2},"FS3":{"grain_strength":"Strong"}}
```

```sh
fuji settings-map before.dat --experimental-xe5 --firmware 1.12 --json
fuji settings-patch before.dat --experimental-xe5 --firmware 1.12 --plan dial.json --out new.dat
fuji settings-map new.dat --experimental-xe5 --firmware 1.12 --slot FS3 --json
```

The commands work offline. The patcher checks the changed bytes, reads back each requested
value and saves a new private file. It refuses to overwrite an existing file. A plan that
changes nothing produces no file.

Use the keys from `settings-map`. Omit unknown values and inactive fields. This dial plan has
its own format. The supported `film_sim` values are `Classic Chrome`, `Classic Neg`,
`Nostalgic Neg` and `Acros`. Acros exposes the two tint axes and preserves the stored color.
Film filter variants and movie settings stay untouched. Set `grain_size` only with grain active.
White balance shifts apply to the selected mode (`Auto`, `Daylight` or `Kelvin`). Include
`kelvin` when switching to Kelvin. Tone and dynamic range edits require `dr_priority` Off.

**Evidence and limits.** [Issue #46](https://github.com/maam00/fujikit/issues/46) and the
[owner's hardware report](https://github.com/zgrimz/fujifilm-ptp-reference/issues/2)
describe one X-E5 using a separate Python editor. The
[offset map](https://github.com/zgrimz/fujifilm-ptp-reference/blob/main/docs/12-settings-file.md)
includes inferred steps from the custom banks. Our Swift tests use synthetic files. The
X-E5 checksum at `0x120` is adjusted by the sum of the byte differences modulo 65,536. This
cannot establish that the original file was intact.

A separate whole-file restore replaces **every setting**. Its model check cannot establish
that the backup came from the same physical camera. The dial editor adds no camera write
permissions. Hardware verification still requires a restart, comparison with the dial menus
and a fresh backup, and a check that C1–C7 match their original values.
