import Foundation
import LoffoDomain
import LoffoProcessing

/// Projects the system's CommonMark presentation intents into values without importing UI types.
public struct MarkdownPreviewParser: MarkdownPreviewing {
    private let admission: WorkAdmission

    public init(admission: WorkAdmission = WorkAdmission()) {
        self.admission = admission
    }

    public func parse(_ source: String) async throws -> MarkdownPreview {
        try Task.checkCancellation()
        let bytes = source.utf8.count
        guard bytes <= MarkdownPreviewLimits.maximumSourceBytes else {
            throw MarkdownPreviewError.sourceTooLarge
        }
        // Allow for Foundation's attributed runs and the temporary tree as well as source bytes.
        let workingBytes = 4 * 1_024 * 1_024 + 96 * bytes
        return try await admission.run(memory: .estimate(workingBytes)) {
            let attributed = try AttributedString(
                markdown: source,
                options: .init(
                    allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError),
                baseURL: nil)
            try Task.checkCancellation()
            var projection = Projection()
            return try projection.preview(from: attributed)
        }
    }
}

private struct Projection {
    private struct Node {
        let intent: PresentationIntent.IntentType?
        var inlines: [MarkdownInline] = []
        var children: [Node] = []
    }

    private var stack: [Node] = []
    private var roots: [Node] = []
    private var rows: [MarkdownPreviewRow] = []
    private var remainingItems = MarkdownPreviewLimits.maximumItems

