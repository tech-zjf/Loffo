#!/usr/bin/env python3
"""Open a known Swift file in a relocated Debug bundle and verify the native reading surface."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile


def check(app):
    with tempfile.TemporaryDirectory(prefix="loffo-smoke-") as work:
        root = Path(work)
        relocated = root / "Loffo.app"
        # ditto preserves the signed bundle, including extended attributes and symlinks.
        subprocess.run(["ditto", app, relocated], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", relocated], check=True)
        resources = relocated / "Contents/Resources"
        if not (resources / "LICENSE").is_file() or not list(resources.rglob("ThirdPartyGrammars.txt")):
            raise RuntimeError("The packaged licenses are missing")
        project = root / "Example"
        project.mkdir()
        source = "struct Greeting { let message = \"Hello from Loffo\" }\n"
        (project / "Greeting.swift").write_text(source, encoding="utf-8")
        shot = root / "reading.png"
        result = subprocess.run(
            [relocated / "Contents/MacOS/Loffo", "-ApplePersistenceIgnoreState", "YES",
             "--project", project, "--file", "Greeting.swift", "--smoke-screenshot", shot],
            cwd=project, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
            timeout=90, check=True,
        )
        if not re.search(rf"characters={len(source)}\s+textKit2=true", result.stdout):
            raise RuntimeError(f"The packaged native editor did not display Greeting.swift.\n{result.stdout}")
        if not shot.is_file() or not shot.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("The native view capture is missing")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    check(parser.parse_args().app.resolve(strict=True))
    print("Relocated bundle opened Greeting.swift in TextKit 2.")
