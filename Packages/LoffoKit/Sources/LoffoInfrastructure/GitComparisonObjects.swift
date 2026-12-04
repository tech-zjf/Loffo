import Foundation
import LoffoDomain

extension GitRunner {
    func comparisonBlob(_ object: String, at root: URL) async throws -> SnapshotText {
        guard [40, 64].contains(object.utf8.count),
            object.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Self.unavailableBlob }
        let input = GitProcessInput(request: Data("info \(object)\n".utf8)) { header in
            _ = try Self.blobSize(header, object: object)
            return Data("contents \(object)\n".utf8)
        }
        let result = try await run(
            ["cat-file", "--batch-command"], at: root,
            limit: TextLimits.bytes + 2 * GitProcessInput.headerLimit + 1, input: input)
        let bytes = result.data
        guard result.status == 0, let first = bytes.firstIndex(of: 10) else { throw Self.unavailableBlob }
        let header = bytes[..<first]
        let tail = bytes[bytes.index(after: first)...]
        guard let second = tail.firstIndex(of: 10), tail[..<second] == header else {
            throw Self.unavailableBlob
        }
        let count = try Self.blobSize(header, object: object)
        let payload = tail[tail.index(after: second)...]
        guard payload.count == count + 1, payload.last == 10 else { throw Self.unavailableBlob }
        let baseline = try TextLimits.decodeSnapshot(Data(payload.dropLast()), indexed: false)
        try baseline.validateComparisonLineEndings()
        return baseline
    }

    private static var unavailableBlob: WorkspaceFailure {
        .unavailable("The baseline object is not available locally.")
    }

    private static func blobSize(_ header: Data, object: String) throws -> Int {
        let prefix = Data("\(object) blob ".utf8)
        guard header.starts(with: prefix) else { throw unavailableBlob }
        let digits = header.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.allSatisfy({ (48...57).contains($0) }) else { throw unavailableBlob }
        guard let size = Int(String(decoding: digits, as: UTF8.self)), size <= TextLimits.bytes else {
            throw WorkspaceFailure.tooLarge
        }
        return size
    }

    private static let comparisonAttributes = [
        "text", "eol", "filter", "working-tree-encoding", "ident", "diff",
    ]

    func validateAttributes(at root: URL, path: String, source: [String]) async throws {
        let attributes = try await run(Self.attributeQuery(path: path, source: source), at: root)
        try Self.requireComparableAttributes(attributes)
    }

    static func attributeQuery(path: String, source: [String]) -> [String] {
        ["check-attr", "-z"] + source + comparisonAttributes + ["--", path]
    }

    static func requireComparableAttributes(_ attributes: CommandOutput) throws {
        let names = comparisonAttributes
        guard attributes.status == 0 else {
            throw WorkspaceFailure.unavailable("This folder does not have an available Git baseline.")
        }
        // Each record is path NUL name NUL value NUL. An explicitly empty value is still a field.
        let fields = attributes.data.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count == names.count * 3 + 1, fields.last?.isEmpty == true else {
            throw WorkspaceFailure.unavailable("Git returned incomplete comparison attributes.")
        }
        var attrs: [String: String] = [:]
        for index in names.indices {
            let name = String(decoding: fields[index * 3 + 1], as: UTF8.self)
            attrs[name] = String(decoding: fields[index * 3 + 2], as: UTF8.self)
        }
        guard names.allSatisfy({ attrs[$0] != nil }) else {
            throw WorkspaceFailure.unavailable("Git returned incomplete comparison attributes.")
        }
        for key in ["filter", "working-tree-encoding", "ident"] {
            if let value = attrs[key], value != "unspecified", value != "unset" {
                throw WorkspaceFailure.unsupportedAttribute(key)
            }
        }
        if attrs["diff"] == "unset" { throw WorkspaceFailure.binary }
    }
}
