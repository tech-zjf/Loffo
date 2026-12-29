import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import SwiftUI

struct MarkdownPreviewPanel: View {
    let presentation: CodePresentation
    let parser: any MarkdownPreviewing
    let isWindowVisible: Bool
    var syntax: (any SyntaxProviding)?
    var onOpenRelativeLink: ((String) -> Bool)? = nil

    private enum Result {
        case preview(MarkdownPreview)
        case limited
        case unavailable

        var isLimited: Bool {
            if case .limited = self { return true }
            return false
        }
    }

    @Environment(\.markdownTableAdmission) private var admission
    @State private var rendered: (source: UUID, result: Result)?
    // This bookmark is read only at publication. Crossing a row must not invalidate the preview.
    @MainActor private final class Bookmark {
        var revision: UUID?
        var row: Int?
        var destination: Int?
    }
    @State private var bookmark = Bookmark()

    private var source: UUID { presentation.readingContentID ?? presentation.id }

    var body: some View {
        Group {
            if let rendered {
                switch rendered.result {
                case .preview(let preview):
                    GeometryReader { geometry in
                        let layout = MarkdownPreviewLayout(width: geometry.size.width)
                        ScrollViewReader { proxy in
                            LoffoScrollView {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(preview.rows.indices, id: \.self) { index in
                                        MarkdownPreviewRowView(
                                            row: preview.rows[index],
                                            previous: index > 0 ? preview.rows[index - 1] : nil,
                                            next: index + 1 < preview.rows.count
                                                ? preview.rows[index + 1] : nil,
                                            syntax: syntax, isWindowVisible: isWindowVisible,
                                            documentRevision: rendered.source
                                        )
                                        .onGeometryChange(for: Bool.self) { row in
                                            guard let bounds = row.bounds(of: .scrollView(axis: .vertical))
                                            else {
                                                return false
                                            }
                                            return (index == 0 || bounds.minY >= 0)
                                                && bounds.minY < row.size.height
                                        } action: { atTop in
                                            if atTop && bookmark.revision == rendered.source {
                                                bookmark.row = index
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, layout.horizontal)
                                .padding(.top, layout.top)
                                .padding(.bottom, layout.bottom)
                                .frame(maxWidth: layout.maximumPaperWidth, alignment: .leading)
                                .frame(maxWidth: .infinity)
                            }
                            .onChange(of: rendered.source) { _, revision in
                                guard revision == bookmark.revision, let target = bookmark.destination else {
                                    return
                                }
                                bookmark.destination = nil
                                proxy.scrollTo(target, anchor: .top)
                            }
                            #if DEBUG
                                .onReceive(
                                    NotificationCenter.default.publisher(
                                        for: Notification.Name("app.loffo.debug-scroll-mermaid"))
                                ) { _ in
                                    if let index = preview.rows.firstIndex(where: { row in
                                        if case .codeBlock(let language, _) = row.block {
                                            return language?.lowercased() == "mermaid"
                                        }
                                        return false
                                    }) {
                                        proxy.scrollTo(max(0, index - 2), anchor: .top)
                                    }
                                }
                            #endif
                            .textSelection(.enabled)
                            .environment(
                                \.markdownOpenRelativeLink,
                                { ref in _ = onOpenRelativeLink?(ref) }
                            )
                            .environment(
                                \.openURL,
                                OpenURLAction { url in
                                    guard let scheme = url.scheme?.lowercased(),
                                        ["http", "https"].contains(scheme),
                                        let host = url.host, !host.isEmpty
                                    else { return .discarded }
                                    return .systemAction
                                }
                            )
                            .accessibilityIdentifier("markdown-preview-content")
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if rendered.source != source {
                            ProgressView().controlSize(.small).padding(8).allowsHitTesting(false)
                        }
                    }
                case .limited, .unavailable:
                    let title = L10n.text(
                        rendered.result.isLimited
                            ? "Markdown preview limit reached" : "Markdown preview unavailable")
                    ContentUnavailableView(
                        title, systemImage: "doc.text.magnifyingglass",
                        description: Text(L10n.text("The original Markdown source is still available.")))
                }
            } else if isWindowVisible {
                ProgressView(L10n.text("Preparing Markdown preview…"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarkdownPreviewPalette.paper)
        .task(id: isWindowVisible ? source : nil) {
            guard isWindowVisible, rendered?.source != source else { return }
            do {
                let preview = try await parser.parse(presentation.text)
                try Task.checkCancellation()
                if case .preview(let old) = rendered?.result {
                    let shift = try await admission.run(bytes: MarkdownPreviewLimits.maximumSourceBytes) {
                        try MarkdownPreviewShift(from: old.rows, to: preview.rows)
                    }
                    try Task.checkCancellation()
                    // The user can still scroll the previous revision during parsing. Apply
                    // the mapping to the latest viewport, never to an earlier captured offset.
                    let target = shift.destination(for: bookmark.row)
                    bookmark.destination = shift.changesLayout(above: bookmark.row) ? target : nil
                    bookmark.row = target
                } else {
                    bookmark.destination = nil
                    bookmark.row = nil
                }
                bookmark.revision = source
                rendered = (source, .preview(preview))
            } catch is CancellationError {
                return
            } catch is MarkdownPreviewError {
                guard !Task.isCancelled else { return }
                rendered = (source, .limited)
            } catch {
                guard !Task.isCancelled else { return }
                rendered = (source, .unavailable)
            }
        }
    }
}

/// Locate the unchanged edges of an edit in linear time, ignoring parser-local container IDs.
/// Rows inside a replacement keep their relative place, clamped to the surviving document.
struct MarkdownPreviewShift: Sendable {
    private let prefix: Int
    private let oldEnd: Int
    private let newEnd: Int
    private let count: Int

    init(from old: [MarkdownPreviewRow], to new: [MarkdownPreviewRow]) throws {
        func matches(_ left: MarkdownPreviewRow, _ right: MarkdownPreviewRow) throws -> Bool {
            try Task.checkCancellation()
            return left.block == right.block && left.nesting == right.nesting
        }
        var start = 0
        while start < min(old.count, new.count) {
            guard try matches(old[start], new[start]) else { break }
            start += 1
        }
        var before = old.count
        var after = new.count
        while before > start, after > start {
            guard try matches(old[before - 1], new[after - 1]) else { break }
            before -= 1
            after -= 1
        }
        prefix = start
        oldEnd = before
        newEnd = after
        count = new.count
    }

    func destination(for row: Int?) -> Int? {
        guard let row, count > 0 else { return nil }
        if row < prefix || row == 0 { return row }
        let target = row >= oldEnd ? row + newEnd - oldEnd : min(row, max(prefix, newEnd - 1))
        return min(count - 1, target)
    }

    func changesLayout(above row: Int?) -> Bool {
        guard let row else { return false }
        return row > 0 && row >= prefix
    }
}
