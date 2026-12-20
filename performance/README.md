# Loffo performance measurements

Measurements recorded 1–20 December 2026 on an Apple M5 with 16 GiB RAM, macOS 26.7.1 (25G241), arm64. The engine builds used Swift 6.4 with optimization. Measurements below cover different parts of the experience.

## Single-window Release foreground idle · 19–20 December 2026

On 19–20 December 2026, an ad-hoc arm64 Release built from `main` (`ebd8636`, executable SHA-256
`9a72dd9510cdbbfe0a257a684f6d1721dd781757c84e0900c20a6f6a38f7e788`, bundle integrity 2/2 passed)
completed all three single-window foreground idle modes (**3/3** rounds each, **9** valid rounds total across
two boot sessions) on Display 1 (120 Hz, AC Power, unlocked console) against freshly generated 10,000-file /
100-change / 20,000-line (1.12 MiB, 80,000 syntax spans) `Lof00` standard fixtures. Each round ran in a fresh
process at 1,280 × 720 pt, verified native document/Git/syntax readiness, settled for 30 seconds, and recorded
13 unobstructed foreground checkpoints over 60 seconds via `proc_pid_rusage-v4`.

| Mode (single unobstructed 1,280 × 720 window) | Date / Display mode | Valid rounds | Physical footprint, 3-round median (MiB) | Per-round medians (MiB) | 60 s idle CPU, 3-round median | Idle child processes |
| --- | --- | ---: | ---: | --- | ---: | ---: |
| `reading` | 19 Dec · 1,512 × 982 @ 120 Hz | 3/3 | **84.02** | 84.02 / 105.47 / 82.99 | **0.0009 s** (0.001% core) | 0 |
| `unified` Diff (100 changes / 100 hunks) | 19 Dec · 1,512 × 982 @ 120 Hz | 3/3 | **131.84** | 131.84 / 116.55 / 145.13 | **0.0021 s** (0.003% core) | 0 |
| `side-by-side` Diff (100 changes / 100 hunks) | 20 Dec · 1,800 × 1,169 @ 120 Hz | 3/3 | **136.64** | 135.39 / 136.64 / 138.84 | **0.0025 s** (0.004% core) | 0 |

Official `summarize-reading-idle.py` audit records: [19 December (`reading` + `unified`)](single-window-foreground-2026-12-19.json) · [20 December (`side-by-side`)](single-window-side-by-side-2026-12-20.json).
Because `side-by-side` ran in a separate boot session and display scaling mode, the two records are archived separately rather than merged into one session group.
Remaining open gates: formal unobstructed five-window `fiveShared` / `fiveDistinct` (18 rounds; requires a display able to tile five unobstructed windows at minimum size), matched VS Code / Zed single-window controls (`run-editor-reading.py` was updated to stop passing unsupported `--new` to `Zed.app/Contents/MacOS/zed`), and input-to-presented-frame latency (`capture-presented-latency` exited with window-obstruction detection during capture). G1–G4 remain open.

## Editor groups and wide tables · 13 December 2026

[Per-process measurements](editor-groups-2026-12-13.json) include 48 runs of the 64-file workload
and six single-window diagnostics with 256 files. All runs used an Apple M5 with 16 GiB of RAM,
macOS 26.7.1 (25G241) and Swift 6.4. The comparison starts from local changes on top of `511b753`.
It covers three stages of the same implementation. We first isolated tab controls, then limited
mounted tabs to the viewport, reused the active TextKit surface, and avoided rebuilding unchanged
sidebar rows. The last 12 processes repeat the workload after the file history, bookmark and Git fixes.

Use the Swift Testing command in the 10 December section. Each fresh process hosts 1,200 × 660 pt
AppKit windows with Release optimization, test diagnostics and deterministic visibility. One window
visits 64 different 1,025-line Swift files of about 57 KiB each. Preview replaces one tab and pinned
keeps all tabs. In the five-window runs, four other projects each keep one file open. Splitting
displays file 1 beside file 64. All runs counted one native editor per window and one more after splitting.

Medians across three fresh processes per row in the final verification run. Physical footprint includes the
test host. CPU is process time between samples 1 and 64. Timings start at model selection and
end when the native text view contains the target text, checking every 10 ms with a layout pass.
The table reports the median of each process's nearest-rank p50 / p95 / p99. With eight revisits
both upper percentiles pick the slowest sample.

| Windows | Mode | 1 / 8 / 32 / 64 files (MiB) | Split (MiB) | CPU (s) | 64 first visits (ms) | 8 revisits (ms) |
| ---: | --- | --- | ---: | ---: | --- | --- |
| 1 | Preview | 50.6 / 52.6 / 59.0 / 61.3 | 79.4 | 2.00 | 25 / 51 / 76 | 24 / 25 / 25 |
| 1 | Pinned | 50.7 / 53.8 / 59.4 / 61.0 | 78.2 | 2.05 | 25 / 54 / 76 | 24 / 25 / 25 |
| 5 | Preview | 101.2 / 103.0 / 109.8 / 113.0 | 132.7 | 2.10 | 25 / 49 / 61 | 25 / 26 / 26 |
| 5 | Pinned | 101.0 / 104.8 / 111.2 / 116.5 | 133.1 | 2.18 | 25 / 58 / 64 | 25 / 25 / 25 |

Isolating tab controls alone left the 64-tab footprint at 130.4 MiB in one window and 179.8 MiB
in five. After editor reuse and the viewport and sidebar changes, those medians fell to 61.3 MiB
and 116.3 MiB. CPU time fell from 3.53 and 3.65 s to 2.03 and 2.19 s. Revisit p50 fell from 43
to 25 ms in both configurations. The table above gives the independent final rerun. Differences
between pinned tabs and previews include run-to-run variation.

For a longer diagnostic run set `LOFFO_TAB_EXTENDED=1` with `LOFFO_TAB_WINDOWS=1`. These runs
include a count of live editors via weak references and discard caches after file 256 before
splitting. There was one process per mode per stage. With 256 pinned tabs, footprint before
discard fell from 257.33 MiB with only the tab viewport change to 80.34 MiB after reusing the
editor and 64.58 MiB after limiting sidebar updates. CPU time between files 1 and 256 went from
19.51 to 18.53 to 8.10 s. The final preview run used 62.16 MiB and 7.81 s. These diagnostics
do not establish a long-term memory ceiling.

A separate Debug component probe mounted a 128-column, 16-row Markdown table in a 640 × 800 pt
native window. From host creation to layout of the first column, the number of mounted rich text views
went from 2,048 on `511b753` to 112 with column virtualization. Incremental footprint went from
173.83 to 18.55 MiB and CPU time from 5,427 to 305 ms. One sample per version. The subsequent
Release-optimized tests exercised the last column, the bottom right corner and the return trip.

The [Release preflight](matrix-preflight-2026-12-13.json) verified the executable after
ZIP extraction and five distinct Git fixtures with 10,000 tracked paths and 100 changes each.
The collector stopped before launch on battery power. The console was locked and the display
asleep. All 27 foreground idle rounds remain outstanding. The test host figures above cannot
establish production app footprint, foreground frame times or G1–G4 acceptance.

## Markdown table column widths · 10 December 2026

On macOS 26.7.1 arm64, a Debug layout probe used a 240-row, eight-column Chinese table. Sampling the header and first 16 rows took a mean of 14.54 ms on the main thread. Measuring inline code widths across the table took a mean of 15.26 ms on a background worker. The view reuses the sampled widths while scrolling.

In a separate 1,210 × 790 pt Release window, a wheel event moved the 256-row table. At the bottom the last row intersected the viewport, and returning to the top made the first row visible again. Frame presentation times were not sampled.

## Editor tabs and split panes · 10 December 2026

On macOS 26.7.1 arm64, each test process opened 64 distinct Swift files in the same order. Each file had 1,025 lines and approximately 57 KiB of UTF-8 text. The single-window run used one 1,200 × 660 pt native window. The five-window run kept four additional projects open, each displaying one Swift file. All groups shared the syntax pool, preview cache, editor content indexes and read admission. The two modes either replaced one preview or kept every visited tab. The final step opened file 1 in a second pane.

Physical footprint in MiB, median of three fresh processes per cell. File counts refer to the window doing the switching. CPU seconds cover the interval between the first and 64th samples and include the test runner.

| Windows | Tabs in active window | 1 file | 8 files | 32 files | 64 files | With second pane | CPU seconds |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | preview | 50.3 | 58.7 | 88.2 | 116.3 | 130.4 | 3.11 |
| 1 | pinned | 50.2 | 59.3 | 93.0 | 113.8 | 127.8 | 3.26 |
| 5 | preview | 100.3 | 114.0 | 137.7 | 168.0 | 179.3 | 3.22 |
| 5 | pinned | 100.3 | 114.5 | 143.2 | 171.8 | 180.6 | 3.42 |

Native editor count stayed at one per project and increased by one after splitting. The preview cache defaults to 32 entries and 32 MiB. Process footprint also includes TextKit, SwiftUI, syntax work, allocator high-water marks and the test runtime. The paired runs measure the extra cost of keeping tabs for files visited in both cases.

Elapsed milliseconds from file selection until the matching text could be read from the native text view. Each column reports the median of three per-run percentiles. The first pass contains 64 selections. The revisit covers eight recently opened files, so its p95 and p99 both pick the slowest of eight.

| Windows | Tabs | First visit p50 / p95 / p99 | Revisit p50 / p95 / p99 |
| ---: | --- | --- | --- |
| 1 | preview | 42 / 61 / 79 | 34 / 38 / 38 |
| 1 | pinned | 44 / 66 / 81 | 35 / 42 / 42 |
| 5 | preview | 43 / 61 / 67 | 34 / 39 / 39 |
| 5 | pinned | 47 / 63 / 81 | 36 / 43 / 43 |

Swift Testing hosted the native workspace with Release optimization and test diagnostics enabled. The window reported a deterministic visible lifecycle. The desktop was locked and the display asleep. Readiness was sampled every 10 ms. These figures establish native text availability and process memory for this fixture. Foreground frame presentation, production app footprint and the G1–G4 release gates remain unverified.

Reproduce from the repository root. Run each cell in a fresh process, choosing 1 or 5 for the window count and preview or pinned for the tab mode.

```sh
LOFFO_TAB_WINDOWS=5 LOFFO_TAB_MEMORY=pinned swift test -c release -Xswiftc -DDEBUG \
  --package-path Packages/LoffoKit --no-parallel --filter nativeEditorCountFollows
```

**7 December current working-tree verification:** `scripts/check.sh` passed with **547 Swift tests**, formatting, module/dependency/localization checks, performance-tool regressions, Debug build and bundle-integrity validation; one optional system probe was skipped. After the indexed Changes-path lookup change, the arm64 ad-hoc Release passed strict local seal and designated-requirement verification; executable SHA-256 `80c4025b95a35f2fcd740a023931ef8c98ddf7ec5772c77f78f0643d1f91a1b0`, with 23,051,316 regular-file bytes. This Release is bound to five fresh standard fixtures under `/private/tmp/loffo-current-candidate-80c4025b-20261207/candidate.json`; its machine-generated empty matrix is `matrix.json` and reports 0 groups / 27 required rounds missing. A new read-only session probe returned `consoleAvailable: false`, `mainDisplayAwake: false`, `screenLocked: null`, and `sessionDictionaryAvailable: false`; the formal runner was not invoked, so no app or competitor was launched. No fresh runtime samples or supported 60% claim exist. This app is not Developer ID signed or notarized.

