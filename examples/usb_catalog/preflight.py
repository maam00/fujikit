"""Check one local USB qualification record for review. No camera or network access."""

import datetime
import json
from pathlib import Path
import re
import sys

from lookup import CHECKS, RECORDS, lookup, read_object, unique_keys


# Mirrors CameraCompatibility. These labels only describe reports. They do
# not give this example any way to connect to a camera or authorize writes.
KNOWN_SEVEN = {"X100VI", "X-T5", "X-E5", "X-T50", "X-T30 III", "X100V", "X-T4"}
DISCOVERED_COUNT = {"X-H2", "X-H2S", "X-S20", "X-M5", "GFX100 II", "GFX100S II", "GFX100RF"}
TEXT_FIELDS = {
    "schema_version", "profile", "model", "firmware", "transport", "tool", "host", "date",
    "operator", "target", "test_look", "result", "private_material", "next",
}
FLAGS = {"supervised", "backup_before_write", "verified_before_run"}
GROUPS = ("film_simulations", "white_balances", "grain", "color_chrome", "color_chrome_fx_blue")


def strings(values):
    if not isinstance(values, list) or any(not isinstance(v, str) for v in values):
        raise ValueError("Expected a string array")
    return values


def fields(obj, allowed):
    if not isinstance(obj, dict) or not obj.keys() <= allowed:
        raise ValueError("Unexpected report fields")


def sweep(report, gaps):
    # Derive the expected value labels and model exclusions from trusted
    # native fixtures. The earlier X100VI 1.10 record omitted Kelvin.
    reference = {"X-T4": "X-T4-2.12", "X100V": "X100V-3.01"}.get(report["model"], "X100VI-1.32")
    expected = read_object(RECORDS / "verified" / (reference + ".json"))["coverage"]
    actual = report.get("coverage", {})
    fields(actual, {*GROUPS, "result", "skipped"})
    missing, total, failed = {}, 0, 0
    for key in GROUPS:
        group = actual.get(key, {})
        fields(group, {"passed", "failed"})
        passed = strings(group.get("passed", []))
        required = set(strings(expected[key]["passed"]))
        total += len(required)
        if required.difference(passed):
            missing[key] = sorted(required.difference(passed))
        if len(passed) != len(set(passed)) or set(passed) - required:
            gaps.append(f"{key}: duplicate or unexpected values")
        failed += len(strings(group.get("failed", [])))
        if actual and set(group) != {"passed", "failed"}:
            gaps.append(f"{key}: incomplete group")
    skipped = strings(actual.get("skipped", []))
    if not actual:
        gaps.append("Missing full value sweep.")
    else:
        if actual.get("result") != "passed" or failed or missing:
            gaps.append("Full sweep did not pass every expected value.")
        if "skipped" not in actual or sorted(skipped) != sorted(expected["skipped"]):
            gaps.append("Review skipped values against the documented model exclusions.")
    # Only labels from the trusted reference are included in output.
    return {"expected": total, "passed": total - sum(map(len, missing.values())),
            "failed": failed, "skipped": len(skipped), "missing": missing}


