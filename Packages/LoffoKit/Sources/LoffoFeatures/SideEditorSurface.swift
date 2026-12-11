import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct SideEditorSurface: View {
    let model: WorkspaceModel
    let item: EditorTabs.Item
    let visible: Bool
    @State private var content: SideDocumentReader.Content?

    var body: some View {
        Group {
            switch content {
            case .text(let value):
                CodeEditor(
                    presentation: value, accessibilityName: item.id.path,
                    syntaxTheme: model.editorThemes.theme,
                    processingAdmission: model.processingAdmission,
                    editorContentIndexCache: model.editorContentIndexCache,
                    readingSession: item.bookmark)
            case .media(.image(let image)):
                ThumbnailSurface(
                    image.thumbnail, store: model.thumbnailDisplay, label: L10n.text("Image preview"))
            case .media(.pdf(let pdf)): PDFPreviewSurface(preview: pdf, store: model.thumbnailDisplay)
            case .media(.video(let video)): VideoPreviewSurface(playback: video, showsDiff: false)
            case .error(let error): Text(error).textSelection(.enabled).padding()
            case nil: ProgressView().controlSize(.small)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: visible) {
                guard visible, let reader = model.sideReader() else { return }
                defer { replace(nil) }
                await reader.read(item.id.path) { replace($0) }
            }
    }

    private func replace(_ next: SideDocumentReader.Content?) {
        if case .media(.video(let previous)) = content { previous.close() }
        content = next
    }
}
