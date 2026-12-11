import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct MarkdownPreviewPanel: View {
    let presentation: CodePresentation
    let parser: any MarkdownPreviewing
    let isWindowVisible: Bool
    var syntax: (any SyntaxProviding)?

    private enum Result {
        case preview(MarkdownPreview)
        case limited
        case unavailable

        var isLimited: Bool {
            if case .limited = self { return true }
            return false
        }
    }

    @State private var rendered: (source: UUID, result: Result)?

    private var source: UUID { presentation.readingContentID ?? presentation.id }

    var body: some View {
        Group {
            if let rendered, rendered.source == source {
                switch rendered.result {
                case .preview(let preview):
                    GeometryReader { geometry in
                        let layout = MarkdownPreviewLayout(width: geometry.size.width)
                        LoffoScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(preview.rows.indices, id: \.self) { index in
                                    MarkdownPreviewRowView(
                                        row: preview.rows[index],
                                        previous: index > 0 ? preview.rows[index - 1] : nil,
                                        next: index + 1 < preview.rows.count ? preview.rows[index + 1] : nil,
                                        syntax: syntax, isWindowVisible: isWindowVisible)
                                }
                            }
                            .padding(.horizontal, layout.horizontal)
                            .padding(.top, layout.top)
                            .padding(.bottom, layout.bottom)
                            .frame(maxWidth: layout.maximumPaperWidth, alignment: .leading)
                            .frame(maxWidth: .infinity)
                        }
                        .textSelection(.enabled)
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
                    .id(source)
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