def preflight(report):
    """Return fixed findings and counts only. Never echo submitted text."""
    fields(report, TEXT_FIELDS | FLAGS | {"checks", "coverage", "not_covered", "backup_sha256",
                                         "tool_version", "restart_probe_sha256", "test_look_sha256"})
    if (not all(isinstance(report.get(k), str) and report[k].strip() for k in TEXT_FIELDS)
            or not all(type(report.get(k)) is bool for k in FLAGS)
            or report["schema_version"] != "dialin.camera-hardware-evidence.v1"
            or not re.fullmatch(r"[0-9]+\.[0-9]+", report["firmware"])):
        raise ValueError("Invalid evidence schema")
    if "test_look_sha256" in report:
        digest = report["test_look_sha256"]
        if not isinstance(digest, str) or not re.fullmatch("[0-9a-f]{64}", digest):
            raise ValueError("Invalid test look digest")
    strings(report["not_covered"])
    datetime.date.fromisoformat(report["date"])
    model, firmware = report["model"], report["firmware"]
    catalog = lookup(model, firmware)
    source = (catalog["evidence"]["record"] if catalog["status"] == "verified_record"
              else catalog.get("report"))
    archived = catalog["status"] if source and report == read_object(RECORDS / source) else "none"
    gaps = []
    if model == "GFX100S":
        gaps.append("GFX100S native qualification is blocked. C6 fork evidence is community only.")
    elif model in DISCOVERED_COUNT:
        gaps.append("Maintainer must independently confirm the detected slot count and last target.")
    elif model not in KNOWN_SEVEN:
        gaps.append("No native qualification path for this model in this example.")
    elif report["target"] != "C7":
        gaps.append("Expected the last slot C7.")
    if report["profile"] != "".join(model.split()) + "-" + firmware:
        gaps.append("Profile does not match the exact model and firmware.")
    if (report["tool"] != "fuji qualify-usb" or report["transport"] != "usb"
            or not re.fullmatch(r"macOS [0-9]+(?:\.[0-9]+){1,2}", report["host"])):
        gaps.append("Missing native macOS fuji qualify-usb evidence.")
    if not report["supervised"] or "rehears" in report["operator"].lower():
        gaps.append("Owner supervision on a physical camera is required.")
    if not report["backup_before_write"]:
        gaps.append("Missing backup-before-write evidence. Keep the backup private.")
    # Some public reports redact the digest. Still explain their other gaps.
    if not re.fullmatch("[0-9a-f]{64}", report.get("backup_sha256", "")):
        gaps.append("Backup digest missing or redacted. Check the original record locally.")
    if report["verified_before_run"] and catalog["status"] != "verified_record":
        gaps.append("Prior verification is inconsistent with the native catalog.")
    if report["result"] != "qualified" or "restart_probe_sha256" in report:
        gaps.append("Expected a final qualified record after the restart check.")

    checks = report["checks"]
    fields(checks, set(CHECKS))
    for name in CHECKS:
        check = checks.get(name, {})
        fields(check, {"result", "detail"})
        if not isinstance(check.get("detail", ""), str):
            raise ValueError("Invalid check detail")
        if check.get("result") == "failed":
            gaps.append(f"{name} failed.")
        elif check.get("result") == "not_run":
            gaps.append(f"{name} was not run.")
        elif check.get("result") != "passed" or not check.get("detail", "").strip():
            gaps.append(f"{name} has missing or invalid evidence.")

    version = report.get("tool_version", "")
    if not re.fullmatch(r"[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}", version):
        if archived != "verified_record":
            gaps.append("Missing or unsupported native tool version.")
    elif tuple(map(int, version.split("."))) < (0, 2, 7):
        restore = checks.get("exact_restore", {})
        if restore.get("result") == "failed" and "0xd195" in restore.get("detail", "").lower():
            gaps.append("Possible legacy Grain Off comparison (#31). Restore remains failed. Keep the backup.")
        if model == "X-T5" and firmware == "4.32":
            gaps.append("X-T5 4.32 needs native evidence from 0.2.7 or newer including restart.")
    coverage = sweep(report, gaps)
    return {"status": "needs_review" if gaps else "complete_for_review",
            "archive_match": archived, "authorizes_writes": False, "sweep": coverage, "gaps": gaps}


def main(args):
    if len(args) != 1 or args[0] in ("--help", "-h"):
        print("Usage: python3 -B examples/usb_catalog/preflight.py record.json")
        return 0 if len(args) == 1 else 2
    try:
        path = Path(args[0])
        if path.is_symlink() or not path.is_file() or path.stat().st_size > 262144:
            raise ValueError("Expected a small regular file")
        report = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_keys)
        result = preflight(report)
    except (OSError, ValueError, KeyError, TypeError, RecursionError):
        # Errors from paths, JSON and report fields may themselves contain private data.
        print("Invalid local report or reference data. Use the final v1 record only.", file=sys.stderr)
        return 2
    print(json.dumps(result, indent=2))
    return int(bool(result["gaps"]))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
