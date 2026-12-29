import Foundation

public protocol MarkdownPreviewing: Sendable {
    func parse(_ source: String) async throws -> MarkdownPreview
}

public enum MarkdownPreviewLimits {
    public static let maximumSourceBytes = 512 * 1_024
    public static let maximumItems = 32_000
    public static let maximumDepth = 32
    public static let maximumRows = 8_000
    public static let maximumBlockBytes = 64 * 1_024
    public static let maximumTableCells = 2_048
}

public enum MarkdownPreviewError: Error, Sendable, Equatable {
    case sourceTooLarge
    case structureTooComplex
}

public struct MarkdownPreview: Sendable, Equatable {
    public let blocks: [MarkdownBlock]
    public let rows: [MarkdownPreviewRow]

    public init(blocks: [MarkdownBlock], rows: [MarkdownPreviewRow]) {
        self.blocks = blocks
        self.rows = rows
    }

    public static func supports(path: String) -> Bool {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd": true
        default: false
        }
    }
}

/// A display row so long lists and quotes can be laid out a row at a time by the view.
public struct MarkdownPreviewRow: Sendable, Equatable {
    public let block: MarkdownBlock
    public let nesting: [MarkdownPreviewNesting]
    public let marker: MarkdownListMarker?
    /// Parser-owned container identities distinguish adjacent lists, quotes and callouts.
    public let containerIDs: [Int]

    public init(
        block: MarkdownBlock, nesting: [MarkdownPreviewNesting] = [], marker: MarkdownListMarker? = nil,
        containerIDs: [Int] = []
    ) {
        self.block = block
        self.nesting = nesting
        self.marker = marker
        self.containerIDs = containerIDs
    }
}

public enum MarkdownPreviewNesting: Sendable, Equatable {
    case quote, list
    case callout(MarkdownCalloutKind)
}

public enum MarkdownListMarker: Sendable, Equatable {
    case bullet
    case number(Int)
    case task(checked: Bool)
}

public indirect enum MarkdownBlock: Sendable, Equatable {
    case paragraph([MarkdownInline])
    case heading(level: Int, content: [MarkdownInline])
    case codeBlock(language: String?, text: String)
    case quote([MarkdownBlock])
    case callout(MarkdownCalloutKind, [MarkdownBlock])
    case calloutTitle(MarkdownCalloutKind)
    case list(ordered: Bool, items: [MarkdownListItem])
    case thematicBreak
    case table(MarkdownTable)
}

public struct MarkdownListItem: Sendable, Equatable {
    public let ordinal: Int?
    public let blocks: [MarkdownBlock]
    public let taskChecked: Bool?

    public init(ordinal: Int?, blocks: [MarkdownBlock], taskChecked: Bool? = nil) {
        self.ordinal = ordinal
        self.blocks = blocks
        self.taskChecked = taskChecked
    }
}

public struct MarkdownTable: Sendable, Equatable {
    public let alignments: [MarkdownTableAlignment]
    public let header: [[MarkdownInline]]
    public let rows: [[[MarkdownInline]]]

    public init(
        alignments: [MarkdownTableAlignment], header: [[MarkdownInline]], rows: [[[MarkdownInline]]]
    ) {
        self.alignments = alignments
        self.header = header
        self.rows = rows
    }
}

public enum MarkdownTableAlignment: Sendable, Equatable {
    case leading, center, trailing
}

public struct MarkdownInlineStyle: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let emphasis = Self(rawValue: 1 << 0)
    public static let strong = Self(rawValue: 1 << 1)
    public static let code = Self(rawValue: 1 << 2)
    public static let strikethrough = Self(rawValue: 1 << 3)
    public static let link = Self(rawValue: 1 << 4)
    public static let imageAlternative = Self(rawValue: 1 << 5)
}

public struct MarkdownInline: Sendable, Equatable {
    public let text: String
    public let styles: MarkdownInlineStyle
    /// A web link can be opened explicitly by the presentation layer. Images carry only their label.
    public let destination: URL?
    /// An unschemed relative repository document target (e.g. `docs/guide.md#L12`), never a web or custom URL.
    public let relativeTarget: String?

    public init(
        text: String,
        styles: MarkdownInlineStyle = [],
        destination: URL? = nil,
        relativeTarget: String? = nil
    ) {
        self.text = text
        self.styles = styles
        self.destination = destination
        self.relativeTarget = relativeTarget
    }
}

public enum MarkdownCalloutKind: String, Sendable, Equatable {
    case note, tip, important, warning, caution
}
