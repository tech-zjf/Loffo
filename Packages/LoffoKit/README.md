# LoffoKit

The Swift 6 package contains the reader and change-review implementation. The [macOS app](../../Apps/Loffo/) assembles these modules and injects their dependencies into each window.

| Module | Where to make a change |
| --- | --- |
| LoffoDomain | Immutable snapshots, version identities, UTF-16 text ranges, capability protocols and explicit limits. |
| LoffoProcessing | Shared bounded CPU/memory admission and subscriber-aware immutable projection caching. |
| LoffoDocument | Read bounded snapshots, validate and index text, and parse Markdown into preview content with Foundation. |
| LoffoSyntax | Register languages, select queries, refine source highlighting with bounded Tree-sitter workers, and handle embedded languages. |
| LoffoDiff | Compare immutable input and return changed lines while preserving their terminators. |
| LoffoInfrastructure | Read the filesystem, observe changes and run bounded Git commands through GitRunner. |
| LoffoDesignSystem | Shared visual tokens, controls and scroll appearance. |
| LoffoEditorUI | Draw text and diff decorations in AppKit and TextKit 2, manage selection and restore the reading position. |
| LoffoFeatures | Own the workspace state, navigation, review and preview lifecycles for each window. |

## Module boundaries & source layout

Import boundaries are enforced automatically by `scripts/check-module-boundaries.py`:

```mermaid
graph LR
    Domain["LoffoDomain"]
    Processing["LoffoProcessing"] --> Domain
    Document["LoffoDocument"] --> Processing
    Syntax["LoffoSyntax"] --> Processing
    Diff["LoffoDiff"] --> Processing
    Infra["LoffoInfrastructure"] --> Document
    Infra --> Processing
    Design["LoffoDesignSystem"]
    EditorUI["LoffoEditorUI"] --> Design
    EditorUI --> Processing
    Features["LoffoFeatures"] --> EditorUI
    Features --> Design
    Features --> Processing
```

Sources inside the larger modules are grouped by domain concern:

```text
Sources/
├── LoffoDomain/          Crypto/ · Diff/ · Document/ · Git/ · Markdown/ · Localization/
├── LoffoProcessing/      WorkAdmission · SharedProjectionCache · RetainedByteLedger
├── LoffoDocument/        Snapshot loading · UTF-8 validation · MarkdownPreviewParser
├── LoffoSyntax/          Engine/ · Languages/ · SyntaxQueries/ · Vendor/
├── LoffoDiff/            LineDiff & AnchorPartitionDiff (bounded LCS, Myers, Patience/Histogram anchors & inline word diff)
├── LoffoInfrastructure/  Git/ · Media/ · Observation/ · Workspace/
├── LoffoDesignSystem/    Palette · Typography · LoffoControls · LoffoCursor · LoffoModalCard · LoffoPopover · ScrollTrackInsets
├── LoffoEditorUI/        Chrome/ · Editor/ · Media/ · RichText/
└── LoffoFeatures/        Comparison/ · EditorGroups/ · History/ · Markdown/
                          Media/ · Navigation/ · Search/ · Settings/ · Sidebar/ · Workspace/
```

## Editor groups and tabs

Each workspace owns a primary tab group and an optional companion group. A file tab
identifies the relative path by its original UTF-8 bytes. A historical patch also
identifies the commit and comparison parent. Each group has one replaceable preview.
A pinned tab keeps its identity and a small reading bookmark. Inactive tabs own no
TextKit view, file subscription, decoder or parser. Reopening a file reads its current
version through the workspace services.

The tab strip retains widths for all tabs and mounts controls for the viewport and
one neighbour on each side. It reveals a selection from its position even when
the button is offscreen. Scrolling alone does not change the selection. Window
commands resolve the focused group at invocation, so keyboard navigation can
reach every tab without keeping its buttons alive.

Each group resolves one `EditorPane`. Its destination supplies the editor, path,
scope, toolbar, navigation, history and outline. A tab keeps independent bookmarks
for unified text and both split columns. Only the visible editor holds a snapshot
for mapping the reading position across external saves.

A visible source pane reuses one TextKit surface across ordinary source files.
Switching releases the previous document binding, saves its bookmark and retires
its selection callbacks. A pending read clears stale text. Review surfaces have
a separate lifetime so a recycled reader cannot certify a new comparison.
Sidebar rows only rebuild when their file, selection or appearance changes.

The workspace owns observation, the current Changes scan and the display receipt
required for marking a review. An `EditorPaneSession` loads a standalone document
only while it is visible. Readers share admission, preview caches and syntax work.
Showing the graph suspends the covered document. A successful Changes scan publishes
its file kinds before waking comparison tabs. Staging tabs use both the record group
and the original path bytes when resolving a new index snapshot.

