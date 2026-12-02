# Loffo performance measurements

Measurements from 1–2 December 2026 on an Apple M5 with 16 GiB RAM, macOS 26.7.1 (25G241), arm64. The engine builds used Swift 6.4 with optimization. Measurements below cover different parts of the experience.

## Installed application size

| Application | Version | Regular-file bytes | MiB |
| --- | --- | ---: | ---: |
| Loffo local Release | 0.1.0 | 20,676,788 | 19.72 |
| Visual Studio Code | 1.148.0 | 1,049,031,485 | 1,000.43 |
| Zed | 1.30.2 | 184,277,038 | 175.74 |

The measured Loffo executable has SHA-256 prefix `b69353126bf1`. Each value sums the logical lengths of regular file entries inside one installed bundle. Symlinks, user profiles, downloaded extensions, external runtimes and shared macOS frameworks are outside the count. APFS allocation and compressed download sizes are different measurements. For each editor, the size reduction is `100 × (editor bytes − Loffo bytes) / editor bytes`. [Exact byte counts, versions and executable hashes](app-bundles.json)

The three apps serve different workflows. Loffo opens the working tree for read-only review. VS Code and Zed also let you stage changes and make commits. Bundle size is useful when choosing a companion app. Runtime comparisons need a shared reading workload. [VS Code source control](https://code.visualstudio.com/docs/sourcecontrol/overview) · [Zed Git](https://zed.dev/docs/git)

Run this from the repository root after building Loffo in Release mode.

```sh
python3 performance/measure-bundles.py build/Loffo.app \
  '/Applications/Visual Studio Code.app' /Applications/Zed.app
```

## What happens inside Loffo on a 20,000-line file

A generated Git repository contains 10,000 tracked files and 100 changed files. Its `reading.ts` has 100 scattered line substitutions. Both the base revision and working copy are 1,120,000 bytes. The numbers below compare two recorded Loffo builds per operation. The two optimizations were measured at different points in development.

| Operation | Before, three process medians (ms) | After, three process medians (ms) | Median change |
| --- | --- | --- | ---: |
| UTF-8 decode, limits check and UTF-16 line index | 19.573 / 20.083 / 21.762 | 4.833 / 4.912 / 4.977 | **−75.5%** |
| Exact line diff, including splitting both inputs | 26.142 / 26.280 / 26.268 | 5.741 / 5.768 / 5.940 | **−78.0%** |

The reader builds the UTF-16 offsets while validating the document, saving a second scan. Both implementations yield 20,001 line starts, including the trailing empty line. The diff engine splits at UTF-8 boundaries and bounds its search storage by edit distance. Its result reconstructs both input files byte for byte, with 100 additions and 100 deletions.

The clock starts with data in memory. File I/O, Git, syntax refinement, drawing and presentation are outside these intervals. Each comparison used three pairs of fresh processes in alternating order. Reading discarded three warm-ups and retained twelve samples per process. Diff discarded two warm-ups and retained ten. The headline time is the median of the three process medians. The archived samples identify the historical builds by executable hash. [Raw timings and fixture hashes](engine-samples.json)

### Repeat the current implementation

From the repository root, create a disposable Git fixture and run both Release drivers. The fixture and output directory can also be used for the foreground trials below.

```sh
work=$(mktemp -d)
fixture=$(python3 performance/generate-standard.py | python3 -c 'import json, sys; print(json.load(sys.stdin)["root"])')
python3 performance/run-engines.py "$fixture" > "$work/engine-samples.json"
cat "$work/engine-samples.json"
```

The runner uses the installed SwiftPM backend. It supports both Swift Build and the native backend. It checks the fixture's Git status, input hashes, line count, offset checksum and edit counts. Each driver runs in three fresh processes. The JSON contains the raw nanoseconds and the median of the three process medians for this checkout. Use the archived samples above for the historical before/after comparison. [Runner](run-engines.py) · [Line-index driver](measure-reading-lines.swift) · [Diff driver](measure-line-diff.swift) · [Fixture generator](generate-standard.py)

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

To contribute a comparable run, follow the same protocol.

1. Use the generated fixture on AC power. Record the CPU, RAM, macOS build, display refresh rate, editor versions and executable hashes. Start fresh app processes with warm filesystem caches. Use isolated editor profiles, trust only the generated fixture, and record any enabled extensions or language services.
2. Open `reading.ts`, verify the `benchmark` branch and 100 changed files, then return to the code. Place the visible, foreground window at the same coordinates and size on the same display for all three apps. Leave it unobstructed.
3. Record whole-process-tree physical footprint at the beginning and end, plus CPU seconds across 60 seconds. The sampler checks focus, geometry and process identity every five seconds. Record excluded trials and the reason. Rotate editor order and retain at least three complete trials per editor before calculating a median or relative difference.
4. Measure interactions in separate runs. For cold open, warm switching and scrolling, associate an input timestamp with the first **presented frame** containing the requested content. Report p50/p95/p99 with at least 1,000 observations per configuration. Repeat for one and five visible project windows.

First package a Release build with `scripts/build-app.sh release`. Use the same working directory and fixture throughout a session. [Release signing options](../Apps/Loffo/README.md)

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

In the VS Code and Zed trials, inspect the dedicated window and write `verified-ui.json` in that trial's output directory while the launcher waits. Include the PID in `instance.json`, absolute document path in `document`, branch in `branch`, observed line in `visibleCode`, `trust: "trusted"`, `changedFiles: 100` and `oneEditorWindow: true` when verified. Add how you verified the UI. VS Code's launcher also checks its built-in Git log. After all rounds, pass the trial directories to the summarizer. Public results should use fixture hashes and omit local user and profile paths. [Editor launcher](run-editor-reading.py) · [Sampler](sample-editor-idle.py) · [Summarizer](summarize-reading-idle.py)

The project's targets include a warm file switch to first visible text at p95 ≤ 50 ms and first visible text for a 1 MiB source at p95 ≤ 150 ms. These targets remain open. For a missed target, include the input, display refresh rate and corresponding frame trace so others can reproduce it.
