import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from lookup import RECORDS, lookup


class CatalogTests(unittest.TestCase):
    def test_exact_strings_and_model_constraints(self):
        self.assertEqual(lookup("X100VI", "1.10")["status"], "verified_record")
        for pair in [("X100VI", "1.1"), ("X100V", "1.10"), ("X100VI", "1.33"), ("X100", "1.10")]:
            self.assertEqual(lookup(*pair)["status"], "unverified")
        self.assertIn("1.10", lookup("X100VI", "1.1")["verified_firmware"])
        constraints = lookup("X100V", "3.01")["evidence"]
        self.assertEqual(constraints["tone_step"], 1)
        self.assertIn("0xD198", constraints["skipped_slot_properties"])
        self.assertIn("Auto Ambience", constraints["unavailable_white_balances"])
        self.assertEqual(lookup("X-T30 III", "1.10")["status"], "verified_record")

    def test_success_in_port_or_fork_stays_community_only(self):
        for model, firmware in [("GFX100S", "2.13"), ("X-T5", "4.32")]:
            self.assertEqual(lookup(model, firmware), {
                "status": "community_only", "report": f"community/{model}-{firmware}.json",
                "verified_firmware": [],
            })
        self.assertEqual(lookup("GFX100S II", "2.13")["status"], "unverified")

    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "records"
        shutil.copytree(RECORDS, self.root)
        self.catalog = self.root / "usb-slots-v1.json"

    def test_rejects_malformed_ambiguous_and_redirected_entries(self):
        original = self.catalog.read_text()
        for change in [
            lambda c: c.update(format="future"),
            lambda c: c["verified"].append(c["verified"][0]),
            lambda c: c["verified"][0].update(firmware=1.12),
            lambda c: c["verified"][0].update(record="community/GFX100S-2.13.json"),
            lambda c: c["verified"][0].update(tone_step=True),
            lambda c: c["verified"][0].update(slot_count=6),
        ]:
            catalog = json.loads(original)
            change(catalog)
            self.catalog.write_text(json.dumps(catalog))
            with self.assertRaises(ValueError):
                lookup("X100VI", "1.10", self.root)
        self.catalog.write_text('{"format":"duplicate",' + original[1:])
        with self.assertRaisesRegex(ValueError, "duplicate"):
            lookup("X100VI", "1.10", self.root)

    def test_cli_distinguishes_missing_evidence_from_failed_validation(self):
        def run(model, firmware):
            return subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("lookup.py")),
                                   model, firmware, "--records", str(self.root)], text=True, capture_output=True)

        self.assertEqual(run("X100VI", "1.10").returncode, 0)
        self.assertEqual(run("X-T5", "4.32").returncode, 1)
        self.assertEqual(run("X-T5", "4.31").returncode, 1)
        record = self.root / "verified/X100VI-1.10.json"
        data = json.loads(record.read_text())
        data["checks"]["restart_persistence"]["result"] = "not_run"
        record.write_text(json.dumps(data))
        result = run("X100VI", "1.10")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, "")
        self.assertIn("inconsistent USB evidence", result.stderr)
