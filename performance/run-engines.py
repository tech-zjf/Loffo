#!/usr/bin/env python3
"""Run the optimized line-index and diff drivers against the standard Git fixture."""
import argparse
import hashlib
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

from reading_fixture import clean_environment, fixture_metadata, measurement_environment

HERE = Path(__file__).resolve().parent
DRIVERS = {"read": "measure-reading-lines.swift", "diff": "measure-line-diff.swift",
           "prefix": "measure-diff-prefix.swift"}


def source_provenance():
    """An archived run carries enough source to recreate scoped changes against its pinned commit."""
    root = HERE.parent
    common = ["Packages/LoffoKit/Package.swift", "Packages/LoffoKit/Package.resolved",
              "performance/run-engines.py", "performance/reading_fixture.py", "performance/standard-fixtures.json",
              "performance/engine-samples.json", *["performance/" + name for name in DRIVERS.values()]]
    scoped = [
        *common, "Packages/LoffoKit/Sources/LoffoDomain", "Packages/LoffoKit/Sources/LoffoDiff",
        "Packages/LoffoKit/Sources/LoffoProcessing",
    ]

    def git(*args):
        return subprocess.check_output(["git", "-C", root, *args])

    tracked = git("ls-tree", "-r", "-z", "HEAD", "--", *scoped).split(b"\0")
    baseline = {}
    for entry in filter(None, tracked):
        metadata, name = entry.split(b"\t", 1)
        baseline[name.decode()] = metadata.split()[2].decode()
    current = {raw.decode() for raw in git("ls-files", "-z", "--cached", "--others", "--exclude-standard",
                                         "--", *scoped).split(b"\0")
               if raw and (root / raw.decode()).is_file()}
    manifest, overrides = {}, {}
    for name in sorted(set(baseline) | current):
        if name not in current:
            overrides[name] = None
            continue
        contents = (root/name).read_bytes()
        manifest[name] = hashlib.sha256(contents).hexdigest()
        oid = hashlib.sha1(b"blob " + str(len(contents)).encode() + b"\0" + contents).hexdigest()
        if oid != baseline.get(name):
            overrides[name] = contents.decode("utf-8")
    return {"commit": git("rev-parse", "HEAD").decode().strip(), "inputsSHA256": manifest,
            "sourceOverridesUTF8": overrides, "dirtyMeasuredInputs": bool(overrides)}



def build_drivers(work, args):
    build = ["swift", "build", "--package-path", HERE.parent / "Packages/LoffoKit", "-c", "release",
             "--only-use-versions-from-resolved-file"]
    if args.build_system:
        build += ["--build-system", args.build_system]
    if args.scratch_path:
        build += ["--scratch-path", args.scratch_path]
    subprocess.run([*build, "--target", "LoffoDiff"], check=True, stdout=sys.stderr)
    products = Path(subprocess.check_output([*build, "--show-bin-path"], text=True).strip())
    native = (products / "Modules/LoffoDiff.swiftmodule").is_file()

    def objects(module):
        if not native:
            return [products / f"{module}.o"]
        # The map excludes stale objects from sources removed since an earlier incremental build.
        outputs = json.loads((products / f"{module}.build/output-file-map.json").read_text())
        return [entry["object"] for source, entry in outputs.items() if source]

    modules = products / "Modules" if native else products
    flags = ["swiftc", "-O", "-parse-as-library", "-I", modules]
    domain = objects("LoffoDomain")
    processing = objects("LoffoProcessing")
    diff = objects("LoffoDiff")
    subprocess.run([*flags, "-swift-version", "6", "-package-name", "loffokit", *domain,
                    HERE / "measure-reading-lines.swift", "-o", work / "read"], check=True)
    for name in ("diff", "prefix"):
        subprocess.run(
            [*flags, *domain, *processing, *diff, HERE / DRIVERS[name], "-o", work / name],
            check=True)
    return "native" if native else "swiftbuild"


def checked_run(command, counts, sample_key, sample_count):
    result = json.loads(subprocess.check_output(command))
    for key, expected in counts.items():
        if result.get(key) != expected:
            raise ValueError(f"{key}: expected {expected}, got {result.get(key)}")
    samples = result[sample_key]
    if len(samples) != sample_count or not all(type(value) is int and value > 0 for value in samples):
        raise ValueError(f"Expected {sample_count} positive nanosecond timings for {sample_key}")
    return samples


