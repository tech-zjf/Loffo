import LoffoDomain
import SwiftUI

struct MarkdownPreviewRowView: View {
    let row: MarkdownPreviewRow
    let previous: MarkdownPreviewRow?
    let next: MarkdownPreviewRow?
    var syntax: (any SyntaxProviding)?
    var isWindowVisible = true
    var documentRevision: UUID?

    var body: some View {
        let callout = row.nesting.compactMap { item -> MarkdownCalloutKind? in
            if case .callout(let kind) = item { return kind }
            return nil
        }.last
        let calloutIndex = row.nesting.lastIndex {
            if case .callout = $0 { return true }
            return false
        }
        let first = calloutIndex.map { !MarkdownRowContainers.shares(row, previous, at: $0) } ?? false
        let last = calloutIndex.map { !MarkdownRowContainers.shares(row, next, at: $0) } ?? false
        let quoteIndex = row.nesting.firstIndex(of: .quote)
        let quoteTop: CGFloat =
            quoteIndex.map { MarkdownRowContainers.shares(row, previous, at: $0) ? 0 : 2 } ?? 0
        let quoteBottom: CGFloat =
            quoteIndex.map { MarkdownRowContainers.shares(row, next, at: $0) ? 0 : 2 } ?? 0
        let gap = MarkdownBlockSpacing.gap(before: row, after: previous)
        let sharedContainer = MarkdownRowContainers.shares(row, previous, at: 0)
        let calloutTop: CGFloat = {
            guard callout != nil else { return 0 }
            return first ? 15 : 5
        }()
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(row.nesting.indices, id: \.self) { index in
                let nesting = row.nesting[index]
                if nesting == .list && index == row.nesting.lastIndex(of: .list) {
                    marker
                } else {
                    Color.clear.frame(width: indent(at: index), height: 0).accessibilityHidden(true)
                }
            }
            block
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, callout == nil ? 0 : 17)
        }
        .padding(.top, calloutTop + quoteTop + (sharedContainer ? gap : 0))
        .padding(.bottom, quoteBottom + (callout != nil && last ? 15 : 0))
        .background {
            if let callout {
                UnevenRoundedRectangle(
                    bottomTrailingRadius: last ? 8 : 0, topTrailingRadius: first ? 8 : 0
                ).fill(MarkdownCalloutStyle(callout).fill)
                    .overlay {
                        MarkdownCalloutBorder(first: first, last: last)
                            .stroke(MarkdownCalloutStyle(callout).border, lineWidth: 1)
                    }
                    .padding(.leading, prefixIndent(before: calloutIndex ?? 0))
            }
        }
        .overlay(alignment: .leading) {
            HStack(spacing: 0) {
                ForEach(row.nesting.indices, id: \.self) { index in
                    switch row.nesting[index] {
                    case .quote:
                        Rectangle().fill(MarkdownPreviewPalette.quoteRail).frame(width: 3)
                            .frame(width: 22, alignment: .leading)
                    case .callout(let kind):
                        Rectangle().fill(MarkdownCalloutStyle(kind).tone).frame(width: 3)
                            .frame(width: 22, alignment: .leading)
                    case .list:
                        Color.clear.frame(width: indent(at: index))
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .padding(.top, sharedContainer ? 0 : gap)
    }

    private func indent(at index: Int) -> CGFloat {
        guard row.nesting[index] == .list else { return 22 }
        return row.nesting[..<index].contains(.list) ? 27 : 29
    }

    private func prefixIndent(before index: Int) -> CGFloat {
        row.nesting.indices.prefix(index).reduce(0) { $0 + indent(at: $1) }
    }

    private func bullet(depth: Int) -> String {
        switch depth {
        case 1: "•"
        case 2: "◦"
        default: "▪"
        }
    }

    @ViewBuilder private var marker: some View {
        Group {
            switch row.marker {
            case .bullet:
                let depth = row.nesting.filter { $0 == .list }.count
                Text(verbatim: bullet(depth: depth))
                    .font(.system(size: 12.75))
                    .foregroundStyle(MarkdownPreviewPalette.adaptiveColor(0x9497A0, dark: 0x7A808E))
            case .number(let number):
                Text(verbatim: "\(number).")
                    .font(.system(size: 12.3, design: .monospaced))
                    .foregroundStyle(MarkdownPreviewPalette.adaptiveColor(0x747985, dark: 0x9097A6))
            case .task(let checked):
                RoundedRectangle(cornerRadius: 4)
                    .fill(
                        checked
                            ? MarkdownPreviewPalette.adaptiveColor(0x6C737D, dark: 0x7D8594)
                            : MarkdownPreviewPalette.paper
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(
                                MarkdownPreviewPalette.adaptiveColor(
                                    checked ? 0x6C737D : 0xC9CBD2,
                                    dark: checked ? 0x7D8594 : 0x4A505E))
                        if checked {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }.frame(width: 15, height: 15)
                    .accessibilityLabel(L10n.text(checked ? "Completed task" : "Incomplete task"))
                    .alignmentGuide(.firstTextBaseline) { _ in 12 }
            case nil:
                Color.clear.frame(height: 0)
            }
        }.frame(width: indent(at: row.nesting.lastIndex(of: .list) ?? 0), alignment: .leading)
    }

    @ViewBuilder private var block: some View {
        switch row.block {
        case .paragraph(let content):
            MarkdownInlineText(content: content, typography: paragraphStyle)
        case .heading(let level, let content):
            VStack(alignment: .leading, spacing: 11) {
                MarkdownInlineText(content: content, typography: .heading(level: level))
                    .accessibilityAddTraits(.isHeader)
                if level == 2 {
                    Rectangle().fill(MarkdownPreviewPalette.rule).frame(height: 1).accessibilityHidden(true)
                }
            }
        case .codeBlock(let language, let text):
            MarkdownCodeBlock(
                language: language, text: text, syntax: syntax, isWindowVisible: isWindowVisible)
        case .thematicBreak:
            Rectangle().fill(MarkdownPreviewPalette.rule).frame(height: 1).accessibilityHidden(true)
        case .table(let table):
            MarkdownTableView(table: table)
                .id(documentRevision)
        case .calloutTitle(let kind):
            let style = MarkdownCalloutStyle(kind)
            Label(L10n.text(style.title), systemImage: style.symbol)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(style.tone)
                .frame(height: 22, alignment: .leading)
        case .quote, .list, .callout:
            EmptyView()
        }
    }

    private var paragraphStyle: MarkdownPreviewTypography {
        if row.nesting.contains(where: {
            if case .callout = $0 { return true }
            return false
        }) {
            return .callout
        }
        if row.nesting.contains(.quote) { return .quote }
        if case .task(checked: true) = row.marker {
            return .init(size: 15, lineHeight: 27, color: 0x7D8089, darkColor: 0x858B98)
        }
        return .body
    }
}

struct MarkdownCalloutStyle {
    let title: String
    let symbol: String
    let tone: Color
    let fill: Color
    let border: Color
    init(_ kind: MarkdownCalloutKind) {
        let ink: (UInt32, UInt32)
        let background: (UInt32, UInt32)
        let borderHex: (UInt32, UInt32)
        switch kind {
        case .note:
            (title, symbol, ink, background, borderHex) =
                ("Note", "info.circle", (0x526E99, 0x82AEE8), (0xF5F8FC, 0x18212E), (0xE7EDF5, 0x26354A))
        case .tip:
            (title, symbol, ink, background, borderHex) =
                ("Tip", "checkmark", (0x527D66, 0x75C89B), (0xF5FAF6, 0x17261E), (0xE4EEE7, 0x243D30))
        case .important:
            (title, symbol, ink, background, borderHex) =
                ("Important", "diamond", (0x8063A6, 0xBA98EB), (0xF9F6FC, 0x211B2B), (0xECE6F4, 0x352A47))
        case .warning:
            (title, symbol, ink, background, borderHex) =
                (
                    "Warning", "exclamationmark.triangle", (0x9B7130, 0xE5B567), (0xFDFAF4, 0x282115),
                    (0xF0E9D9, 0x423520)
                )
        case .caution:
            (title, symbol, ink, background, borderHex) =
                (
                    "Caution", "exclamationmark", (0xAE5459, 0xF08389), (0xFDF6F6, 0x2A191B),
                    (0xF1E2E3, 0x47282B)
                )
        }
        tone = MarkdownPreviewPalette.adaptiveColor(ink.0, dark: ink.1)
        fill = MarkdownPreviewPalette.adaptiveColor(background.0, dark: background.1)
        border = MarkdownPreviewPalette.adaptiveColor(borderHex.0, dark: borderHex.1)
    }
}

private struct MarkdownCalloutBorder: Shape {
    let first: Bool
    let last: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let right = rect.maxX - 0.5
        if first {
            path.move(to: CGPoint(x: rect.minX + 3, y: 0.5))
            path.addLine(to: CGPoint(x: right - 8, y: 0.5))
            path.addQuadCurve(to: CGPoint(x: right, y: 8.5), control: CGPoint(x: right, y: 0.5))
        } else {
            path.move(to: CGPoint(x: right, y: rect.minY))
        }
        path.addLine(to: CGPoint(x: right, y: rect.maxY - (last ? 8.5 : 0)))
        if last {
            path.addQuadCurve(
                to: CGPoint(x: right - 8, y: rect.maxY - 0.5), control: CGPoint(x: right, y: rect.maxY - 0.5))
            path.addLine(to: CGPoint(x: rect.minX + 3, y: rect.maxY - 0.5))
        }
        return path
    }
}

enum MarkdownRowContainers {
    static func shares(_ row: MarkdownPreviewRow, _ other: MarkdownPreviewRow?, at index: Int) -> Bool {
        guard let other, row.containerIDs.indices.contains(index), other.containerIDs.indices.contains(index)
        else { return false }
        return row.containerIDs[index] == other.containerIDs[index]
    }
}

/// Adjacent CSS block margins collapse to the larger value. Keeping this separate from drawing
/// avoids adding both margins or losing heading hierarchy when a document mixes block types.
enum MarkdownBlockSpacing {
    static func gap(before row: MarkdownPreviewRow, after previous: MarkdownPreviewRow?) -> CGFloat {
        guard let previous else { return 0 }
        if row.nesting == previous.nesting, row.containerIDs == previous.containerIDs,
            row.nesting.contains(where: {
                if case .callout = $0 { return true }
                return false
            })
        {
            return 0
        }
        if row.nesting.contains(.list), previous.nesting.contains(.list),
            MarkdownRowContainers.shares(row, previous, at: 0)
        {
            if row.nesting == previous.nesting { return row.marker == nil ? 9 : 6 }
            return row.nesting.count < previous.nesting.count ? 10 : 8
        }
        if row.nesting.contains(.quote), previous.nesting.contains(.quote) { return 17 }
        if case .heading = previous.block { return bottom(previous) }
        return max(top(row), bottom(previous))
    }

    private static func top(_ row: MarkdownPreviewRow) -> CGFloat {
        switch row.block {
        case .heading(let level, _):
            switch level {
            case 1: 0
            case 2: 39
            case 3: 29
            case 4: 25
            case 5: 23
            default: 22
            }
        case .codeBlock: 20
        case .table: 21
        case .thematicBreak: 33
        case .calloutTitle: 20
        default: row.nesting.contains(.quote) ? 22 : 0
        }
    }

    private static func bottom(_ row: MarkdownPreviewRow) -> CGFloat {
        switch row.block {
        case .heading(let level, _):
            switch level {
            case 1: 19
            case 2: 16
            case 3: 11
            case 4, 5: 9
            default: 8
            }
        case .codeBlock, .table: 23
        case .thematicBreak: 33
        default: row.nesting.isEmpty ? 17 : 20
        }
    }
}