**7 December Changes lookup path:** the selected-file Diff path now reads metadata through the repository Changes snapshot's path index. The former path searched the full array separately for conflict, unsupported Git type, deletion and mode-change checks; those checks now share one dictionary lookup. The index is rebuilt only when file contents of the listing change and is cleared with the listing. A regression exercises a 10,000-file snapshot and verifies lookup, snapshot retention and clearing. Full `scripts/check.sh` passed with 547 Swift tests; the Release hash above was rebuilt and passed strict ad-hoc seal, designated-requirement and bundle-integrity checks. This reduces repeated O(n) scans to one O(1) lookup per selected path by construction; no end-to-end latency improvement is claimed without runtime measurement.

**7 December comparison worker ownership change:** ordinary Diff task creation, cancellation and baseline-lease retention now live in `WorkspaceComparisonSession`; `WorkspaceModel` keeps request validity, presentation and workspace orchestration. A regression invalidates an active Diff and confirms cancellation. The full gate passed with 544 Swift tests and Debug bundle-integrity 2/2; the current source was then rebuilt as an ad-hoc Release with executable SHA-256 `77e9fe1b3f8f35d37a66c81d7d7b2b6185a7baf3b35bbc7bcffc8496133d5d03`. No GUI/performance sample was produced.

**7 December workspace opening ownership change:** `WorkspaceOpenSession` now owns the cancellable open task, its workspace epoch, initial-listing retry count and structural/content events received while opening. Replaced the equivalent fields in `WorkspaceModel`; existing listing-generation and root-identity checks remain in the coordinator. Three state regressions cover epoch retirement, the two-retry bound/follow-up scan and event classification. The full gate passed with 547 Swift tests, and the current-source Release executable is `e2376f17bdaa8d1bf3ffa418940ea8be52a430ead41110d93d0a6387fbdacba9`. This refactor has no measured performance result.

**7 December internal-display trial:** the foreground runner opened that Release on display ID 1 (1280 × 720 pt) and verified the standard Lof00 repository, 10,000 tracked files, 100 changed files, `reading.ts`, Git monitoring and 80,000 syntax spans; it settled for 30 seconds. The first resource observation found a full-display `CUALockScreenGuardian` window above the test window and invalidated the run before recording any CPU or memory samples. The runner cleaned up the app. The console remained available and the screen awake; the lock-state field was `null`, so this was not evidence of a locked Mac. The trial records are under `/private/tmp/loffo-runtime-single-20261207/trial-0/`. The sampler was not changed to ignore the privacy overlay. Inner-display geometry also cannot fit five unobstructed minimum-size windows; the full five-window matrix runner correctly refuses before launch. No valid runtime sample was added.

**7 December previous-candidate fixture preparation:** the superseded Releases (`145ff679…` and `e2376f17…`) were bound to earlier fixtures. Use the current `80c4025b…` binding above. No app was launched during those preparations. The internal display can support a single-window sample, but not the formal five-visible-window layout; a five-project cohort is a separately labeled diagnostic and cannot satisfy G1–G4. External display 3 remains untouched.

**7 December main-source foreground preflight:** the merged main tree `21143aa718842bdca0536c83bacb0045981d0607` was checked out cleanly and built as an arm64 ad-hoc Release. The executable SHA-256 is `42bc186aafdf1325888478e79dcd2523c360d01b3ca57f62fc24ee642a4d09a4`; strict local signature verification passed. Five standard fixtures were generated and bound to this executable; each has 10,000 tracked paths, 100 changed files and a 1,120,000-byte / 20,000-line active document. The documented matrix runner then stopped at its console preflight: the read-only probe reported `consoleAvailable: false`, no session dictionary, and unknown lock state. No benchmark app was launched and no runtime samples were collected. The bound matrix is **0/27**, not a performance result. Candidate and fixture records are under `/private/tmp/loffo-main-matrix-20261207/`; the app is under `/private/tmp/loffo-main-release-20261207/Loffo.app`. This local ad-hoc app is not a public or notarized release.

The latest offline verification on 5 December includes the App-shared retained-text ledger: document snapshots and Git baselines use one 32 MiB estimated-byte ceiling with separate category counters. This is an admission/accounting check, not an observed physical-memory reduction or a cap on total application memory. The full `scripts/check.sh` passed after the change, including serial Swift tests, performance-tool regressions, Debug bundle integrity and one environment-conditional probe skip. An isolated arm64 ad-hoc Release passed strict local signature and bundle-integrity checks; it contains 31 regular files / 22,477,117 bytes, executable SHA-256 `e4bb11ac27dc50c8c0c1c266838fb36f1b7490ac9923fc19b700535b823532c0`. The contemporaneous read-only session probe had no session dictionary and returned an unknown lock state, so no foreground app was launched. This candidate has no Loffo/VS Code/Zed runtime or presentation samples and is not Developer ID signed or notarized.

## Installed application size

| Application | Version | Regular-file bytes | MiB |
| --- | --- | ---: | ---: |
| Loffo local Release (historical sample) | 0.1.0 | 20,676,788 | 19.72 |
| Visual Studio Code | 1.148.0 | 1,049,031,485 | 1,000.43 |
| Zed | 1.30.2 | 184,277,038 | 175.74 |

The measured Loffo executable has SHA-256 prefix `b69353126bf1`. Each value sums the logical lengths of regular file entries inside one installed bundle. Symlinks, user profiles, downloaded extensions, external runtimes and shared macOS frameworks are outside the count. APFS allocation and compressed download sizes are different measurements. For each editor, the size reduction is `100 × (editor bytes − Loffo bytes) / editor bytes`. [Exact byte counts, versions and executable hashes](app-bundles.json)

On 5 December 2026, an earlier arm64 ad-hoc Release candidate was measured beside the installed apps on the same M5. That comparison candidate contains **22,380,101 bytes (21.34 MiB)**, **97.87% smaller than VS Code 1.148.0** and **87.86% smaller than Zed 1.30.2** by regular-file bytes. Its executable SHA-256 is `5cdb2a40c1bc3a32a7dbc56fff9003b4c1c19ea7dfca574870b4cb6d86795be5`; the installed competitor versions and executable hashes are pinned in the raw record. The app-seal verifier accepted that candidate while explicitly recording that certificate trust was not evaluated. It is not a Developer ID-signed or notarized download. Bundle size supports the lightweight-install claim only; it says nothing about runtime memory, CPU, latency or visual behavior. [Bundle comparison and hashes](app-bundles-current-2026-12-05-r4.json). Earlier 5 December records are retained [here](app-bundles-current-2026-12-05-r3.json), [here](app-bundles-current-2026-12-05-r2.json), and [here](app-bundles-current-2026-12-05.json); the 4 December record is [here](app-bundles-current-2026-12-04.json).

### Source and Release validation

The merged-source gate recorded for PR #6 on 5 December 2026 completed `scripts/check.sh` with **483 Swift tests**. Formatting, dependency and module boundaries, localization, performance-tool regressions, the Debug build, code-signature verification and bundle-integrity checks passed; one optional reading-resource probe was skipped because its compiled macOS helper was unavailable. The merged source is `ac839defb91c6284032ca250b712de4ebb05fca3` (`Continue preview readiness and perf evidence`, PR #6).

An earlier uncommitted working-tree candidate passed `scripts/check.sh` and `scripts/build-app.sh release` on 5 December. Its arm64 ad-hoc Release executable SHA-256 is `892d5f961d9dec563c7f4feb7c88d0e3a50a584247c28f638ba2ee4b9e322002`; strict local code-signature verification passed. A locally created ZIP was extracted and the extracted executable retained the same digest. The isolated `reading.ts` review fixture verified a 100-file / 100-hunk unified Diff, the reviewed mark, same-window update after an external save, mark clearing, and unchanged Git refs/index. The console-session probe was unavailable, so foreground hide/restore remained unverified. This was a local archive exercise, not a public browser download, notarized install, performance sample, or promotion receipt.

That comparison Release candidate is an isolated, disposable ad-hoc build. Strict local signature verification and both bundle-integrity checks passed. Its bundle contains 31 regular files and **22,380,101 bytes (21.34 MiB)**; executable SHA-256 is `5cdb2a40c1bc3a32a7dbc56fff9003b4c1c19ea7dfca574870b4cb6d86795be5`, recorded with the installed VS Code 1.148.0 and Zed 1.30.2 measurements in [the comparison bundle sample](app-bundles-current-2026-12-05-r4.json). This is not a Developer ID-signed or notarized download. Prior test gates and older Release candidates are historical records. None of these build or package checks supplies foreground runtime, visual, VoiceOver or G1–G4 evidence.

The latest working-tree verification on 5 December passed `scripts/check.sh`: **497 Swift tests** (serial), formatting, module/dependency/localization checks, performance-tool regressions, Debug build and bundle-integrity 2/2. One optional reading-resource probe was skipped because its compiled macOS helper was unavailable. A fresh arm64 ad-hoc Release build also passed strict signature and Apple static bundle-seal checks (trust not evaluated), plus bundle-integrity 2/2. It has 31 regular files totaling **22,472,381 bytes (21.43 MiB)** and executable SHA-256 `79a2522494edee78f54ef38402706f9dc90a7ab9591062ce97007ee739e8b8e7`. This new package was not remeasured against the installed competitor bundles; the size percentages above refer to the r4 comparison candidate. It is not Developer ID signed or notarized.

After correcting the latency probe so synthetic Command+Up/Down navigation events carry an `eventSourceUserData` marker and cannot be mistaken for measured triggers, the current working tree passed `scripts/check.sh` with **499 Swift tests**. The updated probe's 9 state cases and Swift 6 compilation passed; the complete gate also passed formatting, module/dependency/localization and performance-tool checks, Debug signing, and bundle-integrity 2/2 (one optional resource probe skipped). A separate arm64 ad-hoc Release candidate at `/private/tmp/loffo-performance-current-20261205.evalTU/Loffo.app` passed strict local signature verification, Security.framework seal validation (`trustEvaluated: false`) and bundle-integrity 2/2. It has 31 regular files totaling **22,473,485 bytes** and executable SHA-256 `dfcab9678f96c5c53f79d33d14d7d2332e80bef4648d1b5f5206c54329b1aeed`. It is distinct from the earlier matrix-bound `a706eb86…` build and has no runtime samples. The Mac was locked during read-only desktop inventory; no application was launched and no display or unlock was attempted. This candidate is not Developer ID signed or notarized.

After making the Staging long-path Quick Open regression deterministic, the current arm64 Release was rebuilt and passed `codesign --verify --deep --strict` in the signing-capable execution context. This candidate is signed with the local Apple Development identity; its executable SHA-256 is `c02305f03fceb52f173260314c6e2118cf7a543eda3e08fd7969c3ae005c31a4`. The bundle has 31 regular files totaling **22,472,557 bytes (21.43 MiB)**. A ZIP from this exact bundle was extracted and reviewed: its ZIP SHA-256 is `b2781ffb3a1a612850da4e256caee736119af5caff103453f8dba823c65e80d8`; the extracted executable hash matched. The disposable `reading.ts` fixture verified a 100-file / 100-hunk unified Diff, mark-reviewed, same-window update after an external save, cleared mark, and unchanged Git refs/index. Console availability was false, so foreground hide/restore was unverified. This is a local candidate only, not Developer ID/notarized or a public browser download.

Isolated optimized builds also succeeded for `arm64-apple-macosx14.0` and `x86_64-apple-macosx14.0` with the pinned SwiftPM dependencies. `file` and `lipo` confirm each output is its requested single architecture, and `vtool` reports `minos 14.0` for both; this verifies compilation, not runtime compatibility on macOS 14 or Intel. The release packaging scripts and GitHub distribution workflow produce arm64 artifacts today. Intel installation, launch, folder authorization, rendering, performance and lifecycle remain unverified because this host is Apple silicon; README now describes that limit explicitly.

