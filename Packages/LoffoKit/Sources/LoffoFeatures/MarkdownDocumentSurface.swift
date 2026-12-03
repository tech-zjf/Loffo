import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct MarkdownDocumentSurface<Source: View>: View {
    let presentation: CodePresentation
    let parser: any MarkdownPreviewing
    @Binding var isPreviewing: Bool
    let isWindowVisible: Bool
    let navigationID: UUID?
    @ViewBuilder let source: (EditorReadingSession) -> Source

    @State private var session = EditorReadingSession()

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let split = isPreviewing && width >= 700
            let sourceWidth = split ? (width - 1) / 2 : width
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
                        Rectangle().fill(LoffoPalette.border).frame(width: 1).accessibilityHidden(true)
                    }
                    MarkdownPreviewPanel(
                        presentation: presentation, parser: parser, isWindowVisible: isWindowVisible
                    )
                    .frame(width: split ? width - sourceWidth - 1 : width)
                }
            }
            .onChange(of: navigationID) { _, destination in
                if destination != nil && !split { isPreviewing = false }
            }
        }
    }
}
