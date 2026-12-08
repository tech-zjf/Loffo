# Loffo app

The SwiftUI executable targets macOS 14 and later. Open `Package.swift` in Xcode to work on the app. From the repository root, build a launchable Debug bundle with `scripts/build-app.sh debug`, then run `open build/Loffo-Debug.app`. Debug uses ad-hoc signing by default and has its own bundle identifier, `app.loffo.prototype.debug`.

`LoffoApp.swift` creates shared readers, parsers, caches and the Git runner. Each window gets its own workspace model, file selection and reading position. The package code and its tests live in [LoffoKit](../../Packages/LoffoKit/).

Loffo searches Xcode, Command Line Tools and the standard Homebrew paths when Git is first needed. It probes each executable for `--no-lazy-fetch` so review can stay local. To use a nonstandard installation, set `LOFFO_GIT_EXECUTABLE` to its executable path when launching Loffo. If no candidate is compatible, Files still reads and follows local edits. A Git project shows a recovery message and an ordinary folder opens normally. After installing compatible Git, press **⌘O** and choose the project folder again in the same window. Opening a folder retries a previous discovery failure. File reads and background refreshes reuse the cached result.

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

On a Mac laptop with an awake, unmirrored built-in display, run the local review check against an installed Release, including an ad-hoc development build. The command opens a disposable Git project, marks its first Diff as reviewed, hides Loffo for an external save and checks the updated native text and cleared mark in the original foreground window. The test activates Loffo and uses the desktop’s shared keyboard focus. Run it when the desktop is free. A complete foreground run exits successfully and prints a JSON receipt.

```sh
python3 scripts/release_review.py build/Loffo.app
```

Each local run prints the path to its own `build/review-receipts/run-*/receipt.json`. The receipt keeps the latest raw native report and its phase after the disposable project is removed. After a confirmed return, observed focus loss ends the run as `interrupted` (exit 3). A verified run exits 0. A failed or unverified check exits 1.

Read `focus.active` for the most recent foreground observation, `diffUpdate.matchesSavedText` for the original window’s native text hashes, and `reviewMark.cleared` for its toolbar and sidebar marks after the save. A JSON `null` means the corresponding observation is unavailable. The receipt records the initial mark separately in `initialMarkReviewed`.

## Prepare a signed distribution

The distribution bundle uses the existing identifier `app.loffo.prototype`. During upgrade testing, reopen a previously authorized project and record whether macOS requests folder access again. The GitHub workflow prepares an Apple silicon archive, its SHA-256 checksum and build information. A maintainer publishes the artifacts after testing the downloaded copy.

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

### Hand off a preview download

Wait for **Verify the transferred archive and open its Git review** to finish. This job runs on a fresh macOS runner, downloads the signing job’s artifact by ID and checks the inner ZIP against the digest from that job. Its summary records the tag, commit, archive hash, executable hash and native Diff result. Use the ZIP inside that artifact. Keep that ZIP byte-for-byte intact. In a draft GitHub Release for the same preview tag, attach the ZIP, `SHA256SUMS` and `BUILD-INFO.txt`. Match the tag and commit in the build information to the reviewed candidate.

On a second Apple silicon Mac, use a browser with draft access to download the ZIP. Configure the browser to retain the original ZIP for verification. Check the archive, then test the Finder launch and first review. If draft assets are inaccessible, perform the package checks on the Actions copy and carry the browser and Finder tests over to the pre-release.

After publishing the pre-release, check the public handoff from a maintainer Mac. Run this in the reviewed checkout with the tag, commit and ZIP hash from the successful distribution run.

```sh
python3 scripts/verify-release-archive.py --public-preview "$tag" "$commit" \
  --expected-archive-sha256 "$job_archive_sha256" --check-review
```

