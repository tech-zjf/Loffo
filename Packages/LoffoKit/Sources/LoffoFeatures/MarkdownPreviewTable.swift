import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct MarkdownTableView: View {
    let table: MarkdownTable

    private static let minimumColumnWidth: CGFloat = 116
    private static let scrollColumnWidth: CGFloat = 148

    var body: some View {
        let minimumWidth = Self.minimumColumnWidth * CGFloat(table.header.count)
        ViewThatFits(in: .horizontal) {
            content(columnWidth: nil)
                .frame(minWidth: minimumWidth, idealWidth: minimumWidth, maxWidth: .infinity)
            LoffoScrollView(axes: .horizontal) {
                content(columnWidth: Self.scrollColumnWidth)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func content(columnWidth: CGFloat?) -> some View {
        let outline = RoundedRectangle(cornerRadius: 8)
        return VStack(alignment: .leading, spacing: 0) {
            row(table.header, heading: true, columnWidth: columnWidth)
                .background(MarkdownPreviewPalette.tableHeader)
            ForEach(table.rows.indices, id: \.self) { index in
                Rectangle()
                    .fill(MarkdownPreviewPalette.rule)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                row(table.rows[index], heading: false, columnWidth: columnWidth)
                    .background(index.isMultiple(of: 2) ? Color.clear : MarkdownPreviewPalette.tableStripe)
            }
        }
        .clipShape(outline)
        .overlay { outline.strokeBorder(MarkdownPreviewPalette.rule).allowsHitTesting(false) }
    }

    private func row(_ cells: [[MarkdownInline]], heading: Bool, columnWidth: CGFloat?) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(cells.indices, id: \.self) { column in
                let alignment = cellAlignment(column)
                MarkdownInlineText(content: cells[column], typography: .table(heading: heading))
                    .multilineTextAlignment(alignment.text)
                    .frame(maxWidth: .infinity, alignment: alignment.frame)
                    .padding(.horizontal, 12)
                    .frame(
                        minWidth: columnWidth ?? Self.minimumColumnWidth,
                        maxWidth: columnWidth ?? .infinity
                    )
                    .accessibilityAddTraits(heading ? .isHeader : [])
            }
        }
        .padding(.vertical, 8)
    }

    private func cellAlignment(_ column: Int) -> (text: TextAlignment, frame: Alignment) {
        switch table.alignments.indices.contains(column) ? table.alignments[column] : .leading {
        case .leading: (.leading, .leading)
        case .center: (.center, .center)
        case .trailing: (.trailing, .trailing)
        }
    }
}
