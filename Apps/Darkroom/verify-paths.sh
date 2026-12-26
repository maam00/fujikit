#!/bin/bash
# Check the actual release files without printing any private paths in build logs.
set -euo pipefail
[[ $# -eq 1 && -e "$1" ]] || exit 2
python3 - "$1" <<'PY'
from pathlib import Path
import sys
import zipfile

root = Path(sys.argv[1])
paths = [b"/Users/", b"/private/var/folders/", b"/var/folders/", b"/home/runner/work/",
         str(Path.cwd().resolve()).encode()]
def check(data):
    if any(path in data or path.decode().encode("utf-16le") in data for path in paths):
        sys.exit("Release contains a local build path.")

if root.suffix == ".zip":
    with zipfile.ZipFile(root) as archive:
        for item in archive.infolist():
            check(item.filename.encode())
            check(archive.read(item))
    sys.exit(0)

for file in root.rglob("*") if root.is_dir() else [root]:
    if file.is_symlink():
        sys.exit("Unexpected symlink inside release payload.")
    if not file.is_file():
        continue
    check(file.read_bytes())
PY
