"""Emit the release job output from the tagged checkout, before switching to main."""
import os
from pathlib import Path
import plistlib
import sys
from xml.parsers.expat import ExpatError


def matches(tag):
    try:
        with Path("Apps/Darkroom/Info.plist").open("rb") as file:
            info = plistlib.load(file)
    except (OSError, ValueError, plistlib.InvalidFileException, ExpatError):
        print("::warning::Cannot read Darkroom's Info.plist. Skipping app publication.", file=sys.stderr)
        return False
    version = info.get("CFBundleShortVersionString") if isinstance(info, dict) else None
    return isinstance(version, str) and bool(version.strip()) and tag == f"v{version}"


if __name__ == "__main__":
    print("matches=true" if matches(os.environ.get("GITHUB_REF_NAME")) else "matches=false")
