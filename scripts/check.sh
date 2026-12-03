#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
swift format lint --strict -r Apps/Loffo/Sources Packages/LoffoKit/Sources Packages/LoffoKit/Tests
swift format lint --strict Apps/Loffo/Package.swift Packages/LoffoKit/Package.swift
python3 scripts/test-module-boundaries.py
python3 scripts/check-module-boundaries.py
python3 scripts/check-dependency-notices.py
python3 scripts/export-localizations.py --check
python3 scripts/check-localization-coverage.py
python3 -B performance/test-reading-sampler.py
python3 -B performance/test-reading-idle-summary.py
# Keep time-sensitive cancellation and publication tests isolated from unrelated test workers.
swift test --package-path Packages/LoffoKit --no-parallel --only-use-versions-from-resolved-file
scripts/build-app.sh debug
