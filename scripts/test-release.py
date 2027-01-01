"""Small offline checks for the archive gates. No builds, signing or network."""
import io
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]


class ReleaseChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="release checks ")
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)

    def check_paths(self, archive, accepted):
        result = subprocess.run(["scripts/verify-release-paths.sh", archive], cwd=ROOT, capture_output=True)
        self.assertEqual(result.returncode, 0 if accepted else 1, result.stderr)
        self.assertNotIn(b"private-fixture", result.stderr)

    def test_darkroom_only_for_matching_app_tag(self):
        plist = self.work / "Apps/Darkroom/Info.plist"
        plist.parent.mkdir(parents=True)

        def output(tag):
            return subprocess.check_output(
                [sys.executable, ROOT / "scripts/darkroom-release.py"], cwd=self.work,
                env=dict(os.environ, GITHUB_REF_NAME=tag), stderr=subprocess.PIPE, text=True,
            ).strip()

        self.assertEqual(output("v0.11.0"), "matches=false")
        plist.write_bytes(b"invalid")
        self.assertEqual(output("v0.11.0"), "matches=false")
        for version in (None, "", "0.7.1", "0.11.0"):
            plist.write_bytes(plistlib.dumps({} if version is None else {"CFBundleShortVersionString": version}))
            self.assertEqual(output("v0.11.0"), "matches=true" if version == "0.11.0" else "matches=false")
        for tag in ("0.11.0", "v0.11.0-rc1", "v0.11.01"):
            self.assertEqual(output(tag), "matches=false")

    def test_make_handles_spaces_in_checkout_and_private_prefix(self):
        # Record the exact last linker argument without compiling Swift or
        # installing anything outside this fixture.
        (self.work / "Makefile").write_bytes((ROOT / "Makefile").read_bytes())
        swift = self.work / "swift"
        swift.write_text("""#!/bin/sh
set -eu
for option in "$@"; do last="$option"; done
test "$last" = "$PWD/Sources/fuji/Info.plist"
mkdir -p .build/release
echo fixture > .build/release/fuji
""")
        swift.chmod(0o700)
        env = dict(os.environ, PATH=str(self.work) + os.pathsep + os.environ["PATH"])
        target = self.work / "temporary prefix/bin/fuji"
        for action in ("install", "uninstall"):
            subprocess.run(["make", action, "PREFIX=temporary prefix"], cwd=self.work, env=env,
                           check=True, capture_output=True)
            self.assertEqual(target.exists(), action == "install")

    def test_tarball_checks_uncompressed_member_contents(self):
        archive = self.work / "fuji.tar.gz"
        for data in (b"ordinary", b"/Users/private-fixture", "/Users/private-fixture".encode("utf-16le")):
            with tarfile.open(archive, "w:gz") as output:
                item = tarfile.TarInfo("release/fuji")
                item.size = len(data)
                output.addfile(item, io.BytesIO(data))
            self.check_paths(archive, data == b"ordinary")

    def test_zip_rejects_redirected_members(self):
        archive = self.work / "StudioStarter.zip"
        for name, symlink in (("StudioStarter/source", False), ("../source", False), ("StudioStarter/link", True)):
            with zipfile.ZipFile(archive, "w") as output:
                entry = zipfile.ZipInfo(name)
                if symlink:
                    entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                output.writestr(entry, b"ordinary")
            self.check_paths(archive, name == "StudioStarter/source")

    def test_staged_sidecar_blocks_entire_builder_set(self):
        existing = self.work / "RecipeStarter.zip.sha256"
        existing.write_bytes(b"keep")
        result = subprocess.run([sys.executable, "scripts/package-builders.py", "HEAD", self.work],
                                cwd=ROOT, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"already exists", result.stderr)
        self.assertEqual(list(self.work.iterdir()), [existing])
        self.assertEqual(existing.read_bytes(), b"keep")

    def test_copied_checksum_does_not_verify_the_other_starter(self):
        for name in ("StudioStarter", "RecipeStarter"):
            with zipfile.ZipFile(self.work / f"{name}.zip", "w") as output:
                output.writestr(f"{name}/example", b"ordinary")
        checksum = subprocess.check_output(["shasum", "-a", "256", "RecipeStarter.zip"], cwd=self.work)
        (self.work / "StudioStarter.zip.sha256").write_bytes(checksum)
        (self.work / "RecipeStarter.zip.sha256").write_bytes(checksum)
        result = subprocess.run(["scripts/verify-builders.sh", self.work], cwd=ROOT, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"StudioStarter.zip.sha256", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
