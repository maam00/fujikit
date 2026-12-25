---
name: fujikit
description: Inspect, back up, diff, plan, and safely load Fujifilm C1-C7 film-simulation recipes, import photos wirelessly via ReadOnlyPTP, run in-camera RAW conversion, or count frames shot per film simulation in a photo folder, using the `fuji` CLI or `fuji mcp` server.
---

# FujiKit Camera Workflow

Use `fuji` (or the `fuji mcp` MCP tools) whenever the user wants to inspect a Fujifilm camera, spot setting drift across `C1`-`C7`, plan film-simulation recipes for a shoot, load recipes into `C1`-`C7`, change one setting of one slot, try a live look, pull photos over Wi-Fi without XApp, render `.RAF` files on the camera's X-Processor, or count how many frames in a photo folder were shot with each film simulation.

## Safety Rules (Always Follow)

1. **Inspect before changing anything:** Run `fuji info --json`, `fuji show --json`, or `fuji diff --json` (or MCP `fuji_info` / `fuji_show` / `fuji_diff`) first so you know what the user already has in `C1`-`C7` and whether their firmware is verified for writes.
2. **Preview diffs and ask before overwriting slots:** Run `fuji diff plan.json` (or `fuji load plan.json --dry-run`) and confirm which slots the user wants to replace before writing. Never overwrite favorite or protected slots. The same goes for `fuji set`: confirm the slot and the change with the user first.
3. **Never commit raw `.dat` backups:** Keep backups in `./backups/` (gitignored) or outside repositories because `.dat` files contain camera serial numbers and network credentials.
4. **Never use experimental Bluetooth restore flags** (`--i-understand-this-is-experimental`) unless the user explicitly asks for an experimental lab test.

## Projection and proposal-only sessions

Use `fuji project <file> --to slot --model X100VI --firmware <version> --strict --json` or `fuji_project` to flag losses before proposing a look. Check unresolved fields and write authorization separately. RAW projection needs the shot DR as `--base-dr` for a meaningful ceiling. The default synthetic base is DR100.

With `fuji mcp --proposal-only`, use `fuji_propose_load` (recipes and slots) or `fuji_propose_set` (slot and changes). Pass protected slots and a fresh `backup_path` for offline work. Both tools return the proposal and review summary inline. Show the operator the plan, digest, policy and expiry. Stop there.

The trusted operator saves just the `proposal` object, reviews it with `fuji apply-proposal <file> --dry-run` and records the approved digest separately. Live application requires `fuji apply-proposal <file> --expect-digest <SHA256>`. Use the independently approved digest. DR step-down also requires the proposal to permit it and the operator to supply `--allow-dr-step-down`. Never switch servers to get around an omitted tool. If a proposal expires or slots drift, prepare a new proposal for review.

## Recipe JSON Schema

Save recipes to a JSON file before running `fuji diff <file.json>`, `fuji load <file.json>`, or `fuji rawconv --recipe <file.json>` (a single recipe object, an array of 1-7 recipes, `{"looks":[...]}`, or `{"plan":{"looks":[...]}}`). `fuji look-live <file.json>` takes a file holding ONE recipe.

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
    "why": "Balanced daylight street look with warm highlights"
  }
]
```

### Valid Field Values

- `name`: 1 to 14 printable ASCII characters
- `film_sim`: `Provia`, `Velvia`, `Astia`, `Pro Neg Hi`, `Pro Neg Std`, `Monochrome`, `Monochrome+Ye`, `Monochrome+R`, `Monochrome+G`, `Sepia`, `Classic Chrome`, `Acros`, `Acros+Ye`, `Acros+R`, `Acros+G`, `Eterna`, `Classic Neg`, `Eterna Bleach Bypass`, `Nostalgic Neg`, `Reala Ace`
- `grain`: `Off`, `Weak Small`, `Strong Small`, `Weak Large`, `Strong Large`
- `color_chrome` / `color_chrome_fx_blue`: `Off`, `Weak`, `Strong` (skipped for monochrome simulations)
- `white_balance`: `Auto`, `Auto Ambience`, `Daylight`, `Kelvin`, `Shade`, `Incandescent`, `Fluorescent 1` to `3` (set `kelvin` 2500 to 10000 in steps of 10 when `Kelvin`; optional or `0` otherwise)
- `wb_shift_r` / `wb_shift_b`: integers `-9` to `+9`
- `dynamic_range`: `DR100`, `DR200`, `DR400`
- `highlight` / `shadow`: `-2.0` to `+4.0` in `0.5` steps
- `color` / `sharpness` / `noise_reduction`: integers `-4` to `+4`
- `clarity`: integers `-5` to `+5` (non-zero clarity adds a brief save pause on camera)

## Common Commands

```sh
# Inspect body, firmware, and current C1-C7 banks as JSON (live or offline from a backup JSON).
# Use --recipes to export clean Recipe[] JSON directly.
fuji info --json
fuji show --json
fuji show backups/slots-2026-12-24.json --recipes

