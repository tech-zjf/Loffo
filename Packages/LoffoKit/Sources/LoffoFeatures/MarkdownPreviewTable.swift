import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct MarkdownTableView: View {
    let table: MarkdownTable

    var body: some View {
        let columns = MarkdownTableColumns(table: table)
        LoffoScrollView(axes: .horizontal) {
            content(columns: columns).containerRelativeFrame(.horizontal) { viewport, _ in
                max(viewport, columns.minimumWidth)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .loffoScrollCornerClearance(9, edges: .horizontal)
        .clipShape(.rect(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(MarkdownPreviewPalette.color(0xE5E6EB))
                .allowsHitTesting(false)
        }
    }

    private func content(columns: MarkdownTableColumns) -> some View {
        MarkdownTableGrid(metrics: columns) {
            let rows = [table.header] + table.rows
            ForEach(rows.indices, id: \.self) { row in
                ForEach(rows[row].indices, id: \.self) { column in
                    let alignment = cellAlignment(column)
                    MarkdownInlineText(
                        content: rows[row][column], typography: .table(heading: row == 0),
                        alignment: alignment
                    )
                    .frame(
                        maxWidth: .infinity,
                        alignment: frameAlignment(alignment)
                    )
                    .padding(.horizontal, 14).padding(.vertical, row == 0 ? 11 : 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(background(row))
                    .overlay(alignment: .trailing) {
                        if column + 1 < table.header.count {
                            Rectangle().fill(MarkdownPreviewPalette.color(0xF0F0F3)).frame(width: 1)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if row + 1 < rows.count {
                            Rectangle().fill(MarkdownPreviewPalette.color(row == 0 ? 0xE5E6EB : 0xEEEEF2))
                                .frame(height: 1)
                        }
                    }
                    .accessibilityAddTraits(row == 0 ? .isHeader : [])

                }
            }
        }
    }

    private func frameAlignment(_ alignment: NSTextAlignment) -> Alignment {
        switch alignment {
        case .right: .trailing
        case .center: .center
        default: .leading
        }
    }

    private func background(_ row: Int) -> Color {
        if row == 0 { return MarkdownPreviewPalette.tableHeader }
        if row.isMultiple(of: 2) { return MarkdownPreviewPalette.tableStripe }
        return .white
    }

    private func cellAlignment(_ column: Int) -> NSTextAlignment {
        switch table.alignments.indices.contains(column) ? table.alignments[column] : .leading {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
    }
}

/// Headers and code spans remain unbroken. Ordinary cell prose may wrap, while the entire
/// table scrolls once those per-column minima no longer fit the preview.
private struct MarkdownTableColumns {
    var preferred: [CGFloat]
    var minimum: [CGFloat]
    var minimumWidth: CGFloat { minimum.reduce(0, +) }

    @MainActor init(table: MarkdownTable) {
        preferred = Array(repeating: 40, count: table.header.count)
        minimum = Array(repeating: 116, count: table.header.count)
        for (rowIndex, row) in ([table.header] + table.rows).enumerated() {
            let typography = MarkdownPreviewTypography.table(heading: rowIndex == 0)
            for (column, content) in row.enumerated() where column < preferred.count {
                let full = ceil(typography.attributed(content).size().width) + 30
                preferred[column] = max(preferred[column], min(320, full))
                if rowIndex == 0 { minimum[column] = max(minimum[column], full) }
                for code in content where code.styles.contains(.code) {
                    minimum[column] = max(
                        minimum[column], ceil(typography.attributed([code]).size().width) + 30)
                }
            }
        }
    }

    func widths(_ proposed: CGFloat?) -> [CGFloat] {
        guard !preferred.isEmpty else { return [] }
        let available = max(minimumWidth, proposed ?? preferred.reduce(0, +))
        let total = preferred.reduce(0, +)
        let proportional = preferred.map { available * $0 / total }
        if zip(proportional, minimum).allSatisfy({ $0 >= $1 }) { return proportional }
        let flexible = zip(preferred, minimum).map { max(0, $0 - $1) }
        let flexibleTotal = flexible.reduce(0, +)
        return minimum.indices.map { index in
            let share = flexibleTotal > 0 ? flexible[index] / flexibleTotal : 1 / CGFloat(minimum.count)
            return minimum[index] + (available - minimumWidth) * share
        }
    }
}

/// Shared widths and row heights keep headers and wrapped cells in one scrolling grid.
private struct MarkdownTableGrid: Layout {
    let metrics: MarkdownTableColumns
    private var columns: Int { metrics.preferred.count }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = metrics.widths(proposal.width)
        guard !widths.isEmpty else { return .zero }
        var height: CGFloat = 0
        for start in stride(from: 0, to: subviews.count, by: columns) {
            height +=
                (start..<min(start + columns, subviews.count)).map {
                    subviews[$0].sizeThatFits(ProposedViewSize(width: widths[$0 % columns], height: nil))
                        .height
                }.max() ?? 0
        }
        return CGSize(width: widths.reduce(0, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = metrics.widths(bounds.width)
        guard !widths.isEmpty else { return }
        var y = bounds.minY
        for start in stride(from: 0, to: subviews.count, by: columns) {
            let indices = start..<min(start + columns, subviews.count)
            let height =
                indices.map {
                    subviews[$0].sizeThatFits(ProposedViewSize(width: widths[$0 % columns], height: nil))
                        .height
                }.max() ?? 0
            var x = bounds.minX
            for index in indices {
                let width = widths[index % columns]
                subviews[index].place(
                    at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: height))
                x += width
            }
            y += height
        }
    }
}
