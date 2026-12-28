import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import SwiftUI

extension EnvironmentValues {
    private static let defaultTableAdmission = WorkAdmission()
    @Entry var markdownTableAdmission = EnvironmentValues.defaultTableAdmission
}

@MainActor private final class MarkdownTableMeasurement: ObservableObject {
    @Published private(set) var columns: MarkdownTableColumns
    @Published private(set) var wideLayout: MarkdownColumnLayout?
    @Published private(set) var error: String?
    private var finished = false

    init(_ table: MarkdownTable) { columns = MarkdownTableColumns(table: table) }

    func refine(_ table: MarkdownTable, admission: WorkAdmission) async {
        guard !finished else { return }
        let wide = table.header.count > MarkdownTableView.inlineColumnLimit
        guard wide || table.rows.count > MarkdownTableView.inlineRowLimit else { return }
        error = nil
        do {
            if wide {
                let metrics = MarkdownWideTableFonts()
                let layout = try await admission.run(bytes: MarkdownPreviewLimits.maximumSourceBytes) {
                    try MarkdownColumnLayout(table: table, metrics: metrics)
                }
                try Task.checkCancellation()
                finished = true
                wideLayout = layout
                return
            }
            let sampled = columns
            let fonts = MarkdownCodeWidths()
            let result = try await admission.run(bytes: MarkdownPreviewLimits.maximumSourceBytes) {
                try sampled.refined(for: table, fonts: fonts)
            }
            try Task.checkCancellation()
            finished = true
            if columns.minimum != result.minimum { columns = result }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct MarkdownTableView: View {
    let table: MarkdownTable

    @Environment(\.markdownTableAdmission) private var admission
    @StateObject private var measurement: MarkdownTableMeasurement
    @State private var visibleColumns = 0..<inlineColumnLimit

    init(table: MarkdownTable) {
        self.table = table
        _measurement = StateObject(wrappedValue: MarkdownTableMeasurement(table))
    }

    var body: some View {
        Group {
            if let error = measurement.error {
                Text(error).textSelection(.enabled).padding()
            } else if table.header.count > Self.inlineColumnLimit && measurement.wideLayout == nil {
                // Reserve the single-line row boxes while the worker shapes column widths.
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    .frame(
                        height: table.rows.count > Self.inlineRowLimit
                            ? 400 : 42 + 44 * CGFloat(table.rows.count))
            } else if table.rows.count > Self.inlineRowLimit {
                LoffoScrollView(axes: [.horizontal, .vertical]) {
                    LazyVStack(spacing: 0) {
                        ForEach(0...table.rows.count, id: \.self) { index in
                            row(index)
                        }
                    }
                    .modifier(columnViewport)
                }
                .frame(height: 400)
                .loffoScrollCornerClearance(9, edges: [.horizontal, .vertical])
                .accessibilityIdentifier("markdown-table-scroll")
            } else {
                LoffoScrollView(axes: .horizontal) {
                    VStack(spacing: 0) {
                        ForEach(0...table.rows.count, id: \.self) { index in
                            row(index)
                        }
                    }
                    .modifier(columnViewport)
                }
                .fixedSize(horizontal: false, vertical: true)
                .loffoScrollCornerClearance(9, edges: .horizontal)
            }
        }
        .task { await measurement.refine(table, admission: admission) }
        .clipShape(.rect(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(MarkdownPreviewPalette.tableBorder)
                .allowsHitTesting(false)
        }
    }

    // Keep ordinary tables inline. Long tables own a bounded viewport in the document.
    nonisolated static let inlineRowLimit = 16
    // Eight 116 pt columns already exceed the largest preview paper. Beyond that,
    // resolve a shared horizontal viewport for all rows, including short wide tables.
    nonisolated static let inlineColumnLimit = 8

    private var columnViewport: MarkdownColumnViewport {
        MarkdownColumnViewport(
            layout: measurement.wideLayout, minimumWidth: measurement.columns.minimumWidth,
            visible: $visibleColumns)
    }

    @ViewBuilder private func row(_ row: Int) -> some View {
        let cells = row == 0 ? table.header : table.rows[row - 1]
        if let layout = measurement.wideLayout {
            let range = visibleColumns.clamped(to: cells.indices)
            HStack(spacing: 0) {
                ForEach(range, id: \.self) { column in
                    cell(cells[column], row: row, column: column)
                        .frame(width: layout.widths[column])
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, layout.offsets[range.lowerBound])
            .frame(width: layout.width, alignment: .leading)
        } else {
            MarkdownTableRow(metrics: measurement.columns) {
                ForEach(cells.indices, id: \.self) { column in
                    cell(cells[column], row: row, column: column)
                }
            }
        }
    }

    private func cell(_ content: [MarkdownInline], row: Int, column: Int) -> some View {
        let alignment = cellAlignment(column)
        return MarkdownInlineText(
            content: content, typography: .table(heading: row == 0),
            alignment: alignment
        )
        .frame(
            maxWidth: .infinity,
            minHeight: measurement.wideLayout == nil ? nil : 20,
            alignment: frameAlignment(alignment)
        )
        .padding(.horizontal, 14).padding(.vertical, row == 0 ? 11 : 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(background(row))
        .overlay(alignment: .trailing) {
            if column + 1 < table.header.count {
                Rectangle().fill(MarkdownPreviewPalette.tableColumnRule).frame(width: 1)
            }
        }
        .overlay(alignment: .bottom) {
            if row < table.rows.count {
                Rectangle()
                    .fill(
                        row == 0
                            ? MarkdownPreviewPalette.tableBorder : MarkdownPreviewPalette.tableRowRule
                    )
                    .frame(height: 1)
            }
        }
        .accessibilityAddTraits(row == 0 ? .isHeader : [])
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
        return MarkdownPreviewPalette.tableCell
    }

    private func cellAlignment(_ column: Int) -> NSTextAlignment {
        switch table.alignments.indices.contains(column) ? table.alignments[column] : .leading {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
    }
}

/// Sample preferred prose widths. Headers and inline code still set the minimum for their entire column.
struct MarkdownTableColumns: Sendable {
    var preferred: [CGFloat]
    var minimum: [CGFloat]
    var minimumWidth: CGFloat { minimum.reduce(0, +) }

    @MainActor init(table: MarkdownTable) {
        guard table.header.count <= MarkdownTableView.inlineColumnLimit else {
            preferred = []
            minimum = []
            return
        }
        preferred = Array(repeating: 40, count: table.header.count)
        minimum = Array(repeating: 116, count: table.header.count)
        for (rowIndex, row) in ([table.header] + table.rows.prefix(MarkdownTableView.inlineRowLimit))
            .enumerated()
        {
            let typography = MarkdownPreviewTypography.table(heading: rowIndex == 0)
            for (column, content) in row.enumerated() where column < preferred.count {
                let full = ceil(typography.attributed(content).size().width) + 30
                preferred[column] = max(preferred[column], min(320, full))
                if rowIndex == 0 { minimum[column] = max(minimum[column], full) }
                for item in content {
                    if item.styles.contains(.code) {
                        minimum[column] = max(
                            minimum[column], ceil(typography.attributed([item]).size().width) + 30)
                    } else {
                        // Prevent unbroken identifiers (such as module names) from splitting mid-word,
                        // while capping long unbroken URLs so tables stay balanced.
                        for token in item.text.split(whereSeparator: \.isWhitespace) where token.count > 10 {
                            let tokenWidth =
                                ceil(
                                    typography.attributed([
                                        MarkdownInline(text: String(token), styles: item.styles)
                                    ]).size().width) + 30
                            minimum[column] = max(minimum[column], min(200, tokenWidth))
                        }
                    }
                }
            }
        }
    }

    func refined(for table: MarkdownTable, fonts: MarkdownCodeWidths) throws -> Self {
        var result = self
        var longest = Array(repeating: [UInt8: MarkdownInline](), count: minimum.count)
        for row in table.rows.dropFirst(MarkdownTableView.inlineRowLimit) {
            try Task.checkCancellation()
            for (column, cell) in row.enumerated() where minimum.indices.contains(column) {
                for code in cell where code.styles.contains(.code) {
                    let style = fonts.index(code.styles)
                    if code.text.utf8.allSatisfy({ (32...126).contains($0) }) {
                        if code.text.utf8.count > (longest[column][style]?.text.utf8.count ?? 0) {
                            longest[column][style] = code
                        }
                    } else {
                        result.minimum[column] = max(result.minimum[column], fonts.width(code))
                    }
                }
            }
        }
        for (column, styles) in longest.enumerated() {
            for code in styles.values {
                result.minimum[column] = max(result.minimum[column], fonts.width(code))
            }
        }
        return result
    }

    func widths(_ proposed: CGFloat?) -> [CGFloat] {
        guard !preferred.isEmpty else { return [] }
        let minimumWidth = self.minimumWidth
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

/// Cache the visible row's measurement across size and placement at the same width.
private struct MarkdownTableRow: Layout {
    let metrics: MarkdownTableColumns
    struct Cache {
        var widths: [CGFloat] = []
        var height: CGFloat = 0
    }
    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let widths = metrics.widths(proposal.width)
        if cache.widths != widths {
            cache.widths = widths
            cache.height =
                zip(subviews, widths).map { view, width in
                    view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                }.max() ?? 0
        }
        return CGSize(width: widths.reduce(0, +), height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache)
    {
        var x = bounds.minX
        for (view, width) in zip(subviews, metrics.widths(bounds.width)) {
            view.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }
}

// Resolve the four AppKit font variants once on the UI actor. Core Text can shape the
// offscreen spans on a bounded worker without creating views or text attachments.
struct MarkdownCodeWidths: Sendable {
    private let fonts: [InlineTextWidth]

    @MainActor init() {
        let typography = MarkdownPreviewTypography.table(heading: false)
        fonts = (0..<4).map { index in
            var styles: MarkdownInlineStyle = .code
            if index & 1 != 0 { styles.insert(.strong) }
            if index & 2 != 0 { styles.insert(.emphasis) }
            return InlineTextWidth(font: typography.runFont(styles: styles), inlineCode: true)
        }
    }

    func index(_ styles: MarkdownInlineStyle) -> UInt8 {
        (styles.contains(.strong) ? 1 : 0)
            + (styles.contains(.emphasis) || styles.contains(.imageAlternative) ? 2 : 0)
    }

    func width(_ inline: MarkdownInline) -> CGFloat {
        ceil(fonts[Int(index(inline.styles))].measure(inline.text)) + 30
    }
}
