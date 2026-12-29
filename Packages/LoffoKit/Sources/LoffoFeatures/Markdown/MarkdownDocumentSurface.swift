import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct MarkdownDocumentSurface<Source: View>: View {
    let presentation: CodePresentation
    let parser: any MarkdownPreviewing
    @Binding var isPreviewing: Bool
    var syntax: (any SyntaxProviding)?
    let isWindowVisible: Bool
    let navigationID: UUID?
    var onOpenRelativeLink: ((String) -> Bool)? = nil
    @ViewBuilder let source: (EditorReadingSession) -> Source

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var session: EditorReadingSession
    @State private var splitRatio: CGFloat = 0.5
    @State private var dragStartWidth: CGFloat?

    init(
        presentation: CodePresentation, parser: any MarkdownPreviewing, isPreviewing: Binding<Bool>,
        syntax: (any SyntaxProviding)? = nil, isWindowVisible: Bool, navigationID: UUID?,
        tabBookmark: EditorReadingSession? = nil,
        onOpenRelativeLink: ((String) -> Bool)? = nil,
        @ViewBuilder source: @escaping (EditorReadingSession) -> Source
    ) {
        self.presentation = presentation
        self.parser = parser
        self._isPreviewing = isPreviewing
        self.syntax = syntax
        self.isWindowVisible = isWindowVisible
        self.navigationID = navigationID
        self.onOpenRelativeLink = onOpenRelativeLink
        self.source = source
        self._session = State(initialValue: EditorReadingSession(tabBookmark: tabBookmark))
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let split = isPreviewing && width >= 700
            let sourceWidth = split ? MarkdownSplitLayout.sourceWidth(total: width, ratio: splitRatio) : width
            HStack(spacing: 0) {
                if !isPreviewing || split {
                    source(session)
                        .frame(width: sourceWidth)
                        .transformEnvironment(\.loffoScrollTrackInsets) {
                            if split {
                                $0.top = 0
                                $0.bottom = 0
                                $0.trailing = 0
                            }
                        }
                }
                if isPreviewing {
                    if split {
                        PaneResizeHandle(
                            label: L10n.text("Resize Markdown preview"),
                            value: Double(sourceWidth / max(1, width - MarkdownSplitLayout.dividerWidth)),
                            onBegin: { dragStartWidth = sourceWidth },
                            onDrag: { delta in
                                let resolution = MarkdownSplitLayout.resolveDrag(
                                    startSourceWidth: dragStartWidth ?? sourceWidth,
                                    translation: delta, total: width)
                                if resolution.isCollapsed {
                                    dragStartWidth = nil
                                    withTransaction(
                                        PaneResize.visibilityTransaction(reduceMotion: reduceMotion)
                                    ) {
                                        isPreviewing = false
                                    }
                                } else {
                                    let available = width - MarkdownSplitLayout.dividerWidth
                                    splitRatio = (available - resolution.width) / available
                                }
                            },
                            onEnd: { dragStartWidth = nil },
                            onStep: { delta in
                                splitRatio = MarkdownSplitLayout.ratio(
                                    source: sourceWidth + delta, total: width)
                            },
                            onReset: {
                                splitRatio = 0.5
                                dragStartWidth = nil
                            }
                        ).frame(width: MarkdownSplitLayout.dividerWidth)
                            .accessibilityIdentifier("markdown-split-divider")
                    }
                    MarkdownPreviewPanel(
                        presentation: presentation, parser: parser, isWindowVisible: isWindowVisible,
                        syntax: syntax, onOpenRelativeLink: onOpenRelativeLink
                    )
                    .frame(width: split ? width - sourceWidth - MarkdownSplitLayout.dividerWidth : width)
                }
            }
            .onChange(of: navigationID) { _, destination in
                if destination != nil && !split { isPreviewing = false }
            }
        }
    }
}

/// The ratio belongs to one document surface/window. Clamping is a layout result, so narrowing a
/// window does not destroy the user's preferred ratio when that window becomes wide again.
enum MarkdownSplitLayout {
    static let dividerWidth: CGFloat = 7
    static let minimumSource: CGFloat = 240
    static let minimumPreview: CGFloat = 280

    static func sourceWidth(total: CGFloat, ratio: CGFloat) -> CGFloat {
        let available = max(0, total - dividerWidth)
        let minimum = min(minimumSource, available / 2)
        let maximum = max(minimum, available - minimumPreview)
        return min(maximum, max(minimum, available * ratio))
    }

    static func resolveDrag(startSourceWidth: CGFloat, translation: CGFloat, total: CGFloat)
        -> PaneResizeResolution
    {
        let available = max(0, total - dividerWidth)
        return PaneResize.resolve(
            startWidth: available - startSourceWidth, translation: -translation,
            minimumWidth: minimumPreview, maximumWidth: available - minimumSource)
    }

    static func ratio(source: CGFloat, total: CGFloat) -> CGFloat {
        let available = max(1, total - dividerWidth)
        return sourceWidth(total: total, ratio: source / available) / available
    }
}
