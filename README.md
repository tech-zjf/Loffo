<div align="center">
  <img src="designs/brand/loffo-symbol-transparent.png" width="88" alt="Loffo's orange mascot">
  <h1>Loffo</h1>
  <p><strong>A read-only window on your working tree.</strong></p>
  <p>macOS 14+ target · <a href="#performance-in-numbers">Performance measurements</a> · <a href="#try-it">Build from source</a> · <a href="LICENSE">MIT</a></p>
</div>

Loffo is a native macOS reader for local code and Git changes. Keep it beside VS Code
or Zed, save a file in your editor, and follow the change in Loffo. Each window has
its own project, tabs and reading positions.

![Swift syntax highlighted in Loffo’s own LineDiff.swift](assets/readme/reading.png)

## Review a Git project

Open the repository folder with **⌘O** and select **Changes**. Use the comparison
menu above the file list to choose which versions to read.

| Comparison | What you see |
| --- | --- |
| Compare files to HEAD | All saved changes since the checked-out commit |
| HEAD → Index | Changes staged for the next commit |
| Index → Working Tree | Changes made since staging, including untracked files |

A partially staged file appears once in the sidebar. Switch scopes to read its two
versions. If the file has no changes in the selected scope, Loffo selects another
eligible file or shows the empty state.

Use **⌥↓ / ⌥↑** to visit changed blocks. In the default comparison, **⌥⌘R** marks the
displayed version reviewed. Saving another edit clears the mark. Switch between
unified and side-by-side views in a wide window. If a change exceeds the line-matching
budget, a banner explains the block replacement and the review action stays unavailable.

![Side-by-side review of changes to Loffo’s Git reference model](assets/readme/changes.png)

### Read the Git Graph

Click the graph icon above the Changes list to see the opened repository’s history.
Follow a line to a commit’s parent. Two lines leaving a merge commit lead to its two
parents. Branch and tag labels identify references, and **HEAD** marks the
checked-out commit with an open circle. Switching branches moves that marker.
The Changes row opens the working-tree comparison.

The **Branches** menu filters by reachability. Type the start of a branch name or use
the arrow keys, then press Return to select it. Escape keeps the current filter. **Show Remote Branches** includes
locally stored remote-tracking refs. Scroll to the bottom to load the next 30 commits.
The graph shows up to 200 commits and 200 references. Larger repositories keep the current branch and its available upstream in the list.

The upstream menu shows incoming (↓) and outgoing (↑) counts against the current
branch’s configured upstream. In **Show All**, arrows mark commits unique to each
side. Select a direction in the upstream menu to filter the graph.
Counts use the remote-tracking refs from your last fetch in your editor or terminal.

![Branch lanes and a two-parent merge in Loffo’s own Git Graph](assets/readme/git-graph.png)

Select a commit to inspect its full ID, parents, author, committer, timestamp,
message and changed paths. Selecting a path opens its line-by-line patch in a full-height editor tab.
Return to **Git Graph** to choose another file from that commit. For a merge,
the parent picker changes the comparison. Root commits show initial additions. At a shallow-clone boundary, Loffo shows when the parent is unavailable.
Renames appear as a deletion and an addition. Binary entries have no line counts.

Use **⌘F** or the magnifier to find a subject, author, reference or commit ID in the loaded rows.
Return and the arrow keys move between matches. If loading a page fails, **Retry**
keeps the rows already on screen. To compare two commits, right-click the first,
choose **Select for comparison**, then click the second. Open any path in the
result to see its patch. Hover over the tab to check both commit IDs.

## Read source and documentation

Click a file in the sidebar to open a preview tab. The next file replaces that preview.
Double-click the tab, or choose **Keep tab open** from its context menu, to keep it in
the strip. Clicking an already open file returns to its tab.
Use **⇧⌘[** and **⇧⌘]** to cycle through tabs in the focused group, including Git Graph.

Scroll the tab strip horizontally with a trackpad or mouse wheel. Drag a file from
**Files**, **Changes**, or a commit’s file list into either pane. Dropping near the
left or right edge of a single editor opens a second group on that side. Drag tabs
between groups to move them, hold **Option** to copy, or drop before another tab
to reorder. A dropped tab stays open.

**Split editor** keeps the selected comparison, including its Git scope. Git Graph
can occupy either pane. With two groups open, choosing a commit file displays its
patch beside the graph so you can continue through the file list.

