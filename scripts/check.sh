#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
module_cache=$(mktemp -d "${TMPDIR:-/tmp}/loffo-swift-module-cache.XXXXXX")
test_scratch=$(mktemp -d "${TMPDIR:-/tmp}/loffo-swift-test.XXXXXX")
debug_scratch=$(mktemp -d "${TMPDIR:-/tmp}/loffo-swift-debug.XXXXXX")
trap 'rm -rf "$module_cache" "$test_scratch" "$debug_scratch"' EXIT
export SWIFTPM_MODULECACHE_OVERRIDE="$module_cache"
swift format lint --strict -r Apps/Loffo/Sources Packages/LoffoKit/Sources Packages/LoffoKit/Tests
swift format lint --strict -r performance
swift format lint --strict Apps/Loffo/Package.swift Packages/LoffoKit/Package.swift
python3 scripts/test-module-boundaries.py
python3 -B scripts/test-release-archive.py
python3 scripts/check-module-boundaries.py
python3 scripts/check-dependency-notices.py
python3 scripts/export-localizations.py --check
python3 scripts/check-localization-coverage.py
python3 -B performance/test-reading-sampler.py
python3 -B performance/test-reading-idle-summary.py
python3 -B performance/test-active-trace.py
python3 -B performance/test-run-engines.py
python3 -B performance/test-retained-window-resources.py
python3 -B performance/test-presented-latency.py
# Keep time-sensitive cancellation and publication tests isolated from unrelated test workers.
swift test --package-path Packages/LoffoKit --scratch-path "$test_scratch" \
    --no-parallel --only-use-versions-from-resolved-file
LOFFO_SWIFT_SCRATCH_PATH="$debug_scratch" scripts/build-app.sh debug
python3 -B performance/test-bundle-integrity.py "$root/build/Loffo-Debug.app"
