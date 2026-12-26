"""Look up exactly one model and firmware in a local FujiKit evidence bundle."""

import argparse
import json
from pathlib import Path
import sys

RECORDS = Path(__file__).resolve().parents[2] / "records"
CHECKS = ("write", "readback", "exact_restore", "restart_persistence")


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON key")
        result[key] = value
    return result


def read_object(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"expected a local file: {path.name}")
    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_keys)
    if not isinstance(data, dict):
        raise ValueError(f"expected an object: {path.name}")
    return data


def verify_entry(root, entry):
    model, firmware = entry["model"], entry["firmware"]
    if not all(isinstance(s, str) and s and "/" not in s and "\\" not in s for s in (model, firmware)):
        raise ValueError("expected exact model and firmware strings")
    expected = f"verified/{model}-{firmware}.json"
    if entry["record"] != expected or (root / "verified").is_symlink():
        raise ValueError("unexpected hardware record location")

    # A community report can also say "qualified". Only follow the reviewed index.
    evidence = read_object(root / expected)
    count, step = entry["slot_count"], entry["tone_step"]
    if not (type(count) is int and 1 <= count <= 7
            and type(step) in (int, float) and step in (0.5, 1)
            and evidence["schema_version"] == "dialin.camera-hardware-evidence.v1"
            and evidence["model"] == model and evidence["firmware"] == firmware
            and evidence["date"] == entry["tested"] and evidence["target"] == f"C{count}"
            and evidence["transport"] == "usb" and evidence["result"] == "qualified"
            and evidence["supervised"] is True and evidence["backup_before_write"] is True
            and all(evidence["checks"][key]["result"] == "passed" for key in CHECKS)):
        raise ValueError(f"inconsistent USB evidence: {expected}")
    for key in ("skipped_slot_properties", "unavailable_film_simulations", "unavailable_white_balances"):
        if not isinstance(entry[key], list) or not all(isinstance(item, str) for item in entry[key]):
            raise ValueError(f"invalid {key}")
    return model, firmware


def lookup(model, firmware, root=RECORDS):
    """Return evidence for display. A record never grants permission to write."""
    catalog = read_object(root / "usb-slots-v1.json")
    if catalog["format"] != "fujikit.usb-slot-evidence.v1" or not isinstance(catalog["verified"], list):
        raise ValueError("expected the v1 USB slot catalog")
    pairs = {}
    for entry in catalog["verified"]:
        key = verify_entry(root, entry)
        if key in pairs:
            raise ValueError("duplicate model and firmware")
        pairs[key] = entry

    pair = model, firmware
    if pair in pairs:
        return {"status": "verified_record", "evidence": pairs[pair]}
    result = {"status": "unverified", "verified_firmware": sorted(fw for body, fw in pairs if body == model)}
    # Iterate public reports instead of constructing paths from user input.
    community = root / "community"
    if community.is_dir() and not community.is_symlink():
        for path in community.glob("*.json"):
            report = read_object(path)
            if (report["model"], report["firmware"]) == pair:
                result.update(status="community_only", report=f"community/{path.name}")
                break
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model")
    parser.add_argument("firmware", help="exact version including trailing zeros")
    parser.add_argument("--records", type=Path, default=RECORDS, help="local records directory")
    args = parser.parse_args()
    try:
        result = lookup(args.model, args.firmware, args.records)
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f"Invalid evidence bundle: {error}", file=sys.stderr)
        return 2
    print(json.dumps(result, indent=2))
    return 0 if result["status"] == "verified_record" else 1


if __name__ == "__main__":
    sys.exit(main())
