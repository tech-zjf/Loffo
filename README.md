<div align="center">
  <img src="designs/brand/loffo-symbol-transparent.png" width="88" alt="Loffo's orange mascot">
  <h1>Loffo</h1>
  <p><strong>A read-only window on your working tree.</strong></p>
  <p>macOS 14+ target · <a href="#performance-in-numbers">Performance measurements</a> · <a href="#try-it">Build from source</a> · <a href="LICENSE">MIT</a></p>
</div>

Loffo is an early-stage project. The macOS 14 minimum is a development target; compatibility on the minimum OS has not completed acceptance. Current distribution packaging targets Apple silicon (arm64). arm64 and x86_64 Release binaries both cross-compile with a macOS 14 deployment target, but the minimum OS and Intel hardware have not been runtime-tested, so compatibility on either remains unverified. There is no signed and notarized public release yet, so the current path is to build from source.

Keep Loffo open beside VS Code, Zed or a coding agent. Pick a file and watch edits arrive from disk. When a change catches your eye, open its diff against Git HEAD and step through it before you stage anything in your editor. Loffo reads local folders and Git repositories without an account.

![Loffo reading its own Swift diff engine, with LineDiff.swift selected in the file tree](assets/readme/reading.png)

## What works today

- **Navigate a project.** Browse the file tree, search paths with fuzzy Quick Open, and use ↑, ↓ and Return to open a result. Outline jumps to parsed declarations in Swift, Rust, Python, Go, Java, JavaScript, TypeScript, JSX, TSX and PHP. It labels unsupported languages and partial results. History shows recent commits for the selected file.
- **Review uncommitted work.** Switch between unified and side-by-side diffs. Use **⌥↓ / ⌥↑** to visit changed blocks. Mark individual files reviewed against the version you saw. A later content change makes that marker pending review again. The default **Review** view compares the working tree with a captured HEAD. Added and untracked files use an empty baseline, including before the first commit. Deleted text files show their removed lines.
- **Inspect the staging area.** In the Changes comparison menu, choose **HEAD → Index** to see what would enter the next commit, or **Index → Working Tree** to see edits made since staging. The sidebar lists each path once. Switching scope keeps the path when it has changes on that side, selects another eligible path when available, and shows an empty state when that scope has no changes.
- **Read related material.** Toggle native Markdown preview with **⇧⌘V**, inspect still images and the first frame of animated images, preview up to 12 PDF pages, or play supported local MP4, M4V and MOV files.
- **Follow a project over time.** Git Graph shows commits reachable from local branches, remote-tracking refs and tags, with bounded paging and an explicit warning when the ref limit is reached. Each project window owns its selection and reading position. Import supported syntax colors from a VS Code or Zed theme in **Import Editor Theme…**.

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

### Your first review

If you received a preview ZIP, double-click it in Finder. Drag **Loffo** to **Applications** and open it there. If your browser already expanded the ZIP, start with the downloaded app.

1. In Loffo, press **⌘O** and choose a local Git project with an existing commit. Open **Changes** in the sidebar. A clean project will show an empty list.
2. In your usual editor, change one line in a tracked text file and save. Return to Loffo and select that file under **Changes**. The diff shows the saved change against the committed version.
3. Choose **Mark as reviewed** in the diff toolbar, or press **⌥⌘R**. Save a second edit to that file in your editor. Return to the same Loffo window. The diff shows the new edit and the reviewed mark clears.

If Loffo needs permission to read the folder, choose **Open Folder…** to select a readable project, or restore access to the original folder and choose **Try Again**.

With a Changes row focused, use **↑ / ↓** to move between files, **I** to inspect the full path, and **Return** to open its diff. If Git is unavailable, you can still browse files. After installing the Xcode Command Line Tools or Homebrew Git at its standard location, press **⌘O** in the same Loffo window and choose the project folder again. Loffo checks for Git as it reopens the folder.

To try this with a disposable project, run the following in Terminal.

```sh
demo=$(mktemp -d "${TMPDIR:-/tmp}/loffo-demo.XXXXXX") &&
(
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  printf 'export const status = "Draft";\n' > "$demo/reading.ts" &&
  git -C "$demo" init -q -b main &&
  git -C "$demo" add reading.ts &&
  git -C "$demo" -c user.name="Loffo Demo" -c user.email="demo@example.invalid" commit -qm Baseline
) && printf '%s\n' "$demo"
```

In Loffo’s **Open Folder** dialog, press **⇧⌘G**, paste the printed folder path, press **Return**, then choose **Open**. For the first edit, save `reading.ts` in your editor, or run `printf 'export const status = "Ready";\n' > "$demo/reading.ts"` in the same shell. After marking the file as reviewed, change `Ready` to `Done` and save to see the mark clear.

## Performance in numbers

On the same Apple M5 Mac, the three arm64 app bundles contained the following **regular-file bytes** on 5 December 2026. Loffo is an ad-hoc local Release candidate with main executable SHA-256 `5cdb2a40c1bc3a32a7dbc56fff9003b4c1c19ea7dfca574870b4cb6d86795be5`; it is not a signed or notarized download. VS Code and Zed are the installed editor distributions. Bundle size does not measure runtime resource use. [Exact counts and executable hashes](performance/app-bundles-current-2026-12-05-r4.json)

| Installed app | Bundle size | How much smaller Loffo is |
| --- | ---: | ---: |
| **Loffo 0.1.0** | **21.34 MiB** | — |
| VS Code 1.148.0 | 1,000.43 MiB | 97.87% |
| Zed 1.30.2 | 175.74 MiB | 87.86% |

We timed two operations on a **20,000-line TypeScript file** with 100 edited lines. Each row compares the Loffo implementation immediately before and after its optimization.

| Loffo operation on data already in memory | Before | After | Time saved |
| --- | ---: | ---: | ---: |
| Validate UTF-8 and build the line index | 20.083 ms | **4.912 ms** | 75.5% |
| Compute the full line diff | 26.268 ms | **5.768 ms** | 78.0% |

Three recent Loffo trials reported 87.30 MiB in two runs and 87.84 MiB in another at the first unobstructed sample; all lost focus at the next five-second check. These are incomplete point-in-time diagnostics, not steady-state or comparative memory results. The three-editor tests have **0 complete matched sets** for 60-second foreground memory and idle CPU. Input-to-screen latency and five-window behavior also remain open measurements. The report includes raw samples, exact versions, the fixture generator and commands to repeat the work. [Performance report](performance/README.md)

## Help build Loffo

The next milestone is reviewing a changing repository without losing your place, including when several projects are open. Here are three ways to contribute.

- **Language coverage.** Bring a small real file with a miscolored token and the capture you expected. Use the [language support guide](Packages/LoffoKit/README.md#language-support) to find the registry, queries and syntax tests.
- **Git fidelity.** Bring a minimal repository where Git and Loffo disagree. Include line endings, relevant attributes and the expected diff. CRLF comparisons are one open area.
- **Runtime measurements.** Repeat the single-window reading workload on another Mac, or capture input-to-presented-frame timing. Include the fixture hashes, versions and all trial results. [Measurement protocol](performance/README.md)

[Contributing guide](CONTRIBUTING.md) · [Open an issue](https://github.com/tech-zjf/Loffo/issues/new/choose) · [Report a security issue privately](SECURITY.md) · [App builds and distribution](Apps/Loffo/README.md)

## License

Loffo is distributed under the [MIT License](LICENSE). Bundled grammars and other dependencies retain their own [third-party notices](Packages/LoffoKit/THIRD_PARTY_NOTICES.md).
