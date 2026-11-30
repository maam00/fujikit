# Claude Code / Codex Skill: Driving Fujifilm Cameras with `fuji`

Drop this file into your coding agent's skills directory (or reference it in `CLAUDE.md` / `AGENTS.md`) to let your agent plan Fujifilm film-simulation palettes and load them safely via `fuji`.

---

```markdown
---
name: fujikit
description: Inspect, back up, plan, and safely load Fujifilm C1–C7 film-simulation recipes, import photos, or run in-camera RAW conversion using the `fuji` CLI.
---

# FujiKit Camera Workflow

Use the `fuji` CLI (from FujiKit) whenever the user asks to inspect their Fujifilm camera, plan film-simulation recipes for a shoot, load recipes into custom slots `C1`–`C7`, try a live look, import photos, or convert RAF files on-camera.

## Safety Rules (Always Follow)

1. **Always inspect first:** Run `fuji info` and `fuji show` before proposing slot assignments so you know what the user already has in `C1`–`C7`.
2. **Ask before overwriting slots:** Confirm which slots are free or replaceable before running `fuji load`. Never overwrite slots the user marks as favorites/protected.
3. **Never touch raw `.dat` backups in git repos:** Keep backups in `./backups/` (gitignored) or outside the repo — `.dat` files contain camera serial numbers.
4. **Never use experimental BLE restore flags** (`--i-understand-this-is-experimental`) unless the user explicitly asks for an experimental hardware test.

## Recipe JSON Schema

Write recipes to a JSON file before calling `fuji load <file.json>` or `fuji look-live <file.json>`:

```json
[
  {
    "name": "Street Chrome",
    "film_sim": "Classic Chrome",
    "grain": "Weak Small",
    "color_chrome": "Weak",
    "color_chrome_fx_blue": "Off",
    "white_balance": "Daylight",
    "kelvin": 0,
    "wb_shift_r": 2,
    "wb_shift_b": -3,
    "dynamic_range": "DR200",
    "highlight": -0.5,
    "shadow": 1.0,
    "color": 1,
    "sharpness": -1,
    "noise_reduction": -4,
    "clarity": 0,
    "why": "Crisp muted daylight street look with gentle warm cast"
  }
]
```

### Valid Values

- `name`: 1–14 printable ASCII characters
- `film_sim`: `Provia`, `Velvia`, `Astia`, `Pro Neg Hi`, `Pro Neg Std`, `Monochrome`, `Monochrome+Ye`, `Monochrome+R`, `Monochrome+G`, `Sepia`, `Classic Chrome`, `Acros`, `Acros+Ye`, `Acros+R`, `Acros+G`, `Eterna`, `Classic Neg`, `Eterna Bleach Bypass`, `Nostalgic Neg`, `Reala Ace`
- `grain`: `Off`, `Weak Small`, `Strong Small`, `Weak Large`, `Strong Large`
- `color_chrome` / `color_chrome_fx_blue`: `Off`, `Weak`, `Strong` (ignored for monochrome sims)
- `white_balance`: `Auto`, `Daylight`, `Kelvin`, `Shade`, `Incandescent`, `Fluorescent 1`–`3`, `Underwater` (set `kelvin` 2500–10000 in steps of 10 when `Kelvin`, otherwise `0`)
- `wb_shift_r` / `wb_shift_b`: integers `-9` to `+9`
- `dynamic_range`: `DR100`, `DR200`, `DR400`
- `highlight` / `shadow`: `-2.0` to `+4.0` in `0.5` steps
- `color` / `sharpness` / `noise_reduction`: integers `-4` to `+4`
- `clarity`: integers `-5` to `+5` (note: non-zero clarity adds a brief save pause on camera)

## Common Commands

```sh
# Check camera connection and current C1–C7 slots
fuji info
fuji show

# Back up all 7 slots
fuji backup

# Load recipes into C1–C7 (takes fresh backup + verifies readback)
fuji load plan.json

# Test a single look live without changing C1–C7
fuji look-live look.json --snapshot before.json
fuji look-restore before.json

# Pull recent full-size JPEGs wirelessly over Wi-Fi
fuji import-wifi --last 10

# Render a RAF using the camera's real X-Processor
fuji rawconv DSCF0001.RAF --recipe look.json
```
```