Use **⌘P** to find a file by path. Outline jumps to declarations in Swift, Rust,
Python, Go, Java, JavaScript, TypeScript, JSX, TSX and PHP. File History shows the
latest 30 commits for the focused path. Select an entry to inspect its patch.
To compare two revisions of that file, right-click the starting commit, choose
**Select for comparison**, then click the ending commit. The status bar shows
the direction and the patch opens in the focused pane.
In a text file, place the caret on a line, open **History**, then choose **Last change
to line** to look up the author and commit locally. An uncommitted line is marked
explicitly. For a committed line, use **Open commit patch** to see the change at its
original path, even if the file has since moved. This action requires plain text
with LF line endings.

Double-click empty space in the title bar, tab strip or status bar to fill the
available display. Double-click again to restore the previous window frame.

Open a Markdown file and press **⇧⌘V** to switch between highlighted source and the
native preview. Long tables have their own scroll area, so you can read across columns and down through rows. Both views below show this repository’s `README.md`.

![README.md as highlighted Markdown source](assets/readme/markdown-source.png)

![README.md rendered in the native Markdown preview](assets/readme/markdown-preview.png)

### Syntax highlighting

| Files | Supported syntax |
| --- | --- |
| Application code | Swift, Rust, Java, Go, Python (including .pyi), PHP |
| JavaScript and TypeScript | JS, JSX, TS, TSX, CommonJS and ES modules, including React and Next.js source files |
| Web and styles | Vue single-file components, HTML, CSS, SCSS and Less. Vue also highlights supported embedded scripts and styles. |
| Data and documentation | JSON, JSONC, YAML, TOML and Markdown |

<details>
<summary>See Python, JSON and YAML from this repository</summary>

**Python** · `performance/measure-bundles.py`

![Python imports, a function and its loop in measure-bundles.py](assets/readme/python.png)

**JSON** · `.vscode/launch.json`

![Debug and Release launch configurations in launch.json](assets/readme/json.png)

**YAML** · `.github/workflows/check.yml`

![The triggers, permissions and jobs in Loffo’s CI workflow](assets/readme/yaml.png)

</details>

Loffo also previews still images, the first frame of animated images, up to 12 PDF pages, and supported local MP4, M4V and MOV files. Use **Import Editor Theme…** to read with supported syntax colors from a VS Code or Zed theme.

The interface is available in English. Other UTF-8 source files open as plain text. The reader accepts files up to **2 MiB**, fewer than **30,000 lines** and up to **20,000 UTF-16 units per line**. Markdown preview accepts up to **512 KiB**. Files with CRLF or CR line endings are readable. Diff reports a limitation for those endings and for unsupported Git attributes or filters. Quick Open matches file paths. Git Graph searches loaded commits. Editing, saving and Git mutations stay in your editor. The reading surface works at **720 pt** and up. Narrower windows use a unified comparison view. Imported text colors are adjusted to remain readable on the light reading surface.

![Quick Open finding editor-related files by path in Loffo's own repository](assets/readme/quick-open.png)

## Try it

Loffo is an early-stage project. The macOS 14 minimum is a development target; compatibility on the minimum OS has not completed acceptance. Current distribution packaging targets Apple silicon (arm64). arm64 and x86_64 Release binaries both cross-compile with a macOS 14 deployment target, but the minimum OS and Intel hardware have not been runtime-tested, so compatibility on either remains unverified.

### Install prebuilt release (Apple Silicon, macOS 14+)

Prebuilt GitHub Releases are ad-hoc signed (not Apple-notarized) and verified by SHA-256. Install directly to `/Applications` (or `~/Applications` if `/Applications` is not writable) with one command:

```sh
curl -fsSL https://raw.githubusercontent.com/tech-zjf/Loffo/main/scripts/install.sh | sh
```

To pin a specific release tag or install directory, set `LOFFO_VERSION=v0.1.0` or `LOFFO_INSTALL_DIR="$HOME/Applications"`.

If you prefer downloading `Loffo-<version>-arm64.zip` manually from [GitHub Releases](https://github.com/tech-zjf/Loffo/releases), unzip it, drag **Loffo.app** to **Applications**, and clear the browser quarantine attribute before opening:

```sh
xattr -dr com.apple.quarantine /Applications/Loffo.app
```

### Build from source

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