# Offline, read-only: extract a Recipe JSON from any unedited SOOC Fujifilm JPEG or .RAF MakerNote
fuji extract DSCF0001.JPG --json
fuji extract DSCF0001.JPG --recipe > extracted.json

# Spot setting drift across C1-C7 on camera, or preview changes before writing
fuji diff
fuji diff plan.json
fuji diff backup-a.json backup-b.json --json

# Back up all 7 slots
fuji backup

# Preview and load recipes into C1-CN, or target specific slots while protecting others
fuji load plan.json --dry-run
fuji load plan.json --slots 5,6,7 --protect 1,2
fuji load street-chrome.json --slot 7 --protect 1,2,3

# Change one or a few settings of ONE slot and keep the rest of it (same keys and values as the recipe JSON).
# Backs up C1-C7 first, writes through the same writer as load, reads back, prints before -> after and the
# undo command. Refuses, with nothing written, if the edit would change anything that wasn't asked for.
# --dry-run only checks the keys and values (no camera). Quote values with spaces.
fuji set --slot 1 white_balance=Auto --dry-run
fuji set --slot 1 white_balance=Auto
fuji set --slot 3 film_sim="Classic Chrome" wb_shift_r=2 wb_shift_b=-3

# EXPERIMENTAL: try a single look on the live shooting state. look.json must hold ONE recipe object,
# not an array. Only the film simulation write is hardware-verified on the X100VI; whether live changes
# get saved into the selected C slot is unknown. Tell the user this and run --dry-run first.
fuji look-live look.json --dry-run
fuji look-live look.json --snapshot before.json
fuji look-restore before.json

# Pull recent full-size JPEGs wirelessly over Wi-Fi (read-only on the camera via ReadOnlyPTP).
# The Mac's Wi-Fi moves to the camera's network for the duration, so this machine is offline until it
# ends. Ask the user before running it. USB must be unplugged.
fuji import-wifi --last 10

# Render a RAF using the camera's real X-Processor (single recipe or multi-recipe pack)
fuji rawconv DSCF0001.RAF --recipe look.json

# Offline, read-only: frames shot per film simulation in a folder of camera files, overall and per shooting day
# (a RAF+JPG pair is one frame). --kept takes a folder of chosen files or a text/JSON list of file names and
# prints kept/shot. No camera needed.
fuji look-counts ~/Pictures/shoot --json
fuji look-counts ~/Pictures/shoot --kept ~/Pictures/shoot-picks --json
```

### Reading look counts honestly

`fuji look-counts` gives counts, not a ranking. Which film simulation was on the camera depends on the subject, the place and the day, so kept/shot for one simulation is not a "hit rate" for that look, and a look used on one day or one trip says little. When you report these numbers: always give kept together with shot (never a percentage alone), repeat the report's `note`, and do not call one look better than another on these numbers.

## MCP Server Mode

For the full catalog, configure `fuji mcp` (stdio JSON-RPC 2.0) to call `fuji_info`, `fuji_show`, `fuji_diff`, `fuji_backup`, `fuji_settings_probe`, `fuji_extract`, `fuji_look_counts`, `fuji_project`, `fuji_propose_load`, `fuji_propose_set`, `fuji_load`, `fuji_set`, `fuji_restore`, `fuji_look_live`, `fuji_look_restore`, `fuji_import_wifi`, and `fuji_rawconv` directly with structured schemas. `fuji_load`, `fuji_diff`, `fuji_look_live`, and `fuji_rawconv` accept inline recipe JSON as well as file paths, and `fuji_load` supports `slots` and `protected_slots`.
