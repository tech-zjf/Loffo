# Loffo app

The SwiftUI executable targets macOS 14 and later. Open `Package.swift` in Xcode to work on the app. From the repository root, build a launchable Debug bundle with `scripts/build-app.sh debug`, then run `open build/Loffo-Debug.app`.

`LoffoApp.swift` creates shared readers, parsers, caches and the Git runner. Each window gets its own workspace model, file selection and reading position. The package code and its tests live in [LoffoKit](../../Packages/LoffoKit/).

To use a nonstandard Git installation, set `LOFFO_GIT_EXECUTABLE` to its executable path when launching Loffo.

## Local Release build

Run `scripts/build-app.sh release` from the repository root. The script stages and verifies the bundle before installing it at `build/Loffo.app`. It uses the single available Apple Development identity. Set `LOFFO_CODESIGN_IDENTITY` to the desired identity hash if several are installed. For a disposable build without a development identity, run `LOFFO_ALLOW_ADHOC_RELEASE=1 scripts/build-app.sh release`. macOS may request folder access again after an ad-hoc rebuild. Distribution signing and notarization are pending.

## Capture a real app view

Run this from the repository root after a Debug build. Add `--diff` to capture a changed file in review mode. The Debug executable renders its own content view and exits after saving the PNG.

```sh
build/Loffo-Debug.app/Contents/MacOS/Loffo \
  --project "$PWD" --file Packages/LoffoKit/Sources/LoffoDiff/LineDiff.swift \
  --smoke-screenshot /tmp/loffo-reading.png
```
