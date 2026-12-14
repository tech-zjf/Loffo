import AppKit
import LoffoDomain
import LoffoEditorUI
import SwiftUI

/// Wide tables share one viewport, so a horizontal scroll never needs a per-row observer.
/// SwiftUI delivers state changes only when a column crosses a viewport boundary.
struct MarkdownColumnViewport: ViewModifier {
    let layout: MarkdownColumnLayout?
    let minimumWidth: CGFloat
    @Binding var visible: Range<Int>

    func body(content: Content) -> some View {
        if let layout {
            content.frame(width: layout.width)
                .onGeometryChange(for: Range<Int>.self) { geometry in
                    layout.visible(in: geometry.bounds(of: .scrollView(axis: .horizontal)))
                } action: { range in
                    visible = range
                }
        } else {
            content.containerRelativeFrame(.horizontal) { width, _ in max(width, minimumWidth) }
        }
    }
}

/// Natural widths keep row heights stable when a different set of cells is mounted.
/// The worker measures at most maximumTableCells, with no NSTextViews or attachments.
struct MarkdownColumnLayout: Sendable {
    let widths: [CGFloat]
    let offsets: [CGFloat]
    var width: CGFloat { offsets.last ?? 0 }

    init(table: MarkdownTable, metrics: MarkdownWideTableFonts) throws {
        var widths = Array(repeating: CGFloat(116), count: table.header.count)
        for row in 0...table.rows.count {
            let cells = row == 0 ? table.header : table.rows[row - 1]
            for (column, cell) in cells.enumerated() where widths.indices.contains(column) {
                try Task.checkCancellation()
                let width = cell.reduce(CGFloat.zero) { $0 + metrics.width($1, heading: row == 0) }
                widths[column] = max(widths[column], ceil(width) + 30)
            }
        }
        var offsets: [CGFloat] = [0]
        for (column, width) in widths.enumerated() {
            offsets.append(offsets[column] + width)
        }
        self.widths = widths
        self.offsets = offsets
    }

    func visible(in viewport: CGRect?) -> Range<Int> {
        guard let viewport, viewport.width > 0 else {
            return 0..<min(widths.count, MarkdownTableView.inlineColumnLimit)
        }
        // One adjacent column on each side lets normal trackpad movement expose already
        // prepared cells. Large jumps find their new slice directly in logarithmic time.
        func upperBound(_ x: CGFloat) -> Int {
            var lower = 0
            var upper = offsets.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if offsets[middle] <= x {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower
        }
        return max(0, upperBound(viewport.minX) - 2)..<min(widths.count, upperBound(viewport.maxX) + 1)
    }
}

/// Resolve AppKit typography once. The worker receives immutable inline measurements.
struct MarkdownWideTableFonts: Sendable {
    private let fonts: [InlineTextWidth]
    private let code: [InlineTextWidth]

    @MainActor init() {
        var fonts: [InlineTextWidth] = []
        var code: [InlineTextWidth] = []
        for heading in [false, true] {
            let typography = MarkdownPreviewTypography.table(heading: heading)
            for index in 0..<4 {
                var styles: MarkdownInlineStyle = []
                if index & 1 != 0 { styles.insert(.strong) }
                if index & 2 != 0 { styles.insert(.emphasis) }
                fonts.append(InlineTextWidth(font: typography.runFont(styles: styles)))
                let font = typography.runFont(styles: styles.union(.code))
                code.append(InlineTextWidth(font: font, inlineCode: true))
            }
        }
        self.fonts = fonts
        self.code = code
    }

    func width(_ span: MarkdownInline, heading: Bool) -> CGFloat {
        let styles = span.styles
        let index =
            (heading ? 4 : 0) + (styles.contains(.strong) ? 1 : 0)
            + (styles.contains(.emphasis) || styles.contains(.imageAlternative) ? 2 : 0)
        return (styles.contains(.code) ? code[index] : fonts[index]).measure(span.text)
    }
}
