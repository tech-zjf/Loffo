#!/usr/bin/env python3
"""Report the logical size of regular file entries in each installed macOS app."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess


def measure(bundle):
    with (bundle / "Contents/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    executable = bundle / "Contents/MacOS" / info["CFBundleExecutable"]
    arches = subprocess.check_output(["/usr/bin/lipo", "-archs", executable], text=True).split()
    digest = hashlib.sha256()
    with executable.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)

    size = 0
    count = 0
    directories = [bundle]
    while directories:
        with os.scandir(directories.pop()) as entries:
            for entry in entries:
                metadata = entry.stat(follow_symlinks=False)
                if stat.S_ISDIR(metadata.st_mode):
                    directories.append(entry.path)
                elif stat.S_ISREG(metadata.st_mode):
                    size += metadata.st_size
                    count += 1
    return {
        "app": bundle.stem,
        "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"],
        "mainExecutableArchitectures": arches,
        "mainExecutableSHA256": digest.hexdigest(),
        "regularFiles": count,
        "bytes": size,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apps", type=Path, nargs="+", help="Paths to installed .app bundles")
    args = parser.parse_args()
    print(json.dumps([measure(bundle) for bundle in args.apps], indent=2))
