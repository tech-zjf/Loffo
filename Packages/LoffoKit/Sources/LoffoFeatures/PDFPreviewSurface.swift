import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct PDFPreviewSurface: View {
    let preview: PDFPreview

    var body: some View {
        VStack(spacing: 0) {
            if preview.pageCount > preview.pages.count {
                Text(L10n.text("Showing the first 12 pages. Scroll to review them."))
                    .font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            } else {
                Text(L10n.text("PDF preview"))
                    .font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            LoffoScrollView {
                LazyVStack(spacing: 16) {
                    ForEach(preview.pages, id: \.pageNumber) { page in
                        if let image = NSImage(data: page.thumbnailData) {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(
                                    CGFloat(page.pixelWidth) / CGFloat(page.pixelHeight),
                                    contentMode: .fit
                                )
                                .frame(maxWidth: 960)
                                .background(.white)
                                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                                .accessibilityLabel(
                                    L10n.format("PDF page %@", String(page.pageNumber)))
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LoffoPalette.canvas)
    }
}
