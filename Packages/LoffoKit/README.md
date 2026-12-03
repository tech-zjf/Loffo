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

## Language support

| Change | Location |
| --- | --- |
| File extensions, grammar bindings and query selection | [Language registry](Sources/LoffoSyntax/Languages/SyntaxGrammar.swift) |
| Highlight captures and shared query fragments | [Syntax queries](Sources/LoffoSyntax/SyntaxQueries/) |
| Embedded script and style regions in Vue | [Vue syntax](Sources/LoffoSyntax/Languages/VueSyntax.swift) |
| Parser ownership, cancellation and UTF-16 projection | [Syntax engine](Sources/LoffoSyntax/Engine/) |
| Shared CPU/memory work admission and projection cache | [Processing module](Sources/LoffoProcessing/) |
| Pinned SwiftPM grammar dependencies and vendored C parser targets | [Package manifest](Package.swift) · [Vendored grammars](Sources/LoffoSyntax/Vendor/) |

The app constructs `LoffoSyntax.SyntaxPool` and injects it as `LoffoDomain.SyntaxProviding`. The engine receives immutable `TextSnapshot` values and returns `SyntaxHighlights` with UTF-16 ranges. Workspace features use that protocol, and the editor renders the resulting spans. Source highlighting for `.md` follows this path. Markdown preview separately uses `LoffoDocument.MarkdownPreviewParser` to produce document blocks through `MarkdownPreviewing`.

Workspace providers expose focused capabilities for root identity, file catalogs, history, comparison, document reads, user-selected data and media previews. `WorkspaceReading` composes those capabilities for the window workspace coordinator; leaf services such as the editor reader and theme importer depend only on their required capability. Production providers must implement the full behavior explicitly; test-only defaults live in `LoffoKitTests`.

Start a language addition with its extension mapping and highlight queries. Pin the grammar in the [manifest](Package.swift) and update its [third-party notices](THIRD_PARTY_NOTICES.md). Add a small fixture or capture expectation to the [syntax tests](Tests/LoffoKitTests/SyntaxLanguageTests.swift) and cover embedded regions when the language has them.

Run `swift test --package-path Packages/LoffoKit` from the repository root. Run `scripts/check.sh` before submitting a change. It checks formatting, module boundaries, dependency notices and localization in addition to tests.