def measure_prefix_processes(command, process_count=3):
    """Keep six validated early/late samples from each independent process."""
    process_samples = {"early": [], "late": []}
    for _ in range(process_count):
        result = json.loads(subprocess.check_output(command))
        if result.get("bytesPerSide") != 610090 or set(result.get("samplesNanoseconds", {})) != {
            "early", "late"
        }:
            raise ValueError("Unexpected long common-prefix fixture or distribution")
        for kind in process_samples:
            samples = result["samplesNanoseconds"][kind]
            if len(samples) != 6 or not all(type(value) is int and value > 0 for value in samples):
                raise ValueError(f"Expected six validated prefix timings for {kind}")
            process_samples[kind].append(samples)
    return {
        "bytesPerSide": 610090,
        "samplesNanoseconds": process_samples,
        "medianOfProcessMediansMs": {
            kind: median(median(samples) for samples in runs) / 1e6
            for kind, runs in process_samples.items()
        },
    }


def measure(args, work):
    env = clean_environment()
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null")
    fixture = fixture_metadata(args.fixture, env)
    base = work / "base.ts"
    current = work / "working.ts"
    base.write_bytes(subprocess.check_output(["/usr/bin/git", "-C", args.fixture, "show", "HEAD:reading.ts"], env=env))
    current.write_bytes((args.fixture / "reading.ts").read_bytes())
    # Both drivers use the same immutable inputs even if the source fixture is edited during a build.
    for path, key in [(base, "baseSHA256"), (current, "sha256")]:
        if hashlib.sha256(path.read_bytes()).hexdigest() != fixture[key]:
            raise ValueError(f"{path.name} changed since fixture validation")

    environment = measurement_environment()
    source = source_provenance()
    backend = build_drivers(work, args)
    archive = json.loads((HERE / "engine-samples.json").read_text())
    expected_read = archive["decodeAndIndex"]
    expected_diff = archive["compareLines"]
    read_counts = {"bytes": fixture["bytes"], "lineStarts": expected_read["lineStarts"],
                   "sumOfOffsets": expected_read["sumOfUTF16Offsets"]}
    diff_counts = {"beforeBytes": base.stat().st_size, "afterBytes": fixture["bytes"],
                   "linesAddedRemoved": [fixture["lines"], expected_diff["added"], expected_diff["removed"]]}
    runs = {"decodeAndIndex": [], "compareLines": []}
    for _ in range(3):
        runs["decodeAndIndex"].append(checked_run(
            [work / "read", current], read_counts,
            "nanoseconds", len(expected_read["after"][0])))
        runs["compareLines"].append(checked_run(
            [work / "diff", base, current], diff_counts,
            "comparisonNanoseconds", len(expected_diff["after"][0])))
    prefix = measure_prefix_processes([work / "prefix"])
    if source_provenance() != source or measurement_environment() != environment:
        raise ValueError("Source or measurement environment changed during the run")
    return {"source": source, "environment": environment, "longCommonPrefix": prefix,
            "driverBinariesSHA256": {name: hashlib.sha256((work/name).read_bytes()).hexdigest() for name in DRIVERS},
            "recipe": {"optimization": "-O", "configuration": "release", "freshProcesses": 3,
                       "buildSystemRequested": args.build_system or "toolchain default"},
            "buildSystem": backend, "swift": subprocess.check_output(["swift", "--version"], text=True).strip(),
            "fixture": {key: fixture[key] for key in ("baseTree", "changesSHA256", "baseSHA256", "sha256", "lines", "bytes", "tracked", "changed")},
            "verifiedCounts": {"decodeAndIndex": read_counts, "compareLines": diff_counts},
            "samplesNanoseconds": runs,
            "medianOfProcessMediansMs": {key: median(map(median, groups)) / 1e6 for key, groups in runs.items()}}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path, help="Standard repository from generate-standard.py")
    parser.add_argument("--build-system", choices=("native", "swiftbuild"), help="Default: installed toolchain's backend")
    parser.add_argument("--scratch-path", type=Path, help="Optional SwiftPM build directory")
    args = parser.parse_args()
    try:
        with TemporaryDirectory(prefix="loffo-engines-") as folder:
            print(json.dumps(measure(args, Path(folder)), indent=2))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
