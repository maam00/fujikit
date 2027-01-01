"""Offline evidence checks using public fixtures and synthetic changes only."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from lookup import RECORDS, read_object
from preflight import preflight


def candidate():
    report = read_object(RECORDS / "verified/X100VI-1.32.json")
    report.update(model="X-T5", firmware="4.32", profile="X-T5-4.32", tool_version="0.2.7",
                  backup_sha256="0" * 64, verified_before_run=False)
    return report


class PreflightTests(unittest.TestCase):
    def test_optional_test_look_digest_accepts_legacy_and_current_reports(self):
        legacy = candidate()
        legacy.pop("test_look_sha256", None)
        current = dict(legacy, test_look_sha256="0123456789abcdef" * 4)
        self.assertEqual(preflight(current), preflight(legacy))
        self.assertEqual(preflight(current)["status"], "complete_for_review")
        self.assertFalse(preflight(current)["authorizes_writes"])
        with self.assertRaises(ValueError):
            preflight(dict(current, unexpected=True))

    def test_malformed_test_look_digest_is_rejected(self):
        for value in (None, False, 42, [], {}, "", "a" * 63, "a" * 65, "A" * 64, "x" * 64, "a" * 64 + "\n"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                preflight(dict(candidate(), test_look_sha256=value))

    def test_archive_match_does_not_hide_the_legacy_kelvin_gap(self):
        for path in (RECORDS / "verified").glob("*.json"):
            with self.subTest(path=path.stem):
                result = preflight(read_object(path))
                self.assertEqual(result["archive_match"], "verified_record")
                self.assertFalse(result["authorizes_writes"])
                sweep = result["sweep"]
                if path.stem == "X100VI-1.10":
                    self.assertEqual((sweep["passed"], sweep["expected"]), (39, 40))
                    self.assertEqual(sweep["missing"], {"white_balances": ["Kelvin 5600"]})
                    self.assertEqual(result["status"], "needs_review")
                else:
                    self.assertEqual(sweep["passed"], sweep["expected"])
                    self.assertEqual(result["status"], "complete_for_review")

    def test_webusb_and_preverified_fork_never_become_native(self):
        for stem, issue in [("X-T5-4.32", "macOS"), ("GFX100S-2.13", "blocked")]:
            report = read_object(RECORDS / "community" / (stem + ".json"))
            result = preflight(report)
            self.assertEqual(result["archive_match"], "community_only")
            self.assertEqual(result["sweep"]["passed"], 0)
            self.assertIn(issue, str(result["gaps"]))
            report["coverage"] = candidate()["coverage"]
            report["verified_before_run"] = False
            report["tool_version"] = "0.8.0"
            self.assertEqual(preflight(report)["status"], "needs_review")

    def test_issue_31_grain_comparison_never_excuses_restore_or_restart(self):
        report = candidate()
        report.update(tool_version="0.2.6", result="not_qualified")
        del report["backup_sha256"]
        checks = report["checks"]
        checks["exact_restore"] = {"result": "failed", "detail": "Mismatch at C7 0xd195."}
        checks["restart_persistence"]["result"] = "not_run"
        result = preflight(report)
        self.assertEqual(result["sweep"]["passed"], 40)
        for hint in ("exact_restore", "restart_persistence", "Grain Off", "0.2.7", "digest"):
            self.assertIn(hint, str(result["gaps"]))
        report["tool_version"] = "0.2.7"
        self.assertNotIn("Grain Off", str(preflight(report)["gaps"]))
        self.assertEqual(preflight(report)["status"], "needs_review")

    def test_even_a_complete_unverified_record_is_only_a_review_candidate(self):
        result = preflight(candidate())
        self.assertEqual(result["status"], "complete_for_review")
        self.assertEqual(result["archive_match"], "none")
        self.assertFalse(result["authorizes_writes"])
        for edit in [dict(target="C6"), dict(supervised=False), dict(backup_before_write=False),
                     dict(backup_sha256="short"), dict(transport="wifi"), dict(profile="other"),
                     dict(result="passed_current_session"), dict(result="restart_pending"),
                     dict(restart_probe_sha256="1" * 64), dict(verified_before_run=True),
                     dict(operator="REHEARSAL"), dict(tool_version="0.2.6")]:
            self.assertEqual(preflight({**candidate(), **edit})["status"], "needs_review")
        for name in candidate()["checks"]:
            report = candidate()
            del report["checks"][name]
            self.assertIn(name, str(preflight(report)["gaps"]))

    def test_coverage_checks_values_not_just_counts_or_qualified_flag(self):
        for change in ("duplicate", "missing", "failed", "skipped", "group"):
            report = candidate()
            sweep = report["coverage"]
            group = sweep["grain"]
            if change == "duplicate":
                group["passed"][1] = group["passed"][0]
            if change == "missing":
                group["passed"].pop()
            if change == "failed":
                group["failed"] = ["private-string"]
            if change == "skipped":
                sweep["skipped"] = ["private-string"]
            if change == "group":
                del sweep["grain"]
            result = preflight(report)
            self.assertEqual(result["status"], "needs_review")
            self.assertNotIn("private-string", json.dumps(result))

    def test_cli_redacts_paths_and_report_fields_and_rejects_malformed_data(self):
        def run(path):
            return subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("preflight.py")),
                                   str(path)], capture_output=True, text=True)

        with TemporaryDirectory() as temp:
            path = Path(temp) / "private-string.json"
            report = candidate()
            report["checks"]["write"]["detail"] = "private-string"
            path.write_text(json.dumps(report))
            result = run(path)
            self.assertEqual(result.returncode, 0)
            self.assertNotIn("private-string", result.stdout + result.stderr)
            report["checks"]["write"]["result"] = "failed"
            path.write_text(json.dumps(report))
            self.assertEqual(run(path).returncode, 1)
            report["checks"]["write"]["serial"] = "private-string"
            for payload in [json.dumps(report), '{"serial":"private-string"}',
                            '{"duplicate":1,"duplicate":2}', "private-string", "{" * 10000]:
                path.write_text(payload)
                result = run(path)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, "")
                self.assertNotIn("private-string", result.stderr)
            path.write_text(json.dumps(candidate()))
            link = Path(temp) / "redirect.json"
            link.symlink_to(path)
            self.assertEqual(run(link).returncode, 2)


if __name__ == "__main__":
    unittest.main()
