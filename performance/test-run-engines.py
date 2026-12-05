#!/usr/bin/env python3
"""Protect the engine benchmark's transitive source provenance."""
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import call, patch

from reading_fixture import clean_environment

ROOT = Path(__file__).resolve().parent.parent
SOURCE = "Packages/LoffoKit/Sources/LoffoProcessing/WorkAdmission.swift"
SPEC = importlib.util.spec_from_file_location("run_engines", Path(__file__).with_name("run-engines.py"))
RUN_ENGINES = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUN_ENGINES)


class SourceProvenanceTests(unittest.TestCase):
    def test_only_changed_inputs_have_source_overrides(self):
        env = dict(clean_environment(), GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
        with tempfile.TemporaryDirectory() as directory, patch.dict("os.environ", env, clear=True):
            root = Path(directory)
            source = root / SOURCE
            source.parent.mkdir(parents=True)
            source.write_bytes((ROOT / SOURCE).read_bytes())
            driver_path = "performance/measure-line-diff.swift"
            driver = root / driver_path
            driver.parent.mkdir()
            driver.write_text("// original driver\n")

            def git(*args):
                subprocess.run(["git", "-C", root, *args], check=True)

            git("init", "-q")
            git("add", "--", SOURCE, driver_path)
            git("-c", "user.name=Loffo Test", "-c", "user.email=test@example.invalid",
                "commit", "-qm", "Benchmark fixture")

            with patch.object(RUN_ENGINES, "HERE", driver.parent):
                clean = RUN_ENGINES.source_provenance()
                self.assertEqual(clean["inputsSHA256"][SOURCE], hashlib.sha256(source.read_bytes()).hexdigest())
                self.assertFalse(clean["dirtyMeasuredInputs"])
                self.assertEqual(clean["sourceOverridesUTF8"], {})

                driver.write_text("// modified driver\n")
                driver_only = RUN_ENGINES.source_provenance()
                self.assertTrue(driver_only["dirtyMeasuredInputs"])
                self.assertEqual(driver_only["sourceOverridesUTF8"], {driver_path: driver.read_text()})

                source.write_text("// modified processing dependency\n")
                both = RUN_ENGINES.source_provenance()
                self.assertEqual(both["inputsSHA256"][SOURCE], hashlib.sha256(source.read_bytes()).hexdigest())
                self.assertEqual(both["sourceOverridesUTF8"], {driver_path: driver.read_text(), SOURCE: source.read_text()})


class PrefixMeasurementTests(unittest.TestCase):
    def test_keeps_three_independent_process_distributions(self):
        responses = []
        for process in range(3):
            responses.append(json.dumps({
                "bytesPerSide": 610090,
                "samplesNanoseconds": {
                    "early": [1_000_000 + process * 100_000 + index for index in range(6)],
                    "late": [2_000_000 + process * 100_000 + index for index in range(6)],
                },
            }))
        command = [Path("prefix-driver")]
        with patch.object(RUN_ENGINES.subprocess, "check_output", side_effect=responses) as run:
            result = RUN_ENGINES.measure_prefix_processes(command)

        self.assertEqual(run.call_args_list, [call(command), call(command), call(command)])
        self.assertEqual(len(result["samplesNanoseconds"]["early"]), 3)
        self.assertTrue(all(len(samples) == 6 for samples in result["samplesNanoseconds"]["early"]))
        self.assertAlmostEqual(result["medianOfProcessMediansMs"]["early"], 1.1000025)
        self.assertAlmostEqual(result["medianOfProcessMediansMs"]["late"], 2.1000025)

    def test_rejects_incomplete_prefix_distribution(self):
        response = json.dumps({"bytesPerSide": 610090, "samplesNanoseconds": {"early": [], "late": []}})
        with patch.object(RUN_ENGINES.subprocess, "check_output", return_value=response):
            with self.assertRaisesRegex(ValueError, "Expected six validated prefix timings"):
                RUN_ENGINES.measure_prefix_processes([Path("prefix-driver")])


if __name__ == "__main__":
    unittest.main()