The Changes list now always displays the basename, including duplicate and long filenames. Full paths remain on the row's hover tooltip and accessibility label. Removing the per-list parent-path and compact-label projection reduced an arm64 Release bundle between adjacent candidates. This size comparison does not measure render time, CPU or memory; a 10,000-change foreground run still needs the normal-window benchmark. Neither build validation nor bundle size establishes runtime performance.

#### Initial editor insertion with a restored reading position

- **Original path:** On a first mount with a saved selection or scroll anchor, the editor built `TextPatch.between("", fullText)` to insert a document whose validated UTF-16 length was already available. This needlessly scanned the incoming document to derive an insertion range; mapping the saved position into the new snapshot was still required.
- **Updated path:** Insert the initial text directly using the validated UTF-16 length. Map the saved selection and anchor under the shared interactive work admission, preserving cancellation and memory accounting.
- **Evidence and limits:** `compactMarkdownRestoresFocusedSelectionAcrossHiddenSourceEdits` verifies restored selection, scroll anchor and focus. The full `scripts/check.sh` and Release build pass. No before/after timing or presented-frame sample was collected, so the latency reduction is not quantified and this is not a measured performance claim.

#### Git executable capability detection under transient failure

- **Original path:** `ExecutableSelection` used `try?` around a bounded `git --version` probe. This treated scheduler/capacity errors and process timeouts as if Git were absent, then cached that miss; users could see a Git-unavailable workspace until an explicit recheck.
- **Updated path:** Propagate probe execution errors and return to the unresolved state so the next request can retry. A missing or incompatible candidate that returns normally is still cached as unavailable, preserving ordinary-folder browsing behavior.
- **Evidence and limits:** `transientGitCapabilityProbeFailureRemainsRetryable` times out the first probe, replaces the candidate with a valid executable, and confirms the same runner succeeds on its next query. `scripts/check.sh` and the Release build pass. This fixes transient-failure classification; it does not change measured Git speed or establish an end-to-end performance gain.

- **Follow-up correctness review:** A later trace found that `LocalWorkspace.scanFiles` still propagated a transient `git --version` timeout, preventing workspace opening. It now enumerates ordinary folders fully and marks folders with present or indeterminate Git metadata as limited. `transientGitProbeFailureKeepsFoldersBrowsableAndRepositoriesLimited` covers both outcomes; the serial full Swift suite passed 477 tests and `scripts/check.sh` exited 0. This is a browsing-correctness fix, not a performance measurement. The Mac remained locked, so no live window or competitor sample was taken.