    mutating func preview(from attributed: AttributedString) throws -> MarkdownPreview {
        for (index, run) in attributed.runs.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            let path = run.presentationIntent?.components ?? []
            guard path.count <= MarkdownPreviewLimits.maximumDepth else {
                throw MarkdownPreviewError.structureTooComplex
            }
            // Foundation lists the most specific intent first. Keep open only the rootward
            // prefix these runs share. Identical kinds on adjacent blocks have different IDs.
            let ordered = path.reversed()
            let shared = zip(stack, ordered).prefix { $0.intent?.identity == $1.identity }.count
            while stack.count > shared { closeNode() }
            try useItems(1 + path.count - shared)
            stack.append(contentsOf: ordered.dropFirst(shared).map { Node(intent: $0) })
            let inline = Self.inline(from: run, in: attributed)
            if stack.isEmpty {
                roots.append(Node(intent: nil, inlines: [inline]))
            } else {
                stack[stack.count - 1].inlines.append(inline)
            }
        }
        while !stack.isEmpty { closeNode() }
        let captured = roots
        roots.removeAll()
        let structure = try blocks(from: captured)
        try appendRows(from: structure, nesting: [])
        return MarkdownPreview(blocks: structure, rows: rows)
    }

    private mutating func closeNode() {
        let node = stack.removeLast()
        if stack.isEmpty {
            roots.append(node)
        } else {
            stack[stack.count - 1].children.append(node)
        }
    }

    private mutating func useItems(_ count: Int) throws {
        guard count <= remainingItems else { throw MarkdownPreviewError.structureTooComplex }
        remainingItems -= count
    }

    private mutating func blocks(from nodes: [Node]) throws -> [MarkdownBlock] {
        try nodes.map { try block(from: $0) }
    }

    private mutating func block(from node: Node) throws -> MarkdownBlock {
        try Task.checkCancellation()
        try Self.validateBlockSize(node.inlines)
        guard let kind = node.intent?.kind else { return .paragraph(node.inlines) }
        switch kind {
        case .paragraph:
            return .paragraph(node.inlines)
        case .header(let level):
            return .heading(level: level, content: node.inlines)
        case .codeBlock(let language):
            return .codeBlock(language: language, text: node.inlines.map(\.text).joined())
        case .blockQuote:
            return .quote(try blocks(from: node.children))
        case .orderedList, .unorderedList:
            let ordered = kind == .orderedList
            let items = try node.children.map { item -> MarkdownListItem in
                let ordinal: Int?
                if case .listItem(let number) = item.intent?.kind, ordered {
                    ordinal = number
                } else {
                    ordinal = nil
                }
                return try MarkdownListItem(ordinal: ordinal, blocks: blocks(from: item.children))
            }
            return .list(ordered: ordered, items: items)
        case .thematicBreak:
            return .thematicBreak
        case .table(let columns):
            return .table(try table(from: node, columns: columns))
        default:
            return .paragraph(node.inlines)
        }
    }

    private mutating func appendRows(
        from blocks: [MarkdownBlock], nesting: [MarkdownPreviewNesting],
        marker initialMarker: MarkdownListMarker? = nil
    ) throws {
        var marker = initialMarker
        for block in blocks {
            try Task.checkCancellation()
            switch block {
            case .quote(let children):
                let first = rows.count
                try appendRows(from: children, nesting: nesting + [.quote], marker: marker)
                if rows.count > first { marker = nil }
            case .list(let ordered, let items):
                // A nested list can occupy the whole outer item. Its first row needs its own marker.
                if let current = marker {
                    try appendRow(.paragraph([]), nesting: nesting, marker: current)
                    marker = nil
                }
                let nested = nesting + [.list]
                for (index, item) in items.enumerated() {
                    let itemMarker: MarkdownListMarker =
                        ordered ? .number(item.ordinal ?? index + 1) : .bullet
                    try appendRows(from: item.blocks, nesting: nested, marker: itemMarker)
                }
            default:
                try appendRow(block, nesting: nesting, marker: marker)
                marker = nil
            }
        }
        if let marker {
            try appendRow(.paragraph([]), nesting: nesting, marker: marker)
        }
    }

    private mutating func appendRow(
        _ block: MarkdownBlock, nesting: [MarkdownPreviewNesting], marker: MarkdownListMarker?
    ) throws {
        guard rows.count < MarkdownPreviewLimits.maximumRows else {
            throw MarkdownPreviewError.structureTooComplex
        }
        rows.append(MarkdownPreviewRow(block: block, nesting: nesting, marker: marker))
    }

    private static func validateBlockSize(_ inlines: [MarkdownInline]) throws {
        guard inlines.reduce(0, { $0 + $1.text.utf8.count }) <= MarkdownPreviewLimits.maximumBlockBytes else {
            throw MarkdownPreviewError.structureTooComplex
        }
    }

    private mutating func table(from node: Node, columns: [PresentationIntent.TableColumn]) throws
        -> MarkdownTable
    {
        let alignments: [MarkdownTableAlignment] = columns.map { column in
            switch column.alignment {
            case .center: .center
            case .right: .trailing
            case .left: .leading
            @unknown default: .leading
            }
        }
        let width = alignments.count
        guard width > 0, width <= MarkdownPreviewLimits.maximumTableCells else {
            throw MarkdownPreviewError.structureTooComplex
        }
        try useItems(width)
        var header = Array(repeating: [MarkdownInline](), count: width)
        var rows: [[[MarkdownInline]]] = []
        for row in node.children {
            try Task.checkCancellation()
            switch row.intent?.kind {
            case .tableHeaderRow:
                header = try Self.cells(from: row, width: width)
            case .tableRow:
                // Attribute runs omit empty cells; charge their explicit placeholders too.
                guard rows.count + 2 <= MarkdownPreviewLimits.maximumTableCells / width else {
                    throw MarkdownPreviewError.structureTooComplex
                }
                try useItems(width)
                rows.append(try Self.cells(from: row, width: width))
            default:
                continue
            }
        }
        return MarkdownTable(alignments: alignments, header: header, rows: rows)
    }

    private static func cells(from row: Node, width: Int) throws -> [[MarkdownInline]] {
        var cells = Array(repeating: [MarkdownInline](), count: width)
        for cell in row.children {
            if case .tableCell(let index) = cell.intent?.kind, cells.indices.contains(index) {
                try validateBlockSize(cell.inlines)
                cells[index] = cell.inlines
            }
        }
        return cells
    }

    private static func inline(from run: AttributedString.Runs.Run, in attributed: AttributedString)
        -> MarkdownInline
    {
        let text = String(attributed[run.range].characters)
        let intent = run.inlinePresentationIntent ?? []
        if intent.contains(.inlineHTML) || intent.contains(.blockHTML) { return MarkdownInline(text: text) }
        var styles: MarkdownInlineStyle = []
        if intent.contains(.emphasized) { styles.insert(.emphasis) }
        if intent.contains(.stronglyEmphasized) { styles.insert(.strong) }
        if intent.contains(.code) { styles.insert(.code) }
        if intent.contains(.strikethrough) { styles.insert(.strikethrough) }
        if run.link != nil { styles.insert(.link) }
        if run.imageURL != nil { styles.insert(.imageAlternative) }
        return MarkdownInline(text: text, styles: styles, destination: run.link.flatMap(Self.webDestination))
    }

    private static func webDestination(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        else { return nil }
        return url
    }
}