This command anonymously resolves the published tag, follows the listed ZIP and manifest download links, then runs the package and native review checks. Its JSON receipt includes the exact public ZIP URL. A missing release or asset exits with an error. [GitHub release metadata](https://docs.github.com/en/rest/releases/releases#get-a-release-by-tag-name)

Then download its ZIP from the version’s Release page in a signed-out browser. Record the browser’s quarantine attribute, then verify the hash, Finder launch and first review on the second Mac before adding a download link to the project’s **Try it** section. Use a new preview tag for a corrected binary.

### Verify the downloaded archive

On the maintainer’s Mac, put the downloaded ZIP, `SHA256SUMS` and `BUILD-INFO.txt` in one directory. From the reviewed checkout, run the command below with the actual release tag and full commit ID. Copy `archiveSHA256` from the successful **Prepare Loffo distribution** job output. This independently identifies which of the signed builds was accepted for testing.

```sh
python3 scripts/verify-release-archive.py "$download_dir" "$tag" "$commit" \
  --expected-archive-sha256 "$job_archive_sha256"
```

The verifier unpacks into a temporary directory, checks the app identifier, version, build, architecture and executable digest, and runs the strict code-signature, stapling and macOS distribution checks. On success, it prints a JSON receipt. Attach it to the acceptance record and match `executableSHA256` to the binary measured in the performance report. Preserve the browser-downloaded ZIP for the independent Finder test. If the browser automatically expands and removes it, download again with a browser configured to retain the original archive. The receipt’s `archiveQuarantine` field records whether macOS marked the original ZIP before extraction (`present`, `absent` or `unverified` if the attribute names could not be read). Keep the receipt from the browser-downloaded copy with its Finder launch result. An Actions or command-line download can have different metadata even when its SHA-256 matches.

To repeat the receiving job on a maintainer Mac with Xcode, add `--check-review` to the verifier. It starts the verified application on a disposable Git fixture and checks the displayed Diff. It dispatches **⌥⌘R** to the actual window, requests a fresh comparison of the same file, and checks that the toolbar and sidebar still show it as reviewed once that version is confirmed. The receiver then replaces the selected file from outside Loffo. It records `gitReview.sameWindowUpdate` after the original window shows the expected new Diff, both reviewed marks clear and the file can be reviewed again. On an available desktop it hides Loffo before saving and brings the original window back to the foreground. This adds `savedWhileAppHidden` and `returnedToForeground` to `gitReview.externalSave`. On a locked desktop the receiver checks a native unified Diff in the background. If the window stays occluded and only the previous mark clears, `sameWindowUpdate.status` remains `unverified`. The foreground round trip also remains `unverified` until exercised on an available desktop. Record the human download, Finder launch, review mark and second edit separately.

In the release notes, link the tagged ZIP and the public [first-review steps](../../README.md#your-first-review). List the Apple silicon requirement, the macOS versions actually exercised on this candidate, English UI, Git requirements, known limitations and the [feedback form](https://github.com/tech-zjf/Loffo/issues/new/choose). Record the tested OS range separately from the bundle’s deployment target.

Launch the downloaded app on a separate Mac. Use Finder to unpack the downloaded ZIP, move Loffo to Applications and open it. In a disposable Git repository with a baseline commit, open Changes before making an edit. Save one edit in your usual editor, select that file in Changes and choose **Mark as reviewed**. Save a second edit with the editor covering Loffo, then bring the same Loffo window back into view. Verify the changed line shows the second edit and **Mark as reviewed** is available again. If the old line or mark persists, record it before manually refreshing or reopening the file. Quit and reopen the project. On a Mac without compatible Git, open a project with a pending change and verify that Files can read it. Install compatible Git, then follow the displayed instructions to open the same folder again with **⌘O**. In the original window, select the file in Changes, verify the edited line and mark it as reviewed. Record the tested macOS version and architecture before stating support for that combination. Hosted CI and notarization alone cannot establish interaction performance or release acceptance. [Performance protocol](../../performance/README.md)
