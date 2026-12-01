# Loffo app

SwiftUI composition root; Swift Package executable, macOS 14 deployment target. Open `Package.swift` in Xcode or run `../../scripts/build-app.sh release` from this directory.

`LoffoApp.swift` owns shared adapters and per-window models. The root packaging script signs with the only valid Apple Development identity in the login keychain when one is available, keeping macOS folder authorization stable across local rebuilds. Set `LOFFO_CODESIGN_IDENTITY` when multiple identities are installed. A machine without a valid development identity falls back to an ad-hoc signature; distribution signing and notarization remain pending.

Debug only: `Loffo --project <folder> --file <relative path> [--diff] --smoke-screenshot <png>` renders the application's own view tree and exits. Release excludes the capture implementation.
