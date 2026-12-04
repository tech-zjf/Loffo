#!/usr/bin/env python3
"""Verify local app-seal checks accept an untrusted signer but reject changed resources."""
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

from reading_fixture import verify_bundle_integrity


class BundleIntegrityTests(unittest.TestCase):
    def test_strict_local_integrity_does_not_claim_certificate_trust(self):
        report = verify_bundle_integrity(Path(sys.argv[1]).resolve(strict=True))
        self.assertEqual(report["status"], "valid")
        self.assertFalse(report["trustEvaluated"])
        self.assertIn("strict-seal", report["checks"])

    def test_changed_resource_breaks_the_bundle_seal(self):
        source = Path(sys.argv[1]).resolve(strict=True)
        with tempfile.TemporaryDirectory(prefix="loffo-integrity-test-") as directory:
            copied = Path(directory) / source.name
            shutil.copytree(source, copied, symlinks=True)
            resource = copied / "Contents/Resources/LoffoMark.png"
            resource.write_bytes(resource.read_bytes() + b"seal regression")
            with self.assertRaisesRegex(ValueError, "integrity check failed"):
                verify_bundle_integrity(copied)


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]])
