import Foundation
import LoffoDomain

struct OutlineSymbol: Sendable, Identifiable, Equatable {
    let sourceRange: NSRange
    let line: Int
    let kind: String
    let name: String
    let displayText: String

    var id: Int { sourceRange.location }
}

/// Builds a small outline from an immutable presentation and shares it between workspace windows.
public actor OutlineProjectionCache {
    private static let maximumSymbols = 40
    private let cache: SharedProjectionCache<UUID, [OutlineSymbol]>

    public init(admission: WorkAdmission) {
        cache = SharedProjectionCache(
            admission: admission, maximumEntries: 32, maximumBytes: 1_024 * 1_024,
            byteCost: { symbols in
                symbols.reduce(0) {
                    $0 + $1.displayText.utf8.count + $1.kind.utf8.count + $1.name.utf8.count + 72
                }
            })
    }

    nonisolated func symbols(for presentation: CodePresentation) async throws -> [OutlineSymbol] {
        try await cache.value(
            for: presentation.id, memory: .bytes(max(64 * 1_024, presentation.estimatedCacheBytes))
        ) {
            try Self.extract(from: presentation.text)
        }
    }

    private static func extract(from text: String) throws -> [OutlineSymbol] {
        let expression = try NSRegularExpression(
            pattern:
                #"^\s*(?:(?:export|default|public|private|protected|internal|static|async|final|open|abstract|override|mutating|nonisolated|actor)\s+)*(function|class|interface|struct|enum|func)\s+(\w+)"#
        )
        let source = text as NSString
        var symbols: [OutlineSymbol] = []
        symbols.reserveCapacity(maximumSymbols)
        var cursor = 0
        var line = 0
        var isInsideBlockComment = false
        while cursor < source.length, symbols.count < maximumSymbols {
            if line.isMultiple(of: 256) { try Task.checkCancellation() }
            let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
            let lineText = source.substring(with: lineRange)
            let lineNSString = lineText as NSString
            let trimmed = lineText.trimmingCharacters(in: .whitespacesAndNewlines)
            let closesBlockComment = lineText.range(of: "*/") != nil
            let startsBlockComment = trimmed.hasPrefix("/*")
            if isInsideBlockComment {
                if closesBlockComment { isInsideBlockComment = false }
            } else if startsBlockComment {
                isInsideBlockComment = !closesBlockComment
            } else if !trimmed.hasPrefix("//") {
                let contentRange = NSRange(location: 0, length: lineNSString.length)
                if let match = expression.firstMatch(in: lineText, range: contentRange) {
                    let kind = lineNSString.substring(with: match.range(at: 1))
                    let name = lineNSString.substring(with: match.range(at: 2))
                    symbols.append(
                        OutlineSymbol(
                            sourceRange: NSRange(
                                location: cursor + match.range.location, length: match.range.length),
                            line: line, kind: kind, name: name, displayText: trimmed))
                }
            }
            cursor = NSMaxRange(lineRange)
            line += 1
        }
        try Task.checkCancellation()
        return symbols
    }

    public nonisolated func discardAll() async { await cache.discardAll() }
    var diagnosticCachedBytes: Int { get async { await cache.cachedBytes } }
    var diagnosticEntryCount: Int { get async { await cache.entryCount } }
    var diagnosticBuildCount: Int { get async { await cache.buildCount } }
    var diagnosticSubscriberCount: Int { get async { await cache.subscriberCount } }
}
