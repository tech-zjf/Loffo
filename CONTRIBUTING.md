# Contributing to Loffo

Loffo is a native macOS reader for following local files and reviewing Git changes. A contribution should make that workflow faster, easier to follow or more faithful to the source. Discuss new capabilities in an issue before starting a substantial implementation.

## Build and check

Use macOS 14 or later with a compatible full Xcode installation that provides Swift 6 and `swift format`. You also need Python 3.9 or later, Git and network access for the first download of pinned Swift packages. Open `Apps/Loffo/Package.swift` in Xcode or run the following from the repository root.

```sh
scripts/check.sh
python3 scripts/smoke-app.py build/Loffo-Debug.app
open build/Loffo-Debug.app
```

The macOS workflow checks formatting, module imports, localization and dependency notices, then runs behavior tests. It opens a synthetic source file in the relocated Debug app and verifies optimized Release packaging. Both CI bundles use ad-hoc signing and build without an Apple signing certificate. [App builds](Apps/Loffo/README.md)

## Make changes easy to verify

- For a bug, supply the macOS version, Mac architecture, Loffo revision and the smallest example that reproduces it. For a Git mismatch, include line endings and relevant attributes.
- For a source change, follow the [module responsibilities](Packages/LoffoKit/README.md), reuse the appropriate owner and add a test that fails for any defect you fixed.
- For a UI change, check the running app with a wide and a narrow window. Record the appearance and actions you exercised, including keyboard and focus behavior where relevant.
- For a performance change, include the before and after revisions, exact workload and environment, all valid trials and the effect on interaction. Use the [performance protocol](performance/README.md).

Use synthetic fixtures in public reports, screenshots and tests. Trim traces and terminal output to the relevant steps, and remove local paths, credentials and private source. Send suspected security vulnerabilities through [private reporting](SECURITY.md).
