# Loffo performance measurements

Measurements recorded 1–5 December 2026 on an Apple M5 with 16 GiB RAM, macOS 26.7.1 (25G241), arm64. The engine builds used Swift 6.4 with optimization. Measurements below cover different parts of the experience.

## Installed application size

| Application | Version | Regular-file bytes | MiB |
| --- | --- | ---: | ---: |
| Loffo local Release (historical sample) | 0.1.0 | 20,676,788 | 19.72 |
| Visual Studio Code | 1.148.0 | 1,049,031,485 | 1,000.43 |
| Zed | 1.30.2 | 184,277,038 | 175.74 |

The measured Loffo executable has SHA-256 prefix `b69353126bf1`. Each value sums the logical lengths of regular file entries inside one installed bundle. Symlinks, user profiles, downloaded extensions, external runtimes and shared macOS frameworks are outside the count. APFS allocation and compressed download sizes are different measurements. For each editor, the size reduction is `100 × (editor bytes − Loffo bytes) / editor bytes`. [Exact byte counts, versions and executable hashes](app-bundles.json)

On 5 December 2026, I rebuilt the current working tree as an arm64 ad-hoc Release candidate and measured its bundle beside the installed apps on the same M5. The latest candidate contains **22,380,101 bytes (21.34 MiB)**, which is **97.87% smaller than VS Code 1.148.0** and **87.86% smaller than Zed 1.30.2** by regular-file bytes. The measurement records the Loffo executable SHA-256 `5cdb2a40c1bc3a32a7dbc56fff9003b4c1c19ea7dfca574870b4cb6d86795be5`; the installed competitor versions and executable hashes are pinned in the raw record. The app-seal verifier accepts this candidate while explicitly recording that certificate trust was not evaluated. It is not a Developer ID-signed or notarized download. Bundle size supports the lightweight-install claim only; it says nothing about runtime memory, CPU, latency or visual behavior. [Latest raw bundle measurements and executable hashes](app-bundles-current-2026-12-05-r4.json). The previous 5 December candidates are retained [here](app-bundles-current-2026-12-05-r3.json), [here](app-bundles-current-2026-12-05-r2.json), and [here](app-bundles-current-2026-12-05.json); the 4 December record is [here](app-bundles-current-2026-12-04.json).

### Source and Release validation

On 5 December 2026, the current Changes-list navigation and VoiceOver-resize source passed `scripts/check.sh` in the host environment: strict Swift formatting, module/import and localization checks, performance-tool regressions, all **481 Swift tests**, Debug build, codesign verification and bundle-integrity checks. The matching arm64 Release candidate was built with the explicit disposable ad-hoc option `LOFFO_CODESIGN_IDENTITY= LOFFO_CODESIGN_KEYCHAIN= LOFFO_ALLOW_ADHOC_RELEASE=1 scripts/build-app.sh release`; codesign verification and the foreground collector's Security.framework seal validation passed with `trustEvaluated: false`. It contains 31 regular files and 22,382,853 bytes; its executable SHA-256 is `9cb82a69f2785386527e4e1f7064a0b15415680812212a0a4b35484263a0f01b`, matching the 5 December bundle record above. This is a disposable ad-hoc candidate; Developer ID signing, notarization, foreground launch, real-window and VoiceOver validation and all G1–G4 runtime gates remain open.

After the Git Graph error-isolation fix and dark-theme import regression were added, the current source passed `scripts/check.sh` with **482 Swift tests** and the same formatting, module/import, localization, performance-tool, Debug build, codesign and bundle-integrity gates. One optional reading-resource test was skipped because its compiled macOS probe was unavailable. The production source was also built as a disposable arm64 ad-hoc Release candidate and passed strict local bundle-integrity checks; its executable SHA-256 is `9c3d7eeea21943a9921d13cb4f24a05781631c06ffa38f7626b937436ebf0af0`. Its same-machine installed bundle measurement is recorded in [the latest bundle sample](app-bundles-current-2026-12-05-r2.json). These checks do not supply foreground runtime, visual, VoiceOver or G1–G4 evidence.