The three apps serve different workflows. Loffo opens the working tree for read-only review. VS Code and Zed also let you stage changes and make commits. Bundle size is useful when choosing a companion app. Runtime comparisons need a shared reading workload. The generated 10,000-file performance repository intentionally contains one commit, `standard benchmark baseline`; its one-row Git Graph is expected and is not evidence about a user's repository history. Separate integration coverage creates 42 commits, checks the first 30, loads the remaining 12 and verifies paging ends; it also covers other-branch-only commits, remote refs, peeled tags, detached/unborn HEAD, linked worktrees, reference limits and history changes during paging. A fresh `swift test --package-path Packages/LoffoKit --filter repositoryHistory` run passed all 11 matching tests. Neither fixture replaces a real-window check against a user's repository. [VS Code source control](https://code.visualstudio.com/docs/sourcecontrol/overview) · [Zed Git](https://zed.dev/docs/git)

Run this from the repository root after building Loffo in Release mode.

```sh
python3 performance/measure-bundles.py build/Loffo.app \
  '/Applications/Visual Studio Code.app' /Applications/Zed.app
```

## What happens inside Loffo on a 20,000-line file

A generated Git repository contains 10,000 tracked files and 100 changed files. Its `reading.ts` has 100 scattered line substitutions. Both the base revision and working copy are 1,120,000 bytes. The numbers below compare two recorded Loffo builds per operation. The two optimizations were measured at different points in development.

This generated workload deliberately has one commit, `standard benchmark baseline`; it measures file listing, reading and diff behavior, not Git Graph history coverage. A Git Graph opened on this fixture will correctly contain one commit. The history integration regression uses a separate 42-commit repository and verifies the first 30 rows, loading the remaining 12, and termination of paging. Do not use the one-commit performance fixture as a history correctness or scrolling fixture.

| Operation | Before, three process medians (ms) | After, three process medians (ms) | Median change |
| --- | --- | --- | ---: |
| UTF-8 decode, limits check and UTF-16 line index | 19.573 / 20.083 / 21.762 | 4.833 / 4.912 / 4.977 | **−75.5%** |
| Exact line diff, including splitting both inputs | 26.142 / 26.280 / 26.268 | 5.741 / 5.768 / 5.940 | **−78.0%** |

The reader builds the UTF-16 offsets while validating the document, saving a second scan. Both implementations yield 20,001 line starts, including the trailing empty line. The diff engine splits at UTF-8 boundaries and bounds its search storage by edit distance. Its result reconstructs both input files byte for byte, with 100 additions and 100 deletions.

The clock starts with data in memory. File I/O, Git, syntax refinement, drawing and presentation are outside these intervals. Each comparison used three pairs of fresh processes in alternating order. Reading discarded three warm-ups and retained twelve samples per process. Diff discarded two warm-ups and retained ten. The headline time is the median of the three process medians. The archived samples identify the historical builds by executable hash. [Raw timings and fixture hashes](engine-samples.json)

### Repeat the current implementation

From the repository root, create a disposable Git fixture and run the Release drivers. The fixture and output directory can also be used for the foreground trials below.

```sh
work=$(mktemp -d)
fixture=$(python3 performance/generate-standard.py | python3 -c 'import json, sys; print(json.load(sys.stdin)["root"])')
python3 performance/run-engines.py "$fixture" > "$work/engine-samples.json"
cat "$work/engine-samples.json"
```

The runner uses the installed SwiftPM backend. It supports both Swift Build and the native backend. It checks the fixture's Git status, input hashes, line count, offset checksum and edit counts. Each driver runs in three fresh processes. The JSON contains the raw nanoseconds and the median of the three process medians for this checkout. Use the archived samples above for the historical before/after comparison. [Runner](run-engines.py) · [Line-index driver](measure-reading-lines.swift) · [Diff driver](measure-line-diff.swift) · [Fixture generator](generate-standard.py)

On 3 December 2026, the current Release engine was measured again on an Apple M5 / 16 GiB Mac17,2, macOS build 25G241, on AC power. The standard fixture was verified at 10,000 tracked paths, 100 changed files and 20,000 lines / 1,120,000 bytes. Across three fresh processes, median-of-process-medians were **4.662 ms** for UTF-8 decoding plus line indexing and **5.624 ms** for exact line comparison. These are in-memory engine intervals after inputs are loaded; they exclude app launch, Git, syntax, UI layout and presented frames. They update the current implementation's Loffo-only reference and are not a VS Code/Zed comparison. The archive records all raw samples, source and driver hashes, environment and fixture hashes. [Current run](engine-current-samples.json)

On 4 December 2026, the same Release engine drivers ran against a newly generated standard fixture on the same Apple M5 / 16 GiB machine and macOS build, on AC power. The fixture again verified 10,000 tracked paths, 100 changed files and 20,000 lines / 1,120,000 bytes. Three fresh processes produced median-of-process-medians of **4.606 ms** for UTF-8 decoding plus line indexing and **5.467 ms** for exact line comparison. This run measured the current dirty working tree; the archive records every source override, raw sample, executable hash, fixture and environment. Treat it as a new Loffo-only observation, not a paired optimization claim or an end-to-end editor comparison. It still excludes app launch, Git, syntax, UI layout and presented frames. [Working-tree run](engine-working-tree-2026-12-04.json)

A second independent run of that current dirty working tree used another generated fixture and three fresh Release processes on the same M5, macOS build and AC power. It verified the same 10,000 tracked files, 100 changes and 20,000 lines / 1,120,000 bytes. Median-of-process-medians were **4.863 ms** for decoding plus indexing and **5.875 ms** for exact comparison. These values are a repeatability check, not evidence of a code regression or improvement over the earlier run; the archived per-process samples show run-to-run spread. This remains an in-memory Loffo engine measurement, not a window, memory, CPU-idle or input-to-present comparison with VS Code or Zed. [Second working-tree run](engine-working-tree-2026-12-04-r2.json)

**Sampling correction:** the `longCommonPrefix` arrays inside the two 4 December working-tree JSON files came from one process each, although those records also contain three-process read/diff measurements. Do not treat those prefix arrays as a three-process distribution. The runner now executes the prefix driver three times and keeps six early/late pairs per process; the 5 December record below uses that corrected method.

The corrected runner is covered by tests that assert exactly three driver invocations, six samples per position per process, and rejection of an incomplete distribution. `python3 performance/test-run-engines.py -q` passes all three provenance and sampling tests; after this correction, the complete `scripts/check.sh` also exited 0, including the full Swift suite and Debug bundle-integrity checks.

On 5 December 2026, source commit `e84dd934` was measured in three fresh Release processes on the same M5, macOS build and AC power, using variant 0 of the five fixtures prepared for the foreground matrix. The fixture verified 10,000 tracked paths, 100 changes and 20,000 lines / 1,120,000 bytes. Median-of-process-medians were **4.492 ms** for UTF-8 decoding plus line indexing and **5.516 ms** for exact line comparison. The corrected long-prefix run used three independent processes with six samples per position; medians of the process medians were **2.339 ms** for the early marker and **2.528 ms** after the 1,000-byte shared prefix. Provenance marks the checkout dirty because the measurement runner itself was corrected during this turn; `sourceOverridesUTF8` identifies only `performance/run-engines.py`, while the measured Diff/Processing source matches `e84dd934`. Different generated content and process conditions mean these are additional observations, not paired gain claims. They do not measure application UI, runtime memory/CPU or VS Code/Zed. [5 December run](engine-working-tree-2026-12-05.json)

## Dense changes with long shared line prefixes

Both sides contain 600 lines and 610,090 bytes. Each input line has one changed marker, placed near the start or after a 1,000-byte shared prefix. Both versions reconstruct both inputs exactly and return 600 additions and 600 removals. Three fresh processes per version alternated the marker positions, discarded two warm-up pairs and timed six more pairs per process on the same M5. The values below are the medians of the process medians.

| Changed byte position | Loffo at 682926a | With byte-exact line identifiers | Time saved |
| --- | ---: | ---: | ---: |
| Near the start | 7.092 ms | 2.534 ms | 64.3% |
| After the shared prefix | 69.120 ms | 2.662 ms | 96.1% |

This experiment times the in-memory Diff engine. The app's Git reads, window layout and first painted frame have separate measurements. [All 72 samples, source and executable hashes](diff-prefix-samples.json) · [Measurement driver](measure-diff-prefix.swift)

Each new engine report includes the Git commit, scoped source-file hashes, any UTF-8 source overrides for the measured targets, driver-binary hashes, Swift version, build backend, machine, RAM, power and OS build. To reproduce a dirty-input measurement, check out the recorded commit, write each entry in `source.sourceOverridesUTF8` to its recorded repository-relative path (a null value removes that path), then run the command above with its recorded backend. The historical before/after samples preserve timings and expected outputs. Rebuilding the older drivers from those historical records alone requires source snapshots that were not archived.

## Quick Open on 10,000 tracked paths

In a 1 December comparison, each build received the same NUL-delimited output of `git ls-files -z`. Six fresh command-line processes ran in three alternating pairs. Each built one index and repeated all six queries nine times. For each query we took the median within each process, then the median across its three processes. Every process returned the same ordered-results digest.

| Loffo index measurement | Before | After |
| --- | ---: | ---: |
| Build index | 2.095 ms | 0.886 ms |
| Peak physical footprint of the benchmark process | 8.813 MiB | 4.813 MiB |
| Search for `file` | 2.708 ms | 1.889 ms |
| Search for `f` | 1.788 ms | 1.856 ms |

The single-character query took slightly longer in these runs. The footprint is the kernel-reported lifetime peak of the standalone driver, including its inputs and results. Application windows and rendering are outside this test. [Driver](measure-quick-open.swift) · [All six queries, raw samples and result hashes](quick-open-samples.json)

## Foreground memory, CPU and interaction latency

**5 December 2026 follow-up — small internal display.** A current arm64 ad-hoc Release candidate (`f3dbeda2a98d54c2990c2daedb0410ab2fedcb7915c878c879ec309a93c703f9`) was bound to five newly generated fixtures on an Apple M5 (16 GiB, macOS build `25G241`, AC power). Each fixture verified 10,000 tracked paths, 100 changed files, and a 1,120,000-byte / 20,000-line `reading.ts`; fixture 0 was on branch `benchmark`. The internal display (ID 1, 120 Hz) was selected explicitly; external display ID 3 was not used. The formal nine-cell matrix stopped before any app launch because the internal display's 1,512 × 866 pt visible area cannot fit five unobstructed 720 × 540 pt windows. Its report remains **0/27 valid rounds**. A separate single-window Loffo attempt did open the verified fixture on the internal display and completed the 30-second settle, but its first sampler preflight reported `frontmost: false` with `foregroundSource: automation-host`; the target window was geometrically inside the OS visible frame, so the full-display Dock backing surface was safely ignored. It recorded **zero resource samples** and marked the trial incomplete. The runner ended the candidate process. A subsequent Computer Use inventory reported the Mac locked and paused; no unlock or external-display action was attempted. This is an excluded attempt, not a Loffo measurement. The raw trial is at `/private/tmp/loffo-baseline-f3dbeda2-loffo-single-01/`, and the matrix / candidate / fixture binding is at `/private/tmp/loffo-current-baseline-f3dbeda2-20261205/`. The separate cohort diagnostic may report memory/CPU on a small screen, but cannot satisfy the formal five-visible-window or interaction-latency gates.

**No complete foreground set has matched across all three applications.** In the recorded trials the apps opened the same project, but focus, occlusion or window geometry differed during sampling. On the 60 Hz external display, Loffo lost focus at the five-second check. Some editor trials had overlapped 1,920 × 1,050 windows while Loffo used 1,280 × 720. A starting memory reading cannot establish a 60-second idle footprint or CPU rate.

A follow-up on a 1,280 × 720 window at identical screen coordinates verified Zed’s branch, highlighted file and 100 changes. A second process’s surface covered the document during resource capture. A dedicated VS Code trial timed out before its trusted, highlighted document and Git state could all be verified. Neither trial supplied a comparable memory observation.

Three fresh Loffo trials verified 10,000 paths, 100 changes and 80,000 highlight spans on the 20,000-line file. The first two reported **87.30 MiB** each at the unobstructed starting point. A later build reported **87.84 MiB** at that point. All three lost focus by the next observation. Their individual hashes and byte counts are available for inspection. [Timestamped foreground observations](foreground-observations.json)

On 4 December 2026, two more launches of the current Release candidate verified the same 10,000-file fixture on the internal 1,512 × 982, 120 Hz display. Neither reached a resource sample: the first was excluded for a full-window Dock surface overlap, and the second because another application held foreground. At 04:04 UTC a read-only probe reported `screenLocked: true` and the main display asleep. Later diagnostics at 04:34, 04:37, 04:51 and 05:03 UTC found the console session unavailable and the main display asleep; the lock field was **unknown** in those later checks. No UI recovery or display change was attempted. These attempts add no memory or CPU result and do not form a comparison with VS Code or Zed. [Candidate, fixture and exclusion evidence](foreground-attempt-2026-12-04.json) · [Latest session diagnostic](session-diagnostic-current-2026-12-04.json)

On 5 December 2026 at 16:11 UTC, a new read-only session probe again returned `consoleAvailable: false`, `mainDisplayAwake: false`, `sessionDictionaryAvailable: false` and `screenLocked: null`. This means no usable console desktop was available and the main display was asleep; it does not establish that the screen was locked. No display was woken and no application was launched. This is a session diagnostic, not a new candidate matrix run; the new Release build has no fresh memory, CPU or presented-latency sample. [Raw session diagnostic](session-diagnostic-current-2026-12-05.json)

At 16:24 UTC, the default Release signing path was rechecked in an isolated output directory. The build completed, but both strict `codesign` verification and the performance collector's Security.framework seal check rejected the selected Apple Development certificate as `CSSMERR_TP_NOT_TRUSTED` (OSStatus `-2147409622`). The explicit ad-hoc candidate still passes the two bundle-integrity regressions, so it remains the measurement candidate; no default-signed app was launched. A simultaneous read-only session probe again found no console desktop and a sleeping main display, with lock status unknown. No display was woken and no app was launched. The three-way runtime matrix therefore remains unmeasured, with no new memory, CPU or presented-latency samples.

At 16:36 UTC, a repeated read-only session probe remained unchanged: `consoleAvailable: false`, `mainDisplayAwake: false`, `screenLocked: null`, and `sessionDictionaryAvailable: false`. The performance candidate was not launched and no display was woken. Runtime samples and G1–G4 remain unverified.

At 16:46 UTC, the read-only probe confirmed `consoleAvailable: false`, `consoleSessionOnConsole: true`, `mainDisplayAwake: false`, and `screenLocked: true`. Per the user's instruction, the screen was not unlocked or woken and no application was launched. The internal display and runtime matrix remain unavailable; there are still no new CPU, footprint or presented-latency samples. [Latest session diagnostic](session-diagnostic-current-2026-12-05.json)

At 04:36 UTC, the post-removal arm64 Release candidate was bound to a fresh run directory. All five standard Git fixtures passed identity checks (10,000 tracked paths, 100 changed files and 1.12 MB / 20,000-line `reading.ts`). The matrix currently has 0 valid groups and 27 missing rounds. Its host-permission preflight returned “Foreground console unavailable” before selecting a display or launching an app; no resource samples were taken. A subsequent 05:03 UTC session probe again found the console unavailable and main display asleep, so collection remained stopped before launch. The current Computer Use inventory also reports the Mac locked; no unlock was attempted. The exact binary and fixture checks are recorded in [matrix preflight](matrix-preflight-2026-12-04.json), and resumable fixture/matrix files are under `/private/tmp/loffo-performance-final-20261204/results/`.

At 16:17 UTC on 5 December, the current ad-hoc Release candidate passed the foreground collector's all-architecture, nested-code and resource-seal check with certificate trust explicitly unevaluated. Five fresh standard Git fixtures each verified 10,000 tracked paths, 100 changed files and a 1,120,000-byte / 20,000-line reading file. The matrix has 0 valid groups and 27 missing rounds. The collector then stopped at “Foreground console unavailable,” before display selection or app launch; it recorded zero launches and zero resource samples. The fixtures are retained at `/private/tmp/loffo-performance-20261205-current/` and are bound to executable SHA-256 `9cb82a69f2785386527e4e1f7064a0b15415680812212a0a4b35484263a0f01b`. [Current candidate, fixture checks, matrix gap and session evidence](matrix-preflight-2026-12-05.json)

At 02:08 CST on 5 December, the current dirty source was rebuilt into an isolated ad-hoc arm64 candidate under `/private/tmp/loffo-perf-current-20261205/`. Strict local seal verification and both bundle-integrity regressions passed; executable SHA-256 is `5379e0041a1d036084f0e04fa563165815f53b3190450d2ae4790bb97803fc0f`, with 22,379,909 regular-file bytes. The collector verified five fresh fixtures (10,000 tracked paths, 100 changed files and 1,120,000 bytes / 20,000 lines each), then stopped before display selection and app launch because the foreground console was unavailable. The read-only probe reported `consoleAvailable: false`, `mainDisplayAwake: false`, and `screenLocked: null`; no app or display was activated. The current-source candidate matrix has 0 valid groups and 27 missing rounds. [Current source candidate and fixture evidence](matrix-preflight-2026-12-05-r2.json) · [Session diagnostic](session-diagnostic-current-2026-12-05-r2.json). The small-screen preference also limits formal five-window evidence: five unobstructed windows must fit on the selected display. A stacked document-cohort resource run is separately supported, but it cannot satisfy the formal five-window gate or measure hidden-window interaction latency.

At 02:18 CST, a fresh read-only session probe returned `consoleAvailable: false`, `mainDisplayAwake: false`, `screenLocked: null`, and no session dictionary. It confirms the foreground console is still unavailable while leaving lock state unknown. No display selection, wake, or application launch was attempted. [Raw probe](session-diagnostic-current-2026-12-05-r3.json). This adds no performance sample; the current-source matrix remains 0 valid groups and 27 missing rounds.

A fresh documented matrix preflight was run against the extracted current Release ZIP candidate (`c02305f03fceb52f173260314c6e2118cf7a543eda3e08fd7969c3ae005c31a4`). It prepared and verified all five standard 10,000-file Git fixtures and bound them to that executable, then stopped before selecting a display or launching Loffo because the console was unavailable. The candidate matrix is **0/27**, with zero app launches and zero resource samples. Exact candidate and resumable records are under `/private/tmp/loffo-perf-candidate-c02305-20261205/`; the matching read-only preflight is [here](session-diagnostic-current-2026-12-05-r4.json). No display was woken. The 31-file local Apple Development ZIP and its successful first-review exercise are workflow evidence only; this candidate has no Release CPU, memory or presented-latency results.

The retained-window runner now requires all ten work/thumbnail transient counters to be present and zero after closing a project window and after its final 30-second settle. Missing counters fail closed; live, non-integer or nonzero values are recorded as a resource discrepancy. Four new validator regressions and the updated full `scripts/check.sh` passed (497 Swift tests plus script, Debug build and bundle-integrity checks). This is validation of the gate, not a retained-window measurement; no real cycle ran because the console session was unavailable.

At 05:44 UTC on 5 December, the formal Loffo matrix runner verified five fresh standard fixtures against the arm64 ad-hoc Release executable SHA-256 `4d3510fc3ead318dca5cfd478828a67d17a2aae28e86460574c14910ed250929`. Each fixture has 10,000 tracked paths, 100 changed files and a 1,120,000-byte / 20,000-line active document. The runner stopped at its console preflight with “Foreground console unavailable,” before display selection or any application launch. Its resumable candidate and fixtures are in `/private/tmp/loffo-performance-4d3510fc-20261205/`; `matrix.json` records 0 valid groups and 27 missing rounds. No runtime resource or presented-latency sample was collected. The matching read-only session state is [recorded here](session-diagnostic-current-2026-12-05-r5.json).

On 3 December 2026, a signed Release with the Git index-copy fix reached 100 Changes, an idle Git listing, 80,000 syntax spans and a verified highlighted first line in a 1,280 × 720 window on the 60 Hz display. After 30.002 seconds of settling, another application held focus at all six foreground checks. The sampler excluded this trial before taking a resource sample. The record demonstrates Git and document readiness; the three-editor CPU and memory comparison remains open. [Release hash, fixture identity and exclusion observations](foreground-observations.json)

To contribute a comparable run, follow the same protocol.

When a foreground probe returns `unavailable`, use `window-state --session-details` to distinguish whether macOS reported a console session, an explicit lock state, and an awake main display. A missing session dictionary or `null` lock field does not establish that the screen is locked. This diagnostic only reads system state; it does not activate apps, wake displays or request unlock. `scripts/check.sh` runs strict Swift formatting over all `performance/` sources and probes.

1. Use the generated fixture on AC power. Record the CPU, RAM, macOS build, display refresh rate, editor versions and executable hashes. Start fresh app processes with warm filesystem caches. Use isolated editor profiles, trust only the generated fixture, and record any enabled extensions or language services. VS Code user data and extensions, and Zed user data (`--user-data-dir`) and configuration (`XDG_CONFIG_HOME`), must all live under the trial's temporary profile. The summarizer accepts only `loffo-vscode-trial-*` / `loffo-zed-trial-*` profiles created directly under the system temporary directory, and rejects results that merely declare an arbitrary user directory as their profile. The [Zed CLI](https://zed.dev/docs/reference/cli) documents its user-data option.
2. Open `reading.ts`, verify the `benchmark` branch and 100 changed files, then return to the code. Place the visible, foreground window at the same coordinates and size on the same display for all three apps. Leave it unobstructed. Record the exact zero-based `visibleLineIndex` in every window's evidence and keep it identical across editors and repetitions; the summarizer treats a different starting line as a different scenario.
3. After verifying the document, allow the same 30-second settling period for each editor. Record whole-process-tree physical footprint at the beginning and end, plus CPU seconds across 60 seconds. The sampler checks focus, geometry and process identity every five seconds. Record excluded trials and the reason. Rotate editor order and retain at least three complete trials per editor before calculating a median or relative difference.
4. Measure interactions in separate runs. For cold open, warm switching and scrolling, associate an input timestamp with the first **presented frame** containing the requested content. Report p50/p95/p99 with at least 1,000 observations per configuration. Repeat for one project window and five simultaneously visible, unobstructed project windows. A foreground-document cohort on a small display is a supplemental resource diagnostic only; it cannot satisfy the formal five-window gate.

The offline-built candidate capture tool is `capture-presented-latency.swift`. It captures one identified ScreenCaptureKit window, OCRs complete frames, and drives a fixed Command+Up/Command+Down scroll cycle between unique first- and last-line markers. Quartz's key-down timestamp is in nanoseconds; ScreenCaptureKit `displayTime` is in Mach absolute-time ticks, so the probe converts the latter with `mach_timebase_info` before pairing it with the first matching frame. Images and recognized text are never written, only marker hashes and timing/quality observations. Frame gaps, OCR failures, an already-visible target and overlapping triggers are excluded. It checks that the target application retains focus and records per-frame OCR p95 so observer cost can be reviewed. This conversion was missing in the first offline candidate; that candidate's latency values were invalid and must not be used. Run the corrected tool only in a separate latency trial after verifying the selected document window and unobstructed layout:

```sh
swiftc -swift-version 6 -O -parse-as-library \
  performance/PresentedLatencyCadence.swift performance/PresentedLatencyClock.swift \
  performance/PresentedLatencyInput.swift \
  performance/PresentedLatencyState.swift \
  performance/PresentedLatencyVisibility.swift \
  performance/PresentedLatencyWindowIdentity.swift \
  performance/capture-presented-latency.swift \
  -framework AppKit -framework ApplicationServices -framework CoreMedia \
  -framework CryptoKit -framework ScreenCaptureKit -framework Vision \
  -o "$work/capture-presented-latency"
"$work/capture-presented-latency" --window-id "$window_id" \
  --reset-text 'Loffo fixture 00000' --target-text 'Loffo fixture 19999' \
  --seconds 600 "$work/loffo-scroll-latency.json"
```

The tool requires explicit Screen Recording and Accessibility permissions. It cross-checks the requested WindowServer ID against the target process's on-screen window inventory and rejects duplicate frames, because Accessibility exposes focused-window geometry but not a WindowServer ID. It identifies the one display containing the target window, requires a valid current mode refresh rate, and asks ScreenCaptureKit for the display's native refresh rate instead of capping capture at 60 FPS. Reports include the current display refresh rate and the observed capture FPS. Automated Command+Up/Down navigation events carry a private `eventSourceUserData` marker and are excluded by the input tap; only unmarked Command+Down events are measurement triggers. This prevents the automated reset-to-top command from being counted as a user latency sample. Before starting, every 50 ms during capture, and before each automated navigation event, the probe also checks WindowServer surfaces above the target document and rejects an occluded or ambiguous window. Only the app's tightly matched titlebar control surface and a verified full-display Dock backdrop are exempted. This guard is part of measurement validity, not proof that the observed sample is representative. Stacked cohort windows remain eligible for resource diagnostics only, never ambiguous input-to-present measurements. `--seconds` is a hard stop; start with a short calibration run before a 1,000-observation round. The JSON marks the run eligible only after 1,000 valid observations and no invalid triggers; this is not a claim that the capture method is calibrated. Before using numbers, verify timebase correlation, key delivery and exact target-window focus, compare an independent frame inspection, quantify full observer overhead (the OCR p95 alone is not sufficient), and confirm the observed capture rate tracks the display without dropped frames. Use the same automation and capture mode for all three apps. Run it separately from CPU/memory trials because OCR and ScreenCaptureKit add load. The automated scroll measurement covers warm end-of-document navigation; it does not measure cold open or file switching. [Capture adapter](capture-presented-latency.swift) · [Input event filter](PresentedLatencyInput.swift) · [Timestamp state machine](PresentedLatencyState.swift) · [Visibility guard](PresentedLatencyVisibility.swift) · [Window identity guard](PresentedLatencyWindowIdentity.swift) · [Regression runner](test-presented-latency.py)

First package a Release build with `scripts/build-app.sh release`. Use the same working directory and fixture throughout a session. [Release signing options](../Apps/Loffo/README.md)

The Loffo foreground and retained-window launchers verify the local app bundle with Security.framework before starting a trial. They check all architectures, nested code, the strict resource seal, app-bundle structure and contained symlinks; the result is recorded as `codeIntegrity`. This local measurement check deliberately does **not** evaluate certificate trust. A candidate whose certificate chain is unavailable can still be measured for engineering comparison, but the report cannot be used as signing, Gatekeeper, notarization or distribution evidence. Release packaging keeps its separate Developer ID and notarization gates. The regression suite verifies both a valid local bundle with `trustEvaluated: false` and rejection after a sealed resource is changed.

For idle runs, compile the probe and list available displays. The commands below start independent trials. Each output path must be new, and its parent directory must exist.

Both standalone launchers verify the display geometry before opening an editor. If exactly one display is awake, they pin the trial to it; if multiple displays are awake, pass `--display-id` explicitly. Missing, sleeping or unusable displays fail before app launch. The selected display ID is recorded separately from the originally requested ID in `trial.json`.

The idle sampler also runs a native `NSWorkspace` application-activation observer from the verified foreground preflight through the terminal footprint. It records only process IDs and monotonic timestamps in `foreground-activations.jsonl`; any activation of another app invalidates the interval, including a brief switch that falls between five-second window checks. The summarizer independently requires this verified trace. Document/window changes inside the same app are still checked at the existing sample points, so this observer does not replace the visible-window and foreground-document checks. Older idle records without this event trace cannot form a new matched idle group.

**7 December session recheck:** CUA can read the already-running Loffo window, which shows the empty welcome screen; no project or benchmark fixture is open. The native probe still returns `consoleAvailable: false`, `sessionDictionaryAvailable: false`, `screenLocked: null`, and `mainDisplayAwake: false`; `--displays` therefore exits before reporting geometry. These signals do not establish that the Mac is currently locked, and the captured app window cannot be tied to the requested internal display. No project was opened, no app was launched, and no display was activated. Runtime comparisons remain **0/27** until display identity and the foreground sampling preflight both pass.

**Later 7 December read-only display probe:** the console became available. It reports internal display ID 1 at 1512 × 982 points (visible 1512 × 866, 120 Hz) and external display ID 3 at 1920 × 1080 points (60 Hz). Both already-running Loffo windows are on display 3, behind overlapping ChatGPT, Chrome and VS Code windows; neither was moved or activated. The internal display fits a single 1,280 × 720 benchmark window, but not the five-window formal layout. A valid idle sample requires the benchmark app to remain globally foreground for the full 60-second interval, so it would take keyboard focus away from work on the external display. No trial was started. The environment now passes screen identity, while a mutually compatible foreground sampling window remains unavailable during active work; do not call the desktop locked.

**Later 7 December internal-display attempt:** one Release reading trial was attempted on display 1 with the user's small-screen constraint. Fixture and document readiness completed, but the foreground check found another application active and excluded the run before recording CPU or memory. The runner cleaned up Loffo. A subsequent probe reported the console unavailable, display asleep and lock state unknown. No app activation was retried, no external display was touched and no valid performance sample was added.

**Latest post-trial status:** the last session probe available to this run reports the console unavailable, the main display asleep and `screenLocked: null`. That does not establish whether the desktop is locked. No further GUI activation was attempted.

A one-second live listener preflight in the recovered console session emitted a `ready` event with a nonzero frontmost PID and no LaunchServices/registration error, then stopped without changing the foreground app. This proves observer startup in a real session only; no app switch was induced, so delivery of an activation event remains covered by deterministic regression tests and is not claimed as live-verified.

The previously prepared single-window candidate and fixtures were revalidated without launching an app: candidate tree `21143aa718842bdca0536c83bacb0045981d0607`, executable SHA-256 `42bc186aafdf1325888478e79dcd2523c360d01b3ca57f62fc24ee642a4d09a4`, and all five standard Git fixtures still match the manifest exactly (10,000 tracked, 100 changed, 20,000 lines each). Installed competitors remain VS Code 1.148.0 and Zed 1.30.2. This makes the single-window comparison inputs ready; it does not add a runtime sample.

```sh
swiftc performance/window-state.swift -o "$work/window-probe"
"$work/window-probe" --displays
display=3  # Replace with the ID of your test display.
python3 performance/run-loffo-reading.py "$fixture" "$work/loffo-1" \
  --window-probe "$work/window-probe" --display-id "$display" --activate-once
python3 performance/run-editor-reading.py vscode "$fixture" "$work/vscode-1" \
  --window-probe "$work/window-probe" --display-id "$display" --activate-once
python3 performance/run-editor-reading.py zed "$fixture" "$work/zed-1" \
  --window-probe "$work/window-probe" --display-id "$display" --activate-once
```

In the VS Code and Zed trials, inspect the dedicated window and write `verified-ui.json` in that trial's output directory while the launcher waits. At the top level include `pid` from `instance.json`, `windowCount` and a `documents` array. Each document needs its WindowServer `windowNumber` from the probe, absolute `document` path, `branch`, `trust: "trusted"`, `changedFiles: 100`, its exact `visibleCode` and zero-based `visibleLineIndex`, `highlightedSyntax: true` and `verificationMethod` of `visual`, `accessibility-and-pixels` or `editor-inspection`. Record these values only after verifying the window. VS Code's launcher also checks its built-in Git log. Both competitors receive a private trial `HOME`, `TMPDIR`, and XDG config/data/cache/state directories in addition to their app-specific profile flags. This is defense in depth: an incomplete early VS Code launch logged shared storage under the real `~/.vscode-shared` despite the supplied `--shared-data-dir`; a later trial logged that database under its temporary profile. Do not run a trial until `instance.json` shows all isolation paths under the temporary profile, and inspect the startup log for unexpected real-home paths. [Editor launcher](run-editor-reading.py) · [Workload validation](reading_fixture.py) · [Sampler](sample-editor-idle.py)

The formal five-window run passes `--additional-project` four times to each launcher and keeps all five project windows simultaneously visible and unobstructed on the same awake display. Use either the same project for all five windows or five distinct generated fixtures. Loffo tiles the windows; VS Code and Zed may retain their native cascade. Every window must be fully inside its visible frame and free of external overlaps. The VS Code and Zed launchers issue one distinct new-window request per project, using only the trial’s dedicated profile; the flags follow the [VS Code CLI](https://code.visualstudio.com/docs/configure/command-line) and [Zed CLI](https://zed.dev/docs/reference/cli). A successful CLI exit only records that the request was accepted. Before sampling, verify all five real document windows, their active file, branch, trust, changed-file count and visible highlighted line, then write them to `verified-ui.json`. The report groups runs by all five fixture identities and the active window’s geometry. These samples alone may fill the formal five-window gate. [Standard fixture hashes](standard-fixtures.json) · [Summarizer](summarize-reading-idle.py)

On a display too small to show all five windows at once, a separately labeled diagnostic can still compare process-tree idle footprint and CPU while all five projects remain open and one foreground document is unobstructed. Pass `--allow-document-cohort` to both reading launchers; this stacks the five requested project windows and exempts overlaps only among those exact five WindowServer document IDs. External overlaps, hidden/off-display windows, changing foreground identity or incomplete project verification still invalidate the sample. The output records `windowPolicy: foreground-document-cohort`, and the candidate matrix rejects that policy from formal G1–G4 evidence. This mode does not measure individual hidden-window interaction behavior and is not a replacement for the full visible matrix.

```sh
python3 performance/summarize-reading-idle.py "$work"
python3 performance/summarize-reading-idle.py --public "$work" > "$work/public-reading-summary.json"
```

To evaluate Loffo on its own, use the candidate's Release executable hash and read the result for each window configuration. The following export gives each valid round's two footprint endpoints and CPU interval, plus the median and range after three independent launches of the same build, fixture and layout. A successful exit means at least one group has three valid rounds. Check the single-window, five-shared and five-distinct groups individually. Peak memory and input-to-presented-frame latency require separate captures.

```sh
python3 performance/summarize-reading-idle.py --loffo-only --public "$work" > "$work/public-loffo-idle.json"
```

For Loffo Diff trials, repeat the same launcher with `--mode unified` or `--mode side-by-side` and a new output directory. The default mode is `reading`. The launcher selects the layout for that process. It verifies all 100 hunks and compares the complete native TextKit contents against the expected folded text or the ordered before/after fixture hashes. Both changed versions of line 6 must be visible in their text view and have syntax colors. Current Release probes also record each native editor viewport in logical points. After sampling, the launcher requests a second native report from its process and checks every window again in reading and Diff modes. Older reading reports remain usable for their original measurements. Keep `native.json`, `native-end.json`, `idle.json` and `trial.json` together. The native endpoints establish content identity at those two times. The idle sampler independently checks foreground ownership, display and occlusion.

Collect at least three independent rounds for each of the nine combinations of document mode and window configuration. The default split view needs a 1,041 pt-wide window. Formal five-window Diff runs keep all five project windows visible and unobstructed. The active side-by-side viewport still requires a 1,041 pt-wide window; the matrix preflight verifies the selected display can fit five windows at each mode’s minimum size. A run where a foreground window falls back to unified mode is excluded from split results.

#### Audit one Release candidate

To collect all nine idle workloads, point the collector at the app extracted from the verified archive. Use the **executable** SHA-256 in its receipt. Choose a persistent, private output directory outside the app bundle for the five generated Git repositories, trial records and report.

```sh
swiftc performance/window-state.swift -o "$work/window-probe"
python3 -B performance/run-loffo-matrix.py "$work/collection" --app "$app" \
  --sha256 "$candidate_sha" --window-probe "$work/window-probe"
```

If several displays are awake, list them with `"$work/window-probe" --displays` and add `--display-id ID`. Run the same command to resume. The collector checks the bundle and fixture identities, uses one repository for single and five-shared runs, and starts five-distinct split first. Before any app launch it checks the selected display's actual `visibleFrame` can fit five unobstructed windows at every foreground mode minimum. If the internal display cannot fit the formal layout, the matrix exits before launching the app; collect a separately labeled cohort diagnostic only if useful, and leave the formal gate unverified. The console must also be available. After sampling starts, use the same boot session and display. A failed trial keeps its raw files. Each retry recounts eligible launches and fills missing cells. When all cells have three rounds but the reading viewports still differ, the collector tries up to three additional pairs per invocation. Inspect `matrix.json` for layout differences before repeating.

Export the shareable report from this collection using the same executable digest:

```sh
python3 performance/summarize-reading-idle.py --candidate-matrix "$candidate_sha" --public \
  "$work/collection/attempts" > "$work/public-candidate-idle.json"
```

Run the single-window control with `--five-window-cell` and the same shared fixture, display and mode as the five-visible-window run. It places one real document in the corresponding cell geometry. Collect three independent launches. A single-window group already observed at equivalent geometry can serve as the control. The foreground mode minimum is checked before launch. For a verified candidate and fixture, an unavailable console session or sleeping display also produces an incomplete `trial.json` with the binary hash, requested mode, fixtures and exclusion reason. The launcher exits before opening Loffo.

```sh
python3 performance/run-loffo-reading.py "$fixture" "$work/one-control-1" \
  --app "$app" --window-probe "$work/window-probe" --display-id "$display" --five-window-cell --activate-once
python3 performance/summarize-reading-idle.py --candidate-matrix "$candidate_sha" --public "$work" \
  > "$work/public-candidate-idle.json"
```

`candidateMatrix` audits the nine idle scenarios for the specified executable. Every counted window must have matching native viewport evidence at the start and end of idle sampling, and the Mac must report AC power at both endpoints. Historical samples without those viewport records and measurements on battery remain available in the ordinary report. The candidate audit lists the affected groups under `ineligibleGroups`. It reports the best count from a single matching group per cell, missing rounds, and zero-based indices into `groups` so each number can be traced to its measurements. Partial rounds from different layouts stay separate. Single and five-shared runs use the same repository snapshot; the five distinct repositories use the five standard variants. Each session uses one build, boot, hardware/power state, display and refresh rate. For matching one- and five-window groups, the report subtracts their respective median initial and terminal footprints, then divides each difference by four. A matched control requires equal native viewport dimensions, active document versions, visible lines and foreground window sizes. Five-window cohort membership is recorded separately from the single foreground geometry, so background cascade positions do not affect the comparison. Archives without verified editor viewport sizes cannot supply this subtraction.

The strict command exits successfully when one session covers all nine cells and includes a matched reading control. A separate control can require three launches beyond the 27 primary rounds. The exit status measures evidence coverage. Compare the reported bytes and CPU against the product limits, and review peak memory, lifecycle and frame traces separately before signing a performance or promotion claim.

The sampler verifies the root Git tree and the paths and bytes of all 100 modified files before and after each trial. The summarizer groups readings by boot session, chip, machine model, RAM, endpoint power source, macOS build, fixture and document geometry. The foreground process owns the measured document windows. A second same-process surface is exempt only when its bounds tightly enclose the three AX-reported traffic-light buttons of the same document. If macOS denies that accessibility query and an extra surface cannot be identified, the reading stays incomplete. Every external overlap remains grounds for exclusion.

One narrow system-surface exception avoids treating macOS's Dock backing surface as an opaque full-screen obstruction: it applies only when WindowServer reports the actual `com.apple.dock` PID at layer 20, the surface bounds match the display bounds within 1 point, the display's `visibleFrame` is strictly inset from its full frame, and the whole document window is inside that visible frame. Auto-hide Dock configurations (no `visibleFrame` inset), transient Dock panels, unknown owners/layers, and documents extending outside the visible frame remain blocked. The rule is offline-tested; it does not establish that a live sample is unobstructed. The live geometry probe must still pass before recording any resource point.

On 4 December, the Dock exception passed 42 sampler regressions (one optional environment probe skipped), the WindowServer probe compiled with an isolated temporary Swift module cache, and `scripts/check.sh` exited 0. The full gate covered Swift formatting, module and localization checks, script regressions, Swift tests, a Debug build, signature verification and bundle integrity. The host run was possible after the restricted sandbox denied SwiftPM manifest compilation. No app window was opened by the check.

### Record active process-tree resources on macOS

Build the resident recorder once. Calibrate it on the standard fixture on the measurement Mac, then trace the dedicated Release PID from a separate process while performing the interaction. For each real trial record the build, fixture, verified windows, workload boundaries and foreground state alongside the trace. Use a new private directory for each run.

```sh
work=$(mktemp -d)
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror performance/trace-process-tree.c -o "$work/tree-trace"
python3 -B performance/calibrate-active-trace.py "$work/tree-trace" "$fixture" "$work/calibration"
# Capture at a requested 5 ms interval for 30 seconds on an already identified Loffo instance.
"$work/tree-trace" "$loffo_pid" 5 30000 > "$work/active.jsonl"
```

The JSONL header pins the root PID, process start time and Mach clock conversion. Each sample brackets two recursive `libproc` walks. A row with matching PID, parent and start-time sets carries the second walk’s per-process physical footprint and CPU counters. Membership changes detected between walks, unreadable processes and the 128-process limit yield error rows without totals. A lost root terminates the run with a failure. The trailer records usable and rejected samples, skipped deadlines and recorder CPU time. Inspect actual gaps and the width of each bracket when correlating events. The recorder and the interactive driver should run outside the measured process tree. [Apple libproc implementation](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.c)

`observedTreeBytes` adds the live values read within one bracket. Track the largest observed sum and each process’s kernel lifetime high-water value separately. A lifetime peak can occur before attachment or between samples. Adding lifetime peaks across processes cannot establish a simultaneous peak. For CPU, keep each process’s own and reaped-child counters separate. Reaping transfers child accounting to a parent. Adding cumulative counters across snapshots can count the same CPU time twice.

Calibration rotates three rounds each with the recorder off and with requested intervals of 5 and 20 ms. A separate worker launches and waits for each Git command. The summary counts a command as observed only if a valid sample lies inside its launch-to-wait bracket and identifies the worker as its parent. Inspect duration distributions, observer CPU, skipped deadlines, errors and missing PIDs. A complete set of observed command identities still leaves gaps between their measurements. To sign the active peak gate, check lifetimes and memory coverage against an independent system trace on the same workload. Keep foreground CPU and input-to-presented-frame measurements tied to their own verified intervals.

### Incremental cost beside an existing editor

Use fresh dedicated processes, the same generated project, one display and the same two document rectangles in each paired round. First verify the primary IDE's trusted, highlighted TypeScript document, Git branch and Changes count. Keep its window present throughout. Take a 60-second idle baseline after 30 seconds of settling. In one arm, open a second review window of that IDE. In the other arm, open Loffo beside it. Verify the added document and its Git readiness, keep the review window foreground, then repeat the same settling and sample interval. Record editor hashes and the pre/post fixture and environment metadata for each pair. The two applications' process trees must use the same sampling clock.

```sh
# Set the PIDs and WindowServer document numbers from the dedicated test instances.
python3 performance/sample-editor-idle.py "$ide_pid" "$work/window-probe" "$work/ide-before.json" \
  --document-window "$ide_window" --display-id "$display"
# Separate IDE-window arm, on its own new baseline. Both documents belong to one PID.
python3 performance/sample-editor-idle.py "$ide_pid" "$work/window-probe" "$work/ide-two.json" \
  --document-window "$ide_window" --document-window "$second_ide_window" --display-id "$display"
# Loffo arm, on its own new baseline. Capture both PID trees in one kernel-counter batch.
python3 performance/sample-editor-idle.py "$loffo_pid" "$work/window-probe" "$work/ide-loffo.json" \
  --document-window "$loffo_window" --beside "$ide_pid" "$ide_window" --display-id "$display"
```

Subtract the same round’s baseline from its post-addition terminal process-tree footprint and idle CPU seconds. Keep all signed deltas, absolute values and failed rounds. This experiment measures summed per-process physical footprints, which can include shared pages; record system-wide memory pressure separately. A second window opened in an existing process can cost less than a second application. These paired diagnostic measurements are kept out of the standalone three-editor summary. Task completion time, missed changed files and input-to-presented-frame latency need separate interaction trials.

The project's targets include a warm file switch to first visible text at p95 ≤ 50 ms and first visible text for a 1 MiB source at p95 ≤ 150 ms. These targets remain open. For a missed target, include the input, display refresh rate and corresponding frame trace so others can reproduce it.

### Measure ten last-window closes

Loffo normally quits when its last workspace window closes. This trial measures that path ten times. Each iteration launches a fresh Release process, opens the standard fixture, checks the native document and Git state, and requests a second content check followed by AppKit’s normal close action. The driver waits for a successful application exit. It then queries the PID and process start time of every identity observed by the tree recorder. An unreadable identity or a surviving observed process makes the run incomplete. Operating-system caches may stay warm between launches.

Set `app` to the absolute path of the Release bundle and `fixture` to the standard repository. Build both probes in the same temporary directory. Use a new output directory for each configuration.

```sh
work=$(mktemp -d)
swiftc performance/window-state.swift -o "$work/window-probe"
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror performance/trace-process-tree.c -o "$work/tree-trace"
python3 performance/run-close-cycles.py "$fixture" "$work/close-reading" \
  --app "$app" --mode reading --probe "$work/window-probe" --recorder "$work/tree-trace"
```

Repeat with `unified` and `side-by-side`. For five windows supply four additional `--additional-project` arguments, using one shared fixture or five distinct fixtures. The existing native preflight verifies all windows and their placement before requesting close. Each cycle preserves both native reports, the external WindowServer observation, the 5 ms raw trace and the result. The last valid sample between native readiness and the close request gives the ready footprint. The maximum observed tree sum and the highest observed kernel lifetime peak for the root are reported separately. Short-lived children and activity between samples can be missed.

This diagnostic can run in a background session. Its status describes normal exits. Foreground budgets need their own measurements. To evaluate accumulation while Loffo stays open, retain a workspace window throughout a separate series and measure the same retained workload after each close.

### Keep other workspaces open across ten closes

`run-retained-windows.py` runs in a single Release process. It takes two or five ordered project paths. The last path belongs to the window that closes and reopens. Pass one path repeatedly to exercise shared services, or use a separate standard fixture for each window. A two-window run provides a diagnostic on smaller displays. Use the five-window configuration for the multi-project gate.

```sh
python3 performance/run-retained-windows.py "$work/retained-reading" "$fixture" "$fixture" \
  --mode reading --app "$app" --recorder "$work/tree-trace" --probe "$work/window-probe"
```

For before/after comparisons on a multi-display Mac, pass the same `--display-id` in both trials and compare the native viewport geometry. A display change that interrupts a trial gets its own excluded record.

The initial close establishes the retained baseline. Ten subsequent open/close pairs use the same window group and normal AppKit close action. The runner checks the remaining WindowServer identities, native text, Git state and viewport at every step. It captures subscriptions, active work, editor-index and outline-projection caches, retained snapshot leases, preview/revision/image/PDF caches, active and resident thumbnail storage, weak references to retired windows and models, a WindowServer observation, and a 100 ms process-tree footprint sample. Transient work and display-resource counters must be present and quiescent at close checkpoints and after the final settle; missing counters fail closed. After the tenth pair it waits 30 seconds, records the final resources and closes the remaining windows. Use the recorded end condition and footprint series to diagnose accumulation. A background trial or a layout exclusion cannot satisfy foreground acceptance.

#### Current merged-source foreground sampling recovery

The merged-source Release candidate used for the latest foreground recovery is an isolated ad-hoc arm64 build at `/private/tmp/loffo-r6-viewport-20261205/Loffo.app`; executable SHA-256 `ec9edab723e8340857d0d80b128a2d3acd44a791aa94c94bb035899ebbe6aa87`. Its local code seal is valid with trust evaluation disabled. The full `scripts/check.sh` gate exited 0 after adding an explicit benchmark-only activation request and reading the visible editor line from the enclosing clip view.

The first r4-bound trial reached a verified reading state on internal display 1 but was excluded because a 182 × 30 pt Loffo auxiliary surface appeared during settling; the position and size match the path tooltip, so the sampler correctly rejected the extra window. With the mouse parked outside the window, an r5-bound trial collected 13 frontmost, unobstructed resource observations over 60 seconds, then remained `incomplete` because the final native report omitted `visibleLineIndex`. Those observations are diagnostic only and do not count as an accepted performance sample. The r6 and r7 trials were excluded because the system frontmost application remained another app, despite the candidate reporting `NSApp.isActive`; the r8 trial expired native preflight before readiness. No bypass or hidden-window cohort was counted.

The r6-bound matrix prepared five verified fixtures (10,000 tracked paths and 100 changed files each) and reports **0/27** valid cells. It stopped before app launch because the internal display's 1,512 × 866 pt visible area cannot fit five minimum-size windows; a separate stacked cohort is not a substitute. The host has two awake displays. Formal trials pin to internal display 1. A standard Apple Events activation attempt was denied by macOS; `open -a` restored an old saved frame on external display 3, and that exact test process was immediately terminated without interaction. A manually prepared r6 window had a verified native document and layout, but the sampler waited 120 seconds and observed the automation host as foreground in all 113 preflight checks; it recorded zero resource samples. Until a complete trial passes the foreground, geometry, sampling and post-trial document checks, the accepted current-source sample count remains **zero** and the 80% promotion gate remains closed.

On 2026-12-05, a fresh single-window attempt was rejected by the sampler's read-only session preflight with `The console session is unavailable or locked; no trial was started`. No app or display was launched or activated. A user click alone is not a sample; the console must stay available and Loffo must remain foreground through the complete interval and post-check.

A fresh 5 December single-window Release attempt used the generated standard fixture (10,000 tracked paths, 100 changed files, 20,000 lines / 1,120,000 bytes) and pinned the app to internal display 1. The first read-only session probe reported the console and internal display available, but the launcher's own immediate preflight rejected the run with `The console session is unavailable or locked; no trial was started`. The output directory was not created; no application was launched and no external display was touched. A second read-only probe returned `consoleAvailable: false`, `mainDisplayAwake: true` and `screenLocked: true`. The console state changed between probes, so this attempt contributes no resource, foreground or presented-latency sample. Do not retry until the console remains available through the launcher's preflight and full trial.

The refreshed arm64 ad-hoc Release candidate for a later attempt has executable SHA-256 `a706eb862851962f3e0132f35be1e417171c199830c88b4e2ab856047f0e7580`; strict local signature verification and bundle-integrity checks passed. The five-fixture matrix preflight verified fixture identity, then rejected the formal five-window layout before launching the app: the selected internal display has 1,512 × 866 pt usable area and cannot fit five unobscured 720 × 540 pt windows. A subsequent single-window attempt was rejected by its immediate session check (`The console session is unavailable or locked; no trial was started`). The resumable candidate and fixtures are under `/private/tmp/loffo-performance-a706eb86-20261205/`; this directory has no single-window trial. Neither attempt touched the external display. The candidate remains at 0 valid matrix groups / 27 missing rounds; single-window, competitor, five-window and G1–G4 results remain unverified.

On 7 December 2026, a fresh read-only probe returned `sessionDictionaryAvailable=false`, `consoleSessionOnConsole=null`, `screenLocked=null`, and `mainDisplayAwake=false`. The benchmark runner correctly refused to launch; this is an unavailable probe state, not evidence that the Mac is locked. Desktop app inventory listed VS Code as running but could not identify monitor geometry or associate its window with the internal display, so it cannot authorize a safe trial. The fixture was regenerated and verified at 10,000 tracked paths, 100 changed files and 20,000 lines / 1,120,000 bytes. The single-window attempt stopped before creating its output directory, launching an app or touching a display. Its corrected diagnostic now says the lock state is unknown. No runtime sample was collected; the matrix remains 0/27 valid groups.

Later the same day, a system-permission probe reported an available Aqua console, internal display 1 at 1,512 × 982 pt / 120 Hz, and external display 3 at 1,920 × 1,080 pt / 60 Hz; both were awake. A single-window Loffo Release trial was pinned to internal display 1. Native preflight passed. The first two five-second resource observations also passed with Loffo foreground; at the third observation, Enterprise WeChat became foreground and overlapped the window, so the fixed idle cohort was rejected before completion. The Dock's full-display backing surface appeared in WindowServer overlap data but was safely exempted because the document was fully inside the OS visible frame; it was not the failure cause. No complete 60-second CPU or accepted idle-footprint sample was produced. The app process exited during cleanup. Raw record: `/private/tmp/loffo-reading-single-20261207-01/`. No other display was activated or used for placement; the formal matrix remains 0/27.

The 7 December offline review also corrected file-tree path identity. Tree edges and expanded-directory membership now compare exact UTF-8 bytes, so canonically equivalent but byte-distinct Git paths remain separate; expansion state copies only its retained path bytes instead of keeping old listing `Substring` storage alive. Regression tests cover separate NFC/NFD branches and exact selected-branch expansion. This is a correctness and ownership fix; no memory or latency gain is claimed. Final `scripts/check.sh` passed with 522 Swift tests, 49 performance-tool tests plus one environment-conditional skip, 9 module-boundary checks, Debug app build and bundle-integrity 2/2. The Release app also built and passed strict local signature verification; executable SHA-256 `01ce00f7fc776ef17c689449d95668a99eb7f1ff46e98fc99d4d0c44e0925c18`. Log: `/private/tmp/loffo-check-20261207-final.log`. The UI was not activated for this change. Runtime comparison and G1–G4 remain unverified.

### Retained snapshot accounting status

The current source reserves an O(1) conservative upper bound for the bounded UTF-8 input and maximum line-index bytes in one app-shared 32 MiB snapshot ledger before file IO, then shrinks that reservation to the exact retained text and index size after indexing. An active reading presentation retains the same lease as the cached snapshot; cache eviction and memory-pressure cleanup therefore do not make still-visible snapshot storage disappear from the logical count. Debug lifecycle reports expose retained snapshot bytes and lease count. Regression coverage checks pre-IO admission, budget rejection, cancellation release, retention through cache eviction, and reconciliation from the conservative bound. This is one resource category, not an application-wide physical-memory budget: possible transient Data/String overlap, Git baselines, projections, editor layout, TextKit/AppKit storage and allocator overhead are not measured. The 32 MiB value is a configured ceiling awaiting workload calibration, not measured physical memory. An experimental per-file estimate required a separate full scan (median 2.66 ms on a 1.12 MB fixture), so that path was removed; the measurement is not a timing claim for the current implementation. No runtime advantage is claimed from this accounting change.

Lease destruction now releases the shared ledger reservation synchronously through a lock-guarded O(1) state update. The previous `deinit` spawned an unstructured task, so a burst of evictions could enqueue unbounded release work and briefly leave available budget stale. A regression verifies that a dropped lease makes its full reservation immediately reusable; the shared-ledger overcommit-before-I/O regression also passes. This removes that accounting race and queued-task source, but it does not show lower process footprint or prove the 32 MiB ledger is a complete physical-memory bound.


## 2026-12-05 · Current workspace offline gate

- The current shared workspace passed `scripts/check.sh`: 514 Swift tests passed in 234.704 seconds; formatting, 9 module boundaries, localization, dependency notices, performance-tool regressions and Debug app build passed. One environment-conditional probe was skipped. Debug bundle-integrity passed 2/2.
- `scripts/build-app.sh release` completed. Its Apple Development signed output passed strict verification in the staging directory, but the published `build/Loffo.app` returned `CSSMERR_TP_NOT_TRUSTED`; the Release bundle-integrity check also failed with the same certificate trust error. This is not recorded as a verified Release artifact. A separate disposable ad-hoc arm64 Release under `/private/tmp/loffo-release-adhoc-integrity-20261205/Loffo.app` passed strict staging verification and bundle-integrity 2/2; it contains 31 regular files / 22,796,162 bytes, executable SHA-256 `52f8e1d8b24604b395869b56c863ce343226fa4e2bf78de4b24c68847603d7a4`. The ad-hoc candidate is local diagnostic evidence, not a distributable signed release.
- No GUI was launched. The console session was unavailable and the internal display asleep at the last read-only probe. The current-source Loffo/VS Code/Zed single-window and five-window CPU, physical-memory and presented-latency matrix remains **0/27 valid groups**. Visual, VoiceOver, RTL, Reduce Motion, minimum macOS/Intel and G1–G4 acceptance remain open. No 60% advantage is claimed.


## 2026-12-05 · Latest-main integration gate

- Merged the fetched `origin/main` into the local task branch, preserving the current Markdown/workspace work and integrating the newer pinned-Git index preimage validation. Added its preflight-race regression and regenerated the String Catalog export after resolving the wording conflict. The Git Graph tab hit-area refinement was already present in the integrated tree, so its cherry-pick was empty and was skipped.
- The integrated `scripts/check.sh` passed: 515 Swift tests in 218.037 seconds; formatting, 9 module boundaries, dependency/localization checks, performance-tool regressions and Debug build passed; Debug bundle-integrity passed 2/2. One conditional environment probe was skipped.
- A disposable ad-hoc arm64 Release from this integrated tree passed strict staging verification and bundle-integrity 2/2. It contains 31 regular files / 22,798,882 bytes; executable SHA-256 `87f0120ea8bb55a5d9d9322c5f2eca9b65a1100141077c0776080e16d00c4e6c`. This is a local integrity result, not Developer ID signing, notarization or a downloadable release.
- Read-only CUA reports the Mac locked, with automatic unlock paused after physical input. Following the user's direction, no unlock, display wake, app launch or external-display interaction was attempted. The current-source competitor matrix remains **0/27 valid groups**; real-app visuals, VoiceOver, full keyboard/RTL/Reduce Motion, minimum macOS/Intel and G1–G4 remain unverified. No 60% runtime advantage is claimed.


## 2026-12-05 · 最新完整门禁与 Release 候选复核

- `scripts/check.sh` 本轮退出 0：严格 Swift 格式、9 个模块导入边界、依赖/本地化与性能工具回归通过；1 项可选环境探针按条件跳过；499 项 Swift 测试通过（测试运行器报告 205.945 秒），Debug App 构建和签名通过，bundle-integrity 2/2 通过。分页专项此前曾在一次完整套件运行中报告 3 个断言失败，但独立复跑 10/10 通过，本次全量套件中的 `changesPanelLoadsNextRepositoryHistoryPage` 也通过（5.891 秒）；现有证据未能复现故障，未据此改写分页实现。
- `scripts/build-app.sh release` 退出 0。`build/Loffo.app` 为 arm64 ad-hoc Release 候选，31 个常规文件合计 22,474,061 bytes，主程序 SHA-256 `b463ad6840f672b3c4b89afdeda539dea7a678f7a28c2b9d9e7bba23799539a6`。带有当前候选路径的包完整性测试 2/2 通过，Security.framework 静态 seal 检查为 valid、trustEvaluated=false。构建脚本在 staging 包上严格签名检查通过；发布到 build/Loffo.app 后的手工 `codesign --verify --deep --strict` 返回 `CSSMERR_TP_NOT_TRUSTED`，因此最终路径没有通过受信任签名验证。该包是 ad-hoc 签名，不是 Developer ID 签名、公证或可下载分发验收。
- Release 构建与完整检查未启动 GUI。最近桌面状态为锁屏，依用户要求跳过需要解锁的实窗步骤，也未触碰外接屏。因此 Loffo/VS Code/Zed 单窗、五窗 CPU/物理内存/实际呈现延迟仍无有效新样本，矩阵维持 0/27；视觉、VoiceOver/键盘、RTL、Reduce Motion、最低 macOS/Intel 和 G1–G4 仍未验收。不得据此宣称达到 60% 领先。

## 2026-12-07 · 当前源码离线复核

- 当前整合工作树 `scripts/check.sh` 退出 0：523 项 Swift 测试通过（194.233 秒），性能工具 49 项通过、1 项条件性系统探针跳过，9 个模块边界及依赖/本地化检查通过，Debug App 构建及 bundle-integrity 2/2 通过。原始日志 `/private/tmp/loffo-check-continuation.log`。此前两次全套中的 Git 进程预算超时没有在此轮复现。
- 文件树边键从独立 `[UInt8]` 改为引用已有路径切片后，用 Release 编译器在 10,000 tracked / 100 changed fixture 上做了三进程交错诊断。基线提交 `4bc1d15` 的数组键样本为 19.088 / 8.910 / 7.800 ms；当前切片键为 9.844 / 9.003 / 7.416 ms。两种实现均产生 10,101 行、摘要 `1b56efc5f2b54030d9735d336c043386521f40358c17566cf13312d0c6271644`。这组少量样本没有显示有意义的建树时间收益，且未测分配数或峰值内存；保留改动的依据是避免逐分量数组复制并维持原始 UTF-8 路径身份，不能将其计作性能提升。
- 隔离 ad-hoc Release `/private/tmp/loffo-tree-release-20261207/Loffo.app` 的严格 seal 和 bundle-integrity 2/2 通过；主程序 SHA-256 `e3fcd1f0e552faa182ee70abeeec148fceeb7785e60afdab126e6a121b9e339f`。本机 Apple Development 身份不受信任，因此共享 `build/Loffo.app` 不是可验证的发布候选。
- 此轮未启动 GUI。三方单窗/五窗 CPU、物理内存、操作到实际呈现延迟仍无有效新样本；视觉、可访问性、最低系统/Intel 和 G1–G4 仍未验收。不据此宣称达到 60% 领先。
- 随后的只读原生应用状态检查报告 Mac 当前锁定且无法自动解锁；独立 Swift 会话探针返回的信息不可用（锁定状态为 null、主屏休眠状态为 false）。没有启动 Loffo、切换窗口或触碰外接屏。本次仅记录为桌面状态不可验，不把 Swift 探针的 null 解释成确定锁屏。

## 2026-12-07 · 前台激活监控门禁

- 空闲资源采样现在在固定区间旁运行 `window-state --watch-activations`，记录开始时前台 PID 与区间内所有应用激活事件；任一其他应用短暂切到前台都会使该轮无效。汇总器要求监控完整、PID 属于目标应用且事件中没有其他 PID，不能只凭采样端点恰好回到前台就接受结果。
- 回归结果：`performance/test-reading-sampler.py -q` 52 项通过、1 项环境条件跳过；`performance/test-reading-idle-summary.py -q` 32 项通过。`performance/window-state.swift` 的 Swift 6 编译和项目格式检查通过；随后完整 `scripts/check.sh` 退出 0。它验证采集与排除逻辑，不是性能数据。
- 当前会话探针仍报告无可用前台控制台。未启动应用；单窗、同仓五窗、异仓五窗和呈现延迟矩阵仍为 **0/27**。

## 2026-12-07 · 采样器生命周期修复与完整离线门禁

- 前台激活监视器在 readiness 数据损坏、目标前台身份不符、等待 readiness 超时及正常区间收尾时都必须退出并回收；等待 3 秒仍未退出则强制 kill 后 wait，报告该轮无效，避免残留后台监视进程污染下一轮样本。新增启动失败回收及停止超时回收回归。
- 定向结果：`PYTHONPATH=performance python3 performance/test-reading-sampler.py` 55 项通过、1 项条件性跳过；`PYTHONPATH=performance python3 performance/test-reading-idle-summary.py` 32 项通过。最终 `scripts/check.sh` 完整检查退出 0：524 项 Swift 测试、性能工具检查、模块/依赖/本地化检查、Debug 构建及 bundle-integrity 均通过。日志：`/private/tmp/loffo-check-20261207-sampler-final.log`。
- `LOFFO_ALLOW_ADHOC_RELEASE=1 scripts/build-app.sh release` 退出 0；`build/Loffo.app` strict seal 与 bundle-integrity 2/2 通过，主程序 SHA-256 `e3fcd1f0e552faa182ee70abeeec148fceeb7785e60afdab126e6a121b9e339f`。这是本机 ad-hoc 包，不是 Developer ID/公证分发候选；构建和验证均未启动 GUI。
- 这项工作只提高采样器生命周期可靠性，不是产品运行时性能提升，也没有产出新的 Loffo/VS Code/Zed 样本。由于当前小屏容不下正式五窗布局，且前台单窗试验会占用用户外接屏工作焦点，本轮没有启动或激活应用；矩阵仍为 **0/27**，所有运行时优势与 G1–G4 继续未验收。

## 2026-12-07 · A03 全局资源预算所有权复核

- 当前 composition root 确认由所有 app 窗口共享的瞬态准入池包括常规处理 2 jobs / 64 MiB、Git 基线比较 8 jobs / 64 MiB、媒体源/页面解码 1 job / `PDFPreviewLimits.maximumWorkingBytes`（约 55.5 MiB），以及缩略图驻留 64 leases / 128 MiB；文件读取的 `WorkAdmission` 字节值是并发槽计数，不是输入数据大小。
- retained-text 账本也是 app 共享实例，32 MiB 是 `.snapshot` 与 `.baseline` 合计上限，两者只是统计分类。快照 lease 随 `SnapshotText` 复制到活动阅读 presentation，缓存驱逐后可见内容仍保留计费；基线 lease 由快照/修订缓存或比较 worker 持有。当前账本未覆盖编辑索引、Outline、Diff/Markdown 投影、缩略图 PNG 字节、PDF 图片字节和 TextKit/AppKit 布局。
- 其他池仍单独限制：`PreviewCache` 估算代码 32 MiB、图片 8 MiB、PDF 16 MiB、修订记录约 9 MiB；编辑索引、Outline、语法投影和活动缩略图又各有容量。部分对象身份共享，例如缓存和显示组件可引用同一个 `PreviewThumbnail`；解码后的 `CGImage` 则是额外存储。不同池的估算不是可直接求和的唯一字节数，也不能当作物理内存硬上限。
- 当前整改方向是区分“按底层身份去重的 retained storage owner”与“任务执行期间的 transient admission”，把发布时的 lease 转移和最后 owner 释放纳入契约；AppKit/AVFoundation 分配另以 footprint/VM 工具观测。尚无证据据此调高、调低或合并现有额度，因此本轮没有改容量或宣称全局预算完成。下一步用同一单窗/多窗工作负载记录 owner 与进程 footprint，再定具体迁移及回收策略。

## 2026-12-07 · 最新 session probe

- 只读 `window-probe --session-details` 当前返回 `consoleAvailable: false`、`mainDisplayAwake: false`、`screenLocked: true`。遵循用户指示跳过需解锁/唤醒的实机项目；没有启动 GUI 或使用外接屏。三方单窗/五窗 CPU、内存和真实呈现延迟仍 **0/27** 有效组，G1–G4 与视觉/无障碍验收开放。
