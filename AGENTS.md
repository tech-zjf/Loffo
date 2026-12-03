# Loffo engineering conventions

Loffo is a native macOS code reader and change reviewer. Keep the main workflow local and read-only. The approved assets live under `designs/`; never replace originals with implementation screenshots.

Loffo's product priorities are exceptionally low resource use, responsiveness and visual quality. Treat all three as release requirements: measure memory, CPU and latency in realistic single- and multi-project workflows, validate visual and interaction quality in the real app, and fix the underlying design when a requirement is missed. Never claim a target is met without matching evidence.

## Product performance bar

- Make file switching, opening another window, scrolling and syntax refinement feel immediate. Keep input handling and visible-row drawing on the main actor bounded; do not block first paint on full-file parsing or off-screen work.
- Use the public [performance protocol](performance/README.md) for performance changes and release claims. Maintainer checkouts also include the full gate matrix in `docs/reviews/performance-acceptance.md`. Measure cold and warm paths, p50/p95/p99, single- and five-window use, memory, CPU and presented frames on the same documented fixture.
- A model callback, completed task, screenshot or microbenchmark is not evidence of a frame being presented. Record the capture method and environment; if the real app or required hardware cannot be measured, report the gate as unverified.
- Optimize the end-to-end interaction and remove the source of missed targets. Avoid one-off delays, polling, eager work and caches without explicit ownership and budgets.

## Before a change

- Start with the [implemented workflows](README.md), [module responsibilities](Packages/LoffoKit/README.md) and [measurement record](performance/README.md). In a maintainer checkout, also read `docs/core-contracts.md` and `docs/implementation-status.md` for the full contracts and open gates.
- Fix the underlying design or correctness issue, not just its visible symptom. This project is early-stage: refactor the affected ownership, data flow, state model or shared component when needed, and remove obsolete paths instead of layering one-off workarounds, silent fallbacks or permanent compatibility shims. Apply this rule throughout the project, including UI, infrastructure, performance, tests and tooling.
- For complex behavior, research relevant primary sources and implementations such as Zed or VS Code before choosing a design. Adapt their underlying ideas to Loffo's language, native platform and read-only contracts; do not copy filtering rules or behavior without verifying their assumptions and failure modes.
- Validate the root-cause fix across the complete affected flow, including errors, cancellation, lifecycle and multi-window behavior where relevant. Add meaningful regressions and real-app evidence for user-visible changes; record actual limits and unfinished acceptance without declaring a workaround complete.
- Keep changes within the current milestone. Do not add AI chat, accounts, terminal, Git mutations or a plugin framework implicitly.
- Fix a discovered correctness defect with a regression test. Do not claim G1–G4 passed from a build, a screenshot or unit tests.

## Modules

- `LoffoDomain`: immutable models, versioning, errors and capability protocols. Foundation only; no UI, C parser or concrete service dependencies.
- `LoffoProcessing`: shared bounded CPU/memory admission and subscriber-aware immutable projection caching; depends on Domain and owns no UI or platform services.
- `LoffoDocument` owns bounded document I/O, snapshot loading, text indexes and semantic Markdown parsing for preview.
- `LoffoSyntax` owns language registration, Tree-sitter workers and queries, embedded-language handling and vendored grammars. The app injects its `SyntaxProviding` implementation. Syntax results cross the boundary as Domain values with UTF-16 ranges. Tree-sitter types stay inside the implementation.
- `LoffoDiff`: deterministic comparison over immutable input. No filesystem, Git or UI imports.
- `LoffoInfrastructure`: filesystem, observation and Git adapters. All Git execution goes through `GitRunner` with argument arrays, limits and cleanup.
- `LoffoDesignSystem`: shared visual tokens and reusable presentation elements; no business services.
- `LoffoEditorUI`: AppKit/TextKit surface, selection, layout and viewport decoration. It receives presentations, not repository paths to read itself.
- `LoffoFeatures`: window-owned state and use cases, depending on domain protocols. No direct Process, FileHandle or parser APIs.
- `Apps/Loffo`: composition root, application lifecycle, configuration and app resources. Instantiate shared services here and inject dependencies.
- Prefer a concrete value type or helper before a new protocol. Add protocols only at real replaceable/test boundaries. No global service locator.

## Correctness and performance

- UI state belongs to MainActor. Blocking work uses a bounded operation queue. No blocking waits, Git scans, full-file decoding or syntax parsing in a View body.
- Separate window intent, content version and refinement version. Validate after every asynchronous boundary before publishing. Closing one subscriber must not cancel another window's shared resources.
- Keep one running refresh and one pending signal per window; budgets apply to caches, process output, parser and Diff work. State explicit limits instead of silently truncating a result.
- Preserve raw text and terminators. UTF-8 offsets and UTF-16 ranges are different coordinate systems. Never feed parser byte ranges directly to NSTextView.
- Avoid full attributed-text replacement on refresh. Maintain selection and a logical reading anchor; don't overwrite newer user scrolling with an older computed anchor.
- Model errors explicitly. A failed read is not an empty file; an unsupported comparison is not “no changes”. Never use `try?` to turn data loss into success. Best-effort teardown may use `try?` with narrow scope.
- No force unwraps, `try!` or blanket `@unchecked Sendable` without a documented invariant and test. Do not disable Swift concurrency checking to fix compiler errors.
- Share immutable data, not window selection/layout state. Introduce global byte admission and visibility-aware scheduling before claiming multi-window budgets.

## Scrolling and navigation

- Route every scrollable surface through `LoffoScrollView` or `LoffoScrollAppearance`; do not create one-off scrollbar styles or hide indicators to work around layout issues.
- Keep scrollers flush to the scrolling block's outer edge, with no border or outer padding. Use the shared narrow, rectangular, neutral-color thumb and transparent track. End the track on the straight part of a rounded panel so the thumb remains fully visible and draggable. Reserve only the minimum inner content area needed to prevent an overlay scroller from obscuring text.
- Keyboard selection must keep the selected row visible as it moves, including across both viewport edges. Preserve normal pointer scrolling and avoid jumping the selection to a fixed position when the row is already visible.
- When adding or restructuring a scrollable region, check its edge alignment, track, thumb, clipping and keyboard-follow behavior in the real app.
- Keep navigation chrome and the first content row in separate layout regions with a visible gap; verify window controls, brand mark, title and first row at the minimum supported window size.

## Readability and checks

- Swift 6 language mode; 4-space indentation and 110-column formatting in `.swift-format`.
- Prefer one primary responsibility per file. Split mixed algorithm, UI adapter and process lifecycle code. Name units and ownership explicitly; comments explain invariants and tradeoffs.
- Run `scripts/check.sh` for source changes; it checks formatting, module import boundaries and behavior tests. Run `scripts/build-app.sh release` before handing over an app.
- Validate visual changes with the real app. Debug `--smoke-screenshot` captures this application's view hierarchy; it is excluded from Release.
- Include the test environment, evidence and unresolved limitations with the change. In maintainer checkouts, also record them in `docs/implementation-status.md`. Keep architecture contracts and implementation status consistent.
- Do not commit generated builds, traces, dependency checkouts or the entire design library as runtime resources. Pin dependency versions and keep resolved files.