After adding the revision-cache byte diagnostic regression, the latest source passed `scripts/check.sh` with **483 Swift tests**. This includes the cross-target Debug app build, signature and bundle-integrity checks; the optional reading-resource test was skipped because its compiled macOS probe was unavailable. The same working-tree source was rebuilt again as an isolated arm64 ad-hoc Release candidate; strict local signature verification and both bundle-integrity checks passed. The bundle measures **22,380,101 regular-file bytes (21.34 MiB)** against the installed VS Code 1.148.0 and Zed 1.30.2 bundles. Its executable SHA-256 is `5cdb2a40c1bc3a32a7dbc56fff9003b4c1c19ea7dfca574870b4cb6d86795be5`; exact counts and hashes are in [the current source bundle sample](app-bundles-current-2026-12-05-r4.json). This size comparison does not measure runtime resources or UI behavior.

Isolated optimized builds also succeeded for `arm64-apple-macosx14.0` and `x86_64-apple-macosx14.0` with the pinned SwiftPM dependencies. `file` and `lipo` confirm each output is its requested single architecture, and `vtool` reports `minos 14.0` for both; this verifies compilation, not runtime compatibility on macOS 14 or Intel. The release packaging scripts and GitHub distribution workflow produce arm64 artifacts today. Intel installation, launch, folder authorization, rendering, performance and lifecycle remain unverified because this host is Apple silicon; README now describes that limit explicitly.

The Changes list now always displays the basename, including duplicate and long filenames. Full paths remain on the row's hover tooltip and accessibility label. Removing the per-list parent-path and compact-label projection reduced the arm64 Release bundle from **22,236,255 to 22,138,063 bytes** (98,192 bytes, 0.44%) between the adjacent candidates. This size comparison does not measure render time, CPU or memory; a 10,000-change foreground run still needs the normal-window benchmark. The arm64 ad-hoc Release candidate at the time passed strict codesign verification and both bundle-integrity checks; its executable SHA-256 was `31ee832ea96d12e86acc08aacbacb05f0a4f3019fcb3e61f8fd8595cb2d5a3fa`, with 22,246,687 regular-file bytes. Neither build validation nor bundle size establishes runtime performance.

#### Initial editor insertion with a restored reading position

- **Original path:** On a first mount with a saved selection or scroll anchor, the editor built `TextPatch.between("", fullText)` to insert a document whose validated UTF-16 length was already available. This needlessly scanned the incoming document to derive an insertion range; mapping the saved position into the new snapshot was still required.
- **Updated path:** Insert the initial text directly using the validated UTF-16 length. Map the saved selection and anchor under the shared interactive work admission, preserving cancellation and memory accounting.
- **Evidence and limits:** `compactMarkdownRestoresFocusedSelectionAcrossHiddenSourceEdits` verifies restored selection, scroll anchor and focus. The full `scripts/check.sh` and Release build pass. No before/after timing or presented-frame sample was collected, so the latency reduction is not quantified and this is not a measured performance claim.

#### Git executable capability detection under transient failure

- **Original path:** `ExecutableSelection` used `try?` around a bounded `git --version` probe. This treated scheduler/capacity errors and process timeouts as if Git were absent, then cached that miss; users could see a Git-unavailable workspace until an explicit recheck.
- **Updated path:** Propagate probe execution errors and return to the unresolved state so the next request can retry. A missing or incompatible candidate that returns normally is still cached as unavailable, preserving ordinary-folder browsing behavior.
- **Evidence and limits:** `transientGitCapabilityProbeFailureRemainsRetryable` times out the first probe, replaces the candidate with a valid executable, and confirms the same runner succeeds on its next query. `scripts/check.sh` and the Release build pass. This fixes transient-failure classification; it does not change measured Git speed or establish an end-to-end performance gain.

