<div align="center">
  <img src="designs/brand/loffo-symbol-transparent.png" width="88" alt="Loffo's orange mascot">
  <h1>Loffo</h1>
  <p><strong>A read-only window on your working tree.</strong></p>
  <p>Targets macOS 14+ · <a href="#performance-in-numbers">Performance measurements</a> · <a href="#try-it">Build from source</a> · <a href="LICENSE">MIT</a></p>
</div>

Keep Loffo open beside VS Code, Zed or a coding agent. Pick a file and watch edits arrive from disk. When a change catches your eye, open its diff against Git HEAD and step through it before you stage anything in your editor. Loffo reads local folders and Git repositories without an account.

![Loffo reading its own Swift diff engine, with LineDiff.swift selected in the file tree](assets/readme/reading.png)

## What works today

- **Navigate a project.** Browse the file tree, search paths with fuzzy Quick Open, and use ↑, ↓ and Return to open a result. Outline jumps to parsed declarations in Swift, Rust, Python, Go, Java, JavaScript, TypeScript, JSX, TSX and PHP. It labels unsupported languages and partial results. History shows recent commits for the selected file.
- **Review uncommitted work.** Switch between unified and side-by-side diffs. Use **⌥↓ / ⌥↑** to visit changed blocks. Mark individual files reviewed against the version you saw. A later content change makes that marker pending review again. Changes compares the working tree with a captured HEAD. Added and untracked files use an empty baseline, including before the first commit. Deleted text files show their removed lines.
- **Read related material.** Toggle native Markdown preview with **⇧⌘V**, inspect still images and the first frame of animated images, preview up to 12 PDF pages, or play supported local MP4, M4V and MOV files.
- **Follow a project over time.** Git Graph shows commit history. Each project window owns its selection and reading position. Import supported syntax colors from a VS Code or Zed theme in **Import Editor Theme…**.

![Loffo comparing changes to UnifiedProjection.swift in its own working tree](assets/readme/changes.png)

### Syntax highlighting

| Files | Supported syntax |
| --- | --- |
| Application code | Swift, Rust, Java, Go, Python (including .pyi), PHP |
| JavaScript and TypeScript | JS, JSX, TS, TSX, CommonJS and ES modules, including React and Next.js source files |
| Web and styles | Vue single-file components, HTML, CSS, SCSS and Less. Vue also highlights supported embedded scripts and styles. |
| Data and documentation | JSON, JSONC, YAML, TOML and Markdown |

The interface is available in English. Other UTF-8 source files open as plain text. The reader accepts files up to **2 MiB**, fewer than **30,000 lines** and up to **20,000 UTF-16 units per line**. Markdown preview accepts up to **512 KiB**. Files with CRLF or CR line endings are readable. Diff reports a limitation for those endings and for unsupported Git attributes or filters. Search currently matches file paths. Editing, saving and Git mutations stay in your editor. The reading surface works at **720 pt** and up. Narrower windows use a unified comparison view. Imported text colors are adjusted to remain readable on the light reading surface.

![Quick Open finding editor-related files by path in Loffo's own repository](assets/readme/quick-open.png)

## Try it

Build the Debug app on macOS 14 or later with a compatible Xcode that includes Swift 6. The first build downloads the pinned dependencies. No Apple signing certificate is required.

```sh
git clone https://github.com/tech-zjf/Loffo.git
cd Loffo
scripts/build-app.sh debug
open build/Loffo-Debug.app
```

Create a disposable Git project to try file watching and Diff.

```sh
demo=$(mktemp -d "${TMPDIR:-/tmp}/loffo-demo.XXXXXX")
(
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  printf 'export const status = "Draft";\n' > "$demo/reading.ts"
  git -C "$demo" init -q -b main &&
  git -C "$demo" add reading.ts &&
  git -C "$demo" -c user.name="Loffo Demo" -c user.email="demo@example.invalid" commit -qm Baseline
)
printf '%s\n' "$demo"
```

Press **⌘O** in Loffo and choose the printed folder. Open `reading.ts` using **⌘P**. Edit and save that file in your normal editor, or run `printf 'export const status = "Ready";\n' > "$demo/reading.ts"` in the same shell. Loffo refreshes the text. Select `reading.ts` under **Changes** to see the diff against the baseline commit.

## Performance in numbers

On the same Apple M5 Mac, the three installed arm64 apps occupied the following **logical file sizes** on 2 December 2026. Loffo is a locally built Release. VS Code and Zed are the installed editor distributions.

| Installed app | Bundle size | How much smaller Loffo is |
| --- | ---: | ---: |
| **Loffo 0.1.0** | **19.72 MiB** | — |
| VS Code 1.148.0 | 1,000.43 MiB | 98.0% |
| Zed 1.30.2 | 175.74 MiB | 88.8% |

We timed two operations on a **20,000-line TypeScript file** with 100 edited lines. Each row compares the Loffo implementation immediately before and after its optimization.

| Loffo operation on data already in memory | Before | After | Time saved |
| --- | ---: | ---: | ---: |
| Validate UTF-8 and build the line index | 20.083 ms | **4.912 ms** | 75.5% |
| Compute the full line diff | 26.268 ms | **5.768 ms** | 78.0% |

In two fresh launches of the same Loffo build, opening the benchmark repository and its 20,000-line file used **87.30 MiB** of whole-process-tree memory at the first unobstructed foreground sample. Both runs lost focus five seconds later. The three-editor tests have **0 complete matched sets** for 60-second foreground memory and idle CPU. Input-to-screen latency and five-window behavior also remain open measurements. The report includes raw samples, exact versions, the fixture generator and commands to repeat the work. [Performance report](performance/README.md)

## Help build Loffo

The next milestone is reviewing a changing repository without losing your place, including when several projects are open. Here are three ways to contribute.

- **Language coverage.** Bring a small real file with a miscolored token and the capture you expected. Use the [language support guide](Packages/LoffoKit/README.md#language-support) to find the registry, queries and syntax tests.
- **Git fidelity.** Bring a minimal repository where Git and Loffo disagree. Include line endings, relevant attributes and the expected diff. CRLF comparisons are one open area.
- **Runtime measurements.** Repeat the single-window reading workload on another Mac, or capture input-to-presented-frame timing. Include the fixture hashes, versions and all trial results. [Measurement protocol](performance/README.md)

[Contributing guide](CONTRIBUTING.md) · [Open an issue](https://github.com/tech-zjf/Loffo/issues/new/choose) · [Report a security issue privately](SECURITY.md) · [App builds and distribution](Apps/Loffo/README.md)

## License

Loffo is distributed under the [MIT License](LICENSE). Bundled grammars and other dependencies retain their own [third-party notices](Packages/LoffoKit/THIRD_PARTY_NOTICES.md).
