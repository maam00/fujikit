#!/bin/bash
# Run the built CLI on synthetic inputs only, keeping local paths out of CI logs.
set -euo pipefail
if [[ $# -ne 1 || ! -f "$1" || ! -x "$1" ]]; then
    echo "Usage: verify-camera-examples.sh PATH_TO_FUJI" >&2
    exit 2
fi

python3 -I - "$1" <<'PY'
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

fuji = str(Path(sys.argv[1]).resolve())
step = "setup"

def run(*args, status=0):
    # Every invocation, even a negative test, specifies rehearsal.
    result = subprocess.run([fuji, args[0], "--rehearse", *args[1:]], cwd=root,
                            capture_output=True, timeout=45)
    assert result.returncode == status, f"unexpected exit status {result.returncode}"
    return result.stdout

def batch(status=0):
    report = json.loads(run("develop", "--out", "batch output", "--json", status=status))
    assert report["format"] == "fujikit.develop-report.v1" and report["mode"] == "rehearsal"
    assert report["preview"] is False and report["notReached"] == 0 and not report.get("stopped")
    assert len(report["jobs"]) == 2
    return report["jobs"]

def check_file(path, size):
    assert path.is_file() and not path.is_symlink() and path.stat().st_size == size > 0
    data = path.read_bytes()
    if path.suffix.lower() == ".raf":
        assert data.startswith(b"FUJIFILMCCD-RAW")
    else:
        assert data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9")
    return data

try:
    with tempfile.TemporaryDirectory(prefix="fuji-rehearsal-") as tmp:
        root = Path(tmp).resolve()
        step = "rejected arguments"
        run("shoot", "--dest", "rejected", "--rehearse", status=1)
        run("shoot", "--dest", "rejected", "--iso", "400", status=1)
        run("develop", "--out", "rejected", "--dry-run", status=1)
        run("develop", "--out", "rejected", "--render-timeout", "0", status=1)
        assert not any(root.iterdir())

        step = "shoot receipt and pair"
        receipt = json.loads(run("shoot", "--dest", "capture output", "--json"))
        assert receipt["rehearsal"] is True and receipt["frames"] == 1
        paths = [Path(f["path"]) for f in receipt["files"]]
        assert sorted(p.name for p in paths) == ["REHEARSAL.JPG", "REHEARSAL.RAF"]
        assert paths[0].parent == paths[1].parent
        for path, item in zip(paths, receipt["files"]):
            assert path.resolve().parent.parent == root / "capture output"
            check_file(path, item["bytes"])

        step = "develop receipt and checksums"
        output = root / "batch output"
        jobs = batch()
        assert output.resolve() == output and not (output / "develop.json").is_symlink()
        manifest = json.loads((output / "develop.json").read_bytes())["files"]
        assert len(manifest) == 2 and set(manifest) == {j["file"] for j in jobs}
        for job in jobs:
            name = job["file"]
            assert Path(name).name == name and name.endswith(".REHEARSAL.jpg")
            assert job["status"] == "rendered" and min(job["width"], job["height"]) > 0
            data = check_file(output / name, job["bytes"])
            assert manifest[name]["rehearsal"] is True and manifest[name]["bytes"] == len(data)
            assert manifest[name]["sha256"] == hashlib.sha256(data).hexdigest()

        step = "develop resume"
        before = {p: p.stat().st_mtime_ns for p in output.iterdir()}
        assert batch() == [{"file": j["file"], "status": "done"} for j in jobs]
        assert before == {p: p.stat().st_mtime_ns for p in output.iterdir()}

        step = "develop refuses to overwrite a modified output"
        changed = output / jobs[0]["file"]
        damaged = b"x" * changed.stat().st_size
        assert changed.resolve() == changed
        replacement = root / "modified-fixture"
        replacement.write_bytes(damaged)
        replacement.replace(changed)
        assert {j["status"] for j in batch(status=1)} == {"failed", "done"}
        assert changed.read_bytes() == damaged
except Exception as error:
    sys.exit(f"Camera example check failed during {step} ({type(error).__name__}).")

print("Offline camera examples passed: argument checks, paired capture, batch checksums, resume and overwrite refusal.")
PY
