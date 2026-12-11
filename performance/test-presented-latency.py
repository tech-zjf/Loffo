#!/usr/bin/env python3
"""Build the ScreenCaptureKit probe and exercise its timestamp correlation state machine."""
import subprocess
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PERFORMANCE = ROOT / "performance"


def run(command, *, expected=0):
    result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=120)
    if result.returncode != expected:
        raise AssertionError(
            f"Expected exit {expected}, got {result.returncode}: {' '.join(map(str, command))}\n"
            f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return result


def main():
    with tempfile.TemporaryDirectory(prefix="loffo-presented-latency-check-") as temporary:
        temporary_path = Path(temporary)
        state_test = temporary_path / "state-tests"
        probe = temporary_path / "capture-presented-latency"
        module_cache = temporary_path / "module-cache"
        module_cache.mkdir()
        run([
            "xcrun", "swiftc", "-module-cache-path", str(module_cache),
            "-swift-version", "6", "-O", "-parse-as-library",
            str(PERFORMANCE / "PresentedLatencyCadence.swift"),
            str(PERFORMANCE / "PresentedLatencyClock.swift"),
            str(PERFORMANCE / "PresentedLatencyInput.swift"),
            str(PERFORMANCE / "PresentedLatencyState.swift"),
            str(PERFORMANCE / "PresentedLatencyVisibility.swift"),
            str(PERFORMANCE / "PresentedLatencyWindowIdentity.swift"),
            str(PERFORMANCE / "test-presented-latency-state.swift"), "-o", str(state_test),
        ])
        result = run([str(state_test)])
        if "10 cases passed" not in result.stdout:
            raise AssertionError(f"State regression output missing: {result.stdout}")

        run([
            "xcrun", "swiftc", "-module-cache-path", str(module_cache),
            "-swift-version", "6", "-O", "-parse-as-library",
            str(PERFORMANCE / "PresentedLatencyCadence.swift"),
            str(PERFORMANCE / "PresentedLatencyClock.swift"),
            str(PERFORMANCE / "PresentedLatencyInput.swift"),
            str(PERFORMANCE / "PresentedLatencyState.swift"),
            str(PERFORMANCE / "PresentedLatencyVisibility.swift"),
            str(PERFORMANCE / "PresentedLatencyWindowIdentity.swift"),
            str(PERFORMANCE / "capture-presented-latency.swift"),
            "-framework", "AppKit", "-framework", "ApplicationServices", "-framework", "CoreMedia",
            "-framework", "CryptoKit", "-framework", "ScreenCaptureKit", "-framework", "Vision",
            "-o", str(probe),
        ])
        cli = run([str(probe)], expected=2)
        if "--window-id" not in cli.stderr:
            raise AssertionError(f"CLI validation did not report usage: {cli.stderr}")
    print("presented latency probe: compiler and state regressions passed")


if __name__ == "__main__":
    main()
