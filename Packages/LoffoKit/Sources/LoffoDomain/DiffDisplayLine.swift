import Foundation

/// A logical Diff row keeps its source terminator for copying and uses one LF for layout.
struct DiffDisplayLine {
    let source: String
    let sourceLength: Int
    private let terminator: Character?

    init(_ source: String) {
        self.source = source
        sourceLength = source.utf16.count
        if let last = source.last, last.isNewline {
            terminator = last
        } else {
            terminator = nil
        }
    }

    var text: String {
        if terminator == "\n" { return source }
        if terminator != nil { return String(source.dropLast()) + "\n" }
        return source + "\n"
    }

    var byteCount: Int { source.utf8.count - (terminator?.utf8.count ?? 0) + 1 }
    var bodyLength: Int { sourceLength - (terminator?.utf16.count ?? 0) }
    var displayLength: Int { bodyLength + 1 }

    /// `range` intersects the source row. A CRLF pair maps to a single display unit.
    func projectSourceRange(_ range: NSRange) -> NSRange {
        let bodyEnd = bodyLength
        let start = min(range.location, bodyEnd)
        let end = NSMaxRange(range) > bodyEnd ? bodyEnd + 1 : NSMaxRange(range)
        return NSRange(location: start, length: end - start)
    }

    /// `range` intersects the display row. A synthesized terminator has no source units.
    func copyDisplayRange(_ range: NSRange) -> String {
        let length = sourceLength
        let bodyEnd = bodyLength
        let start = min(range.location, bodyEnd)
        let end = NSMaxRange(range) > bodyEnd ? length : NSMaxRange(range)
        if start == 0 && end == length { return source }
        if start == end { return "" }
        return (source as NSString).substring(with: NSRange(location: start, length: end - start))
    }
}