Historical patches compare two immutable object IDs, or a root commit and an empty
tree. Git Graph and File History share the ordered comparison controls. File History
checks both revisions against the current list and the repository path bytes.
An empty patch requires a successful Git comparison and a verified file object.
Line history runs only on request for the displayed snapshot, with the live
editor translating its selection from UTF-16 to a one-based line number. Git Graph
keeps a failed page's offset and its existing rows for a retry.
The interaction follows the preview and editor-group conventions described by
[VS Code](https://code.visualstudio.com/docs/editing/getting-started/userinterface#_preview-mode)
and [Zed](https://zed.dev/docs/reference/all-settings#preview-tabs).

## Language support

| Change | Location |
| --- | --- |
| File extensions, grammar bindings and query selection | [Language registry](Sources/LoffoSyntax/Languages/SyntaxGrammar.swift) |
| Highlight captures and shared query fragments | [Syntax queries](Sources/LoffoSyntax/SyntaxQueries/) |
| Embedded script and style regions in Vue | [Vue syntax](Sources/LoffoSyntax/Languages/VueSyntax.swift) |
| Parser ownership, cancellation and UTF-16 projection | [Syntax engine](Sources/LoffoSyntax/Engine/) |
| Shared CPU/memory work admission and projection cache | [Processing module](Sources/LoffoProcessing/) |
| Pinned SwiftPM grammar dependencies and vendored C parser targets | [Package manifest](Package.swift) · [Vendored grammars](Sources/LoffoSyntax/Vendor/) |

The app constructs `LoffoSyntax.SyntaxPool` and injects it as `LoffoDomain.SyntaxProviding`. Each parser actor runs on its own serial Dispatch executor so synchronous Tree-sitter work does not block Swift's shared cooperative executor; the pool and shared admission jointly cap active parsers and their working memory. The engine receives immutable `TextSnapshot` values and returns `SyntaxHighlights` with UTF-16 ranges. Workspace features use that protocol, and the editor renders the resulting spans. Source highlighting for `.md` follows this path. Markdown preview separately uses `LoffoDocument.MarkdownPreviewParser` to produce document blocks through `MarkdownPreviewing`.

Workspace providers expose focused capabilities for root identity, file catalogs, history, comparison, document reads, user-selected data and media previews. `WorkspaceReading` composes those capabilities for the window workspace coordinator; leaf services such as the editor reader and theme importer depend only on their required capability. Production providers must implement the full behavior explicitly; test-only defaults live in `LoffoKitTests`.

`WorkspaceModel` remains the per-window composition point for root identity, selection, review readiness and reload decisions. File history, repository commit history, file-tree projections, Git Changes state and observation leases each have a focused session:

- `FileHistorySession` owns the selected file's cancellable, revision-scoped request and bounded cache interaction.
- `RepositoryHistorySession` owns commit paging and graph projection.
- `FileTreeSession` owns the current immutable tree snapshot, completeness and stable tree revision.
- `StagingSession` owns the read-only HEAD/index and index/worktree rows, selected comparison and its split projection in each window.
- `WorkspaceComparisonSession` owns the selected baseline revision, comparison freshness token, confirmed document generation, revision-validated baseline loading/caching, and cancellable ordinary-Diff worker. The worker retains its baseline lease until execution exits; invalidating the session cancels it.
- `WorkspaceOpenSession` owns one window's initial-open task and epoch-scoped changes observed during the first listing, including bounded structural restarts and content-change follow-up decisions.
- `RepositoryChangesSession` owns the immutable Changes snapshot, per-file review marks and their revision.
- `WorkingTreeCheckpointSession` owns one window's ephemeral, read-only working-tree checkpoint stack (up to 5 content-deduplicated rounds) and optional `Branch Base → Working Tree` merge-base scope, retaining dirty-file snapshots under ARC-backed `RetainedByteLedger` `.checkpoint` leases without writing to the repository or `.git`.
- `ReviewNotesSession` and `ReviewNotesStore` own the per-workspace AI review notes queue and resolution state (`Resolved` vs. open), persisting atomically inside Loffo's Application Support sandbox while keeping repositories 100% read-only.
- `ProjectSearchSession` owns bounded, cancellable full-project text/regex search backed by `WorkAdmission` and `RetainedByteLedger` `.searchIndex` trigram pruning.
- `WorkspaceObservationSession` owns the window's workspace, repository-file and selected-file leases, readiness, retry and cancellation.

`WorkspaceModel` mirrors session updates to preserve existing view observation, retains root identity validation, presentation orchestration and cross-session invalidation where workspace epochs are owned. `WorkspaceComparisonSession` receives focused reader and Diff capabilities and validates its per-request callback after asynchronous boundaries; it does not own workspace identity or publish UI state. Keep these boundaries when extracting other flows: a child session may own its work and canonical state, but it must receive explicit validation callbacks and must not copy root identity or become a generic service facade.

`WorkAdmission.acquire(bytes:)` returns a unique reference `WorkPermit`. Keep that permit for the exact lifetime of the admitted work or resident allocation, then call `release()` on it. Do not reconstruct release amounts at cleanup sites: permits bind release to the original reservation, explicit release is idempotent, and dropping the last permit reference also returns its reservation. Detached or queued work must retain the permit until its worker actually exits.

Decoded image and PDF thumbnails are shared across windows by the app-owned `ThumbnailDisplayStore`. Decoding uses the shared processing admission; resident raster bytes use a separate app-wide `WorkAdmission` capped at 128 MiB. A visible entry holds its estimated-byte lease until its last presentation releases it. Work that cannot fit waits in the bounded admission queue, and closing a waiting presentation cancels its request. Debug cache diagnostics expose admitted resident bytes and leases. This budget covers retained thumbnail rasters only; it is not a total-process or multi-window memory guarantee.

Start a language addition with its extension mapping and highlight queries. Pin the grammar in the [manifest](Package.swift) and update its [third-party notices](THIRD_PARTY_NOTICES.md). Add a small fixture or capture expectation to the [syntax tests](Tests/LoffoKitTests/SyntaxLanguageTests.swift) and cover embedded regions when the language has them.

Run `swift test --package-path Packages/LoffoKit` from the repository root. Run `scripts/check.sh` before submitting a change. It checks formatting, module boundaries, dependency notices and localization in addition to tests.