- **Follow-up correctness review:** A later trace found that `LocalWorkspace.scanFiles` still propagated a transient `git --version` timeout, preventing workspace opening. It now enumerates ordinary folders fully and marks folders with present or indeterminate Git metadata as limited. `transientGitProbeFailureKeepsFoldersBrowsableAndRepositoriesLimited` covers both outcomes; the serial full Swift suite passed 477 tests and `scripts/check.sh` exited 0. This is a browsing-correctness fix, not a performance measurement. The Mac remained locked, so no live window or competitor sample was taken.

The three apps serve different workflows. Loffo opens the working tree for read-only review. VS Code and Zed also let you stage changes and make commits. Bundle size is useful when choosing a companion app. Runtime comparisons need a shared reading workload. [VS Code source control](https://code.visualstudio.com/docs/sourcecontrol/overview) · [Zed Git](https://zed.dev/docs/git)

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
  performance/PresentedLatencyState.swift \
  performance/PresentedLatencyWindowIdentity.swift \
  performance/capture-presented-latency.swift \
  -framework AppKit -framework ApplicationServices -framework CoreMedia \
  -framework CryptoKit -framework ScreenCaptureKit -framework Vision \
  -o "$work/capture-presented-latency"
"$work/capture-presented-latency" --window-id "$window_id" \
  --reset-text 'Loffo fixture 00000' --target-text 'Loffo fixture 19999' \
  --seconds 600 "$work/loffo-scroll-latency.json"
```

The tool requires explicit Screen Recording and Accessibility permissions. It cross-checks the requested WindowServer ID against the target process's on-screen window inventory and rejects duplicate frames, because Accessibility exposes focused-window geometry but not a WindowServer ID. It identifies the one display containing the target window, requires a valid current mode refresh rate, and asks ScreenCaptureKit for the display's native refresh rate instead of capping capture at 60 FPS. Reports include the current display refresh rate and the observed capture FPS. Stacked cohort windows remain eligible for resource diagnostics only, never ambiguous input-to-present measurements. `--seconds` is a hard stop; start with a short calibration run before a 1,000-observation round. The JSON marks the run eligible only after 1,000 valid observations and no invalid triggers; this is not a claim that the capture method is calibrated. Before using numbers, verify timebase correlation, key delivery and exact target-window focus, compare an independent frame inspection, quantify full observer overhead (the OCR p95 alone is not sufficient), and confirm the observed capture rate tracks the display without dropped frames. Use the same automation and capture mode for all three apps. Run it separately from CPU/memory trials because OCR and ScreenCaptureKit add load. The automated scroll measurement covers warm end-of-document navigation; it does not measure cold open or file switching. [Capture adapter](capture-presented-latency.swift) · [Timestamp state machine](PresentedLatencyState.swift) · [Window identity guard](PresentedLatencyWindowIdentity.swift) · [Regression runner](test-presented-latency.py)

First package a Release build with `scripts/build-app.sh release`. Use the same working directory and fixture throughout a session. [Release signing options](../Apps/Loffo/README.md)

The Loffo foreground and retained-window launchers verify the local app bundle with Security.framework before starting a trial. They check all architectures, nested code, the strict resource seal, app-bundle structure and contained symlinks; the result is recorded as `codeIntegrity`. This local measurement check deliberately does **not** evaluate certificate trust. A candidate whose certificate chain is unavailable can still be measured for engineering comparison, but the report cannot be used as signing, Gatekeeper, notarization or distribution evidence. Release packaging keeps its separate Developer ID and notarization gates. The regression suite verifies both a valid local bundle with `trustEvaluated: false` and rejection after a sealed resource is changed.

For idle runs, compile the probe and list available displays. The commands below start independent trials. Each output path must be new, and its parent directory must exist.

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

The initial close establishes the retained baseline. Ten subsequent open/close pairs use the same window group and normal AppKit close action. The runner checks the remaining WindowServer identities, native text, Git state and viewport at every step. It captures subscriptions, active work, editor-index cache, weak references to retired windows and models, a WindowServer observation, and a 100 ms process-tree footprint sample. After the tenth pair it waits 30 seconds, records the final resources and closes the remaining windows. Use the recorded end condition and footprint series to diagnose accumulation. A background trial or a layout exclusion cannot satisfy foreground acceptance.
