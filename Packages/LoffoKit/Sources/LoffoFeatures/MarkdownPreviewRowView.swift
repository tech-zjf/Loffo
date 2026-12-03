import LoffoDomain
import SwiftUI

struct MarkdownPreviewRowView: View {
    let row: MarkdownPreviewRow
    let previous: MarkdownPreviewRow?
    let next: MarkdownPreviewRow?

    var body: some View {
        let firstQuote = row.nesting.firstIndex(of: .quote)
        let lastList = row.nesting.lastIndex(of: .list)
        let indent = min(17, 136 / CGFloat(max(1, row.nesting.count)))
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(row.nesting.indices, id: \.self) { index in
                if index == lastList {
                    marker
                } else {
                    Color.clear.frame(width: indent, height: 0).accessibilityHidden(true)
                }
            }
            block
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, firstQuote == nil ? 0 : 12)
                .padding(.top, firstQuote == nil ? 0 : quoteInset(beside: previous))
                .padding(.bottom, firstQuote == nil ? 0 : quoteInset(beside: next))
        }
        .background(alignment: .leading) {
            if let firstQuote {
                let widerMarker = (lastList ?? firstQuote) < firstQuote ? markerWidth - indent : 0
                MarkdownPreviewPalette.quoteFill.padding(.leading, CGFloat(firstQuote) * indent + widerMarker)
            }
        }
        .overlay(alignment: .leading) {
            if firstQuote != nil {
                HStack(spacing: 0) {
                    ForEach(row.nesting.indices, id: \.self) { index in
                        if row.nesting[index] == .quote {
                            Rectangle().fill(MarkdownPreviewPalette.quoteRail).frame(width: 2)
                                .frame(width: indent, alignment: .leading)
                        } else {
                            Color.clear.frame(width: index == lastList ? markerWidth : indent)
                        }
                    }
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .padding(.top, gap)
    }

    @ViewBuilder private var marker: some View {
        if let value = row.marker {
            switch value {
            case .bullet:
                Text("•").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MarkdownPreviewPalette.accent)
                    .frame(width: markerWidth, alignment: .leading)
            case .number(let number):
                Text(verbatim: "\(number).")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(MarkdownPreviewPalette.accent)
                    .fixedSize()
                    .padding(.trailing, 5)
                    .frame(width: markerWidth, alignment: .trailing)
            }
        } else {
            Color.clear.frame(width: markerWidth, height: 0).accessibilityHidden(true)
        }
    }

    private var markerWidth: CGFloat {
        if case .number(let number) = row.marker {
            return max(28, 12 + 7 * CGFloat(String(number).count))
        }
        return 28
    }

    private func quoteInset(beside adjacent: MarkdownPreviewRow?) -> CGFloat {
        adjacent?.nesting.contains(.quote) == true ? 5 : 9
    }

    @ViewBuilder private var block: some View {
        switch row.block {
        case .paragraph(let content):
            let quote = row.nesting.contains(.quote)
            let typography: MarkdownPreviewTypography =
                if quote { .quote } else if row.nesting.contains(.list) { .list } else { .body }
            MarkdownInlineText(
                content: content, typography: typography,
                ink: quote ? MarkdownPreviewPalette.muted : MarkdownPreviewPalette.ink)
        case .heading(let level, let content):
            MarkdownInlineText(
                content: content, typography: .heading(level: level),
                ink: level > 4 ? MarkdownPreviewPalette.muted : MarkdownPreviewPalette.ink
            )
            .accessibilityAddTraits(.isHeader)
        case .codeBlock(let language, let text):
            codeBlock(language: language, text: text)
        case .thematicBreak:
            Rectangle().fill(MarkdownPreviewPalette.rule).frame(height: 1)
                .accessibilityHidden(true)
        case .table(let table):
            MarkdownTableView(table: table)
        case .quote, .list:
            EmptyView()
        }
    }

    private func codeBlock(language: String?, text: String) -> some View {
        // The fence's terminal separator does not occupy a visible code line.
        let visibleText = text.last?.isNewline == true ? String(text.dropLast()) : text
        return VStack(alignment: .leading, spacing: 0) {
            if let language, !language.isEmpty {
                Text(verbatim: language)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(MarkdownPreviewPalette.muted)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MarkdownPreviewPalette.tableHeader)
                Rectangle().fill(MarkdownPreviewPalette.rule).frame(height: 1)
                    .accessibilityHidden(true)
            }
            Text(verbatim: visibleText)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(MarkdownPreviewPalette.codeInk)
                .lineSpacing(MarkdownPreviewSpacing.codeLine)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(MarkdownPreviewPalette.codeFill)
        .clipShape(.rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7).strokeBorder(MarkdownPreviewPalette.rule)
                .allowsHitTesting(false)
        }
    }

    private var gap: CGFloat {
        guard let previous else { return 0 }
        if row.nesting.contains(.quote), previous.nesting.contains(.quote) { return 0 }
        if case .heading = previous.block {
            if case .heading = row.block { return MarkdownPreviewSpacing.headingAfterHeading }
            return MarkdownPreviewSpacing.headingContent
        }
        if case .heading(let level, _) = row.block {
            if level <= 2 { return MarkdownPreviewSpacing.headingBefore }
            return MarkdownPreviewSpacing.compactHeadingBefore
        }
        if row.nesting.contains(.list), previous.nesting.contains(.list) {
            return row.marker == nil && row.nesting == previous.nesting
                ? MarkdownPreviewSpacing.listContinuation : MarkdownPreviewSpacing.listItem
        }
        switch (row.block, previous.block) {
        case (.codeBlock, _), (.table, _), (_, .codeBlock), (_, .table):
            return MarkdownPreviewSpacing.structuredBlock
        case (.thematicBreak, _), (_, .thematicBreak): return MarkdownPreviewSpacing.thematicBreak
        default: return MarkdownPreviewSpacing.paragraph
        }
    }
}
