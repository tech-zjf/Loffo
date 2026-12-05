import Foundation

/// Shared admission policy for working files and immutable Git blobs.
public enum TextLimits {
    public static let bytes = 2 * 1024 * 1024
    public static let lines = 30_000
    public static let lineUTF16 = 20_000

    public static func decode(_ data: Data) throws -> String {
        try decodeSnapshot(data, indexed: false).text
    }

    package static func decodeIndexed(
        _ data: Data, retaining lease: (any RetainedStorageLease)? = nil
    ) throws -> SnapshotText {
        try decodeSnapshot(data, indexed: true, retaining: lease)
    }

    package static func maximumIndexedBytes(forUTF8ByteCount byteCount: Int) -> Int {
        let maximumLineStarts = min(lines, max(1, byteCount + 1))
        return byteCount + maximumLineStarts * MemoryLayout<Int>.stride
    }

    package static func decodeSnapshot(
        _ data: Data, indexed: Bool, retaining lease: (any RetainedStorageLease)? = nil
    ) throws -> SnapshotText {
        let text = try decodeUTF8(data)
        var starts = indexed ? [0] : []
        let summary = try validateLines(in: CollectionOfOne(text), lineLimit: lines) {
            if indexed { starts.append($0) }
        }
        return SnapshotText(
            text, lineStarts: indexed ? starts : nil, containsCarriageReturn: summary.containsCarriageReturn,
            validatedLineCount: summary.count, validatedUTF16Length: summary.utf16Length,
            retainedStorageLease: lease)
    }

    private static func decodeUTF8(_ data: Data) throws -> String {
        guard data.count <= bytes else { throw WorkspaceFailure.tooLarge }
        guard !data.contains(0) else { throw WorkspaceFailure.binary }
        guard let text = String(data: data, encoding: .utf8) else { throw WorkspaceFailure.invalidEncoding }
        return text
    }

    public static func validatePresentation(_ text: String) throws {
        // Unified output may contain both entire inputs plus synthetic final terminators.
        guard text.utf8.count <= 2 * bytes + 2 else { throw WorkspaceFailure.tooLarge }
        try validateLines(in: CollectionOfOne(text), lineLimit: 2 * lines + 1) { _ in }
    }

    /// Validate the complete unified output without allocating a second full-size string.
    /// Each row is terminated exactly as it will be by UnifiedProjection.
    public static func validatePresentationRows<C: Collection>(_ rows: C) throws where C.Element == String {
        try Task.checkCancellation()
        let byteLimit = 2 * bytes + 2
        var total = 0
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 1_024) { try Task.checkCancellation() }
            let length = DiffDisplayLine(row).byteCount
            guard length <= byteLimit - total else { throw WorkspaceFailure.tooLarge }
            total += length
        }
        try validateLines(
            in: rows.lazy.map { DiffDisplayLine($0).text }, lineLimit: 2 * lines + 1
        ) { _ in }
    }

    @discardableResult private static func validateLines<S: Sequence>(
        in chunks: S, lineLimit: Int, onLineStart: (Int) -> Void
    ) throws -> (count: Int, containsCarriageReturn: Bool, utf16Length: Int) where S.Element == String {
        var hasCR = false
        var count = 1
        var width = 0
        var offset = 0
        try Task.checkCancellation()
        var nextCheck = 4_096
        for chunk in chunks {
            var units = chunk.utf16.makeIterator()
            var next = units.next()
            while let unit = next {
                if offset >= nextCheck {
                    try Task.checkCancellation()
                    nextCheck = offset + 4_096
                }
                next = units.next()
                offset += 1
                switch unit {
                case 0x0A...0x0D, 0x85, 0x2028, 0x2029:
                    if unit == 0x0D { hasCR = true }
                    if unit == 0x0D && next == 0x0A {
                        next = units.next()
                        offset += 1
                    }
                    width = 0
                    count += 1
                    guard count < lineLimit else {
                        throw WorkspaceFailure.unavailable(
                            DomainStrings.text("This document exceeds the supported line count."))
                    }
                    onLineStart(offset)
                default:
                    width += 1
                    guard width <= lineUTF16 else {
                        throw WorkspaceFailure.unavailable(
                            DomainStrings.text("A line exceeds the 20,000 UTF-16 unit limit."))
                    }
                }
            }
        }
        return (count, hasCR, offset)
    }
}
