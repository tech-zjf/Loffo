# Loffo app

The SwiftUI executable targets macOS 14 and later. Open `Package.swift` in Xcode to work on the app. From the repository root, build a launchable Debug bundle with `scripts/build-app.sh debug`, then run `open build/Loffo-Debug.app`. Debug uses ad-hoc signing by default and has its own bundle identifier, `app.loffo.prototype.debug`.

`LoffoApp.swift` creates shared readers, parsers, caches and the Git runner. Each window gets its own workspace model, file selection and reading position. The package code and its tests live in [LoffoKit](../../Packages/LoffoKit/).

To use a nonstandard Git installation, set `LOFFO_GIT_EXECUTABLE` to its executable path when launching Loffo.

## Local Release build

Run `scripts/build-app.sh release` from the repository root. The script stages and verifies the bundle before installing it at `build/Loffo.app`. It uses the single available Apple Development identity and the existing local identifier `app.loffo.prototype`, so repeated builds can retain macOS folder permissions. Set `LOFFO_CODESIGN_IDENTITY` to the desired identity hash if several are installed.

For an isolated optimized build without a development identity, set `LOFFO_ALLOW_ADHOC_RELEASE=1`. macOS may ask for folder access after each ad-hoc rebuild. Set `LOFFO_BUILD_OUTPUT` to an absolute directory to keep isolated bundles out of `build/`.

## Verify the bundled app

Run this from the repository root after a Debug build. The smoke script relocates the bundle, verifies its signature and license resources, opens a synthetic Swift file and checks that the native editor displays it.

```sh
python3 scripts/smoke-app.py build/Loffo-Debug.app
```

To capture a specific view, pass a project and relative filename to the Debug executable. Add `--diff` to capture a changed file in review mode. Save real evidence with a fixture you can share.

```sh
build/Loffo-Debug.app/Contents/MacOS/Loffo \
  --project "$PWD" --file Packages/LoffoKit/Sources/LoffoDiff/LineDiff.swift \
  --smoke-screenshot /tmp/loffo-reading.png
```

## Prepare a signed distribution

The distribution bundle keeps the existing identifier `app.loffo.prototype`, preserving macOS folder permissions across upgrades. The GitHub workflow prepares an Apple silicon archive, its SHA-256 checksum and build information. A maintainer publishes the artifacts after testing the downloaded copy.

### GitHub owner setup

1. Protect `main` and require the macOS check for pull requests. Add a tag ruleset for `v*` so only release maintainers can create release tags and those tags cannot be moved or deleted.
2. Create a `distribution` environment limited to tags matching `v*`. Add required reviewers. Disable self-approval if the repository has a second release maintainer. Store signing and notarization secrets only in this environment. [GitHub deployment environments](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)
3. Add the configuration below. The certificate must include its private key, and both the certificate and notarization account must belong to the same Apple Developer team.

| Type | Name | Value |
| --- | --- | --- |
| Variable | `DEVELOPER_ID_SHA1` | Certificate SHA-1 identity hash reported by `security find-identity -v -p codesigning` |
| Variable | `APPLE_TEAM_ID` | Apple Developer Team ID |
| Secret | `DEVELOPER_ID_P12_BASE64` | Base64 of the password-protected Developer ID Application PKCS#12 export |
| Secret | `DEVELOPER_ID_P12_PASSWORD` | Password for that export |
| Secret | `NOTARY_APPLE_ID` | Apple Account used for notarization |
| Secret | `NOTARY_APP_SPECIFIC_PASSWORD` | App-specific password for that account |

Dispatch **Prepare Loffo distribution** on a `vMAJOR.MINOR.PATCH` or `vMAJOR.MINOR.PATCH-preview.N` tag pointing at a reviewed commit on `main`. The workflow must already be on the default branch. Use `gh workflow run distribution.yml --ref <tag>` with the actual tag. The workflow reruns CI, signs with hardened runtime and a secure timestamp, asks Apple to notarize the bundle, staples the ticket and runs macOS's distribution assessment. [Apple notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

To prepare the same artifacts locally, use a clean full checkout at the tag, a Developer ID Application identity and an existing `notarytool` keychain profile. Set `LOFFO_CODESIGN_IDENTITY` and `LOFFO_NOTARY_PROFILE` in the shell and run `scripts/release-app.sh <tag>`. If using a dedicated Keychain for both, set `LOFFO_CODESIGN_KEYCHAIN` to its path. Artifacts appear under `build/releases/<tag>/` after all checks pass.

### Verify the downloaded archive

Verify the archive alongside its checksum, then expand it and confirm that macOS accepts the downloaded bundle. Substitute the downloaded ZIP filename for `Loffo-VERSION-arm64.zip` below.

```sh
shasum -a 256 -c SHA256SUMS
ditto -x -k Loffo-VERSION-arm64.zip .
xcrun stapler validate Loffo.app
syspolicy_check distribution Loffo.app
```

Launch the downloaded app on a separate Mac. Open a disposable folder, then check reading, Changes and Diff. Record the tested macOS version and architecture before stating support for that combination. Hosted CI and notarization alone cannot establish interaction performance or release acceptance. [Performance protocol](../../performance/README.md)
