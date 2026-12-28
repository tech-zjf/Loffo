import Foundation
import LoffoDomain

extension GitRunner {
    /// Avoid an extra process on the ordinary path. For a decomposed name the cwd
    /// prefix and file name need different normalization policies on macOS.
    func treeEntry(at root: URL, revision: String, path: String, fullName: Bool = false) async throws -> (
        CommandOutput, String
    ) {
        if !fullName, path.utf8.elementsEqual(path.precomposedStringWithCanonicalMapping.utf8) {
            return (try await run(["ls-tree", "-z", revision, "--", path], at: root, limit: 16 * 1024), path)
        }
        let fullPath = try await repositoryPath(at: root, path: path)
        let arguments = Self.rawPathArguments + ["ls-tree", "-z", "--full-tree", revision, "--", fullPath]
        return (try await run(arguments, at: root, limit: 16 * 1024), fullPath)
    }

    func comparisonBlob(_ object: String, at root: URL) async throws -> SnapshotText {
        let payload = try await rawBlobData(object, at: root, maximumBytes: TextLimits.bytes)
        let baseline = try TextLimits.decodeSnapshot(payload, indexed: false)
        try baseline.validateComparisonLineEndings()
        return baseline
    }

    func rawBlobData(_ object: String, at root: URL, maximumBytes: Int) async throws -> Data {
        guard [40, 64].contains(object.utf8.count),
            object.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Self.unavailableBlob }
        let limit = max(0, maximumBytes)
        let input = GitProcessInput(request: Data("info \(object)\n".utf8)) { header in
            _ = try Self.blobSize(header, object: object, maximumBytes: limit)
            return Data("contents \(object)\n".utf8)
        }
        let result = try await run(
            ["cat-file", "--batch-command"], at: root,
            limit: limit + 2 * GitProcessInput.headerLimit + 1, input: input)
        let bytes = result.data
        guard result.status == 0, let first = bytes.firstIndex(of: 10) else { throw Self.unavailableBlob }
        let header = bytes[..<first]
        let tail = bytes[bytes.index(after: first)...]
        guard let second = tail.firstIndex(of: 10), tail[..<second] == header else {
            throw Self.unavailableBlob
        }
        let count = try Self.blobSize(header, object: object, maximumBytes: limit)
        let payload = tail[tail.index(after: second)...]
        guard payload.count == count + 1, payload.last == 10 else { throw Self.unavailableBlob }
        return Data(payload.dropLast())
    }

    private static var unavailableBlob: WorkspaceFailure {
        .unavailable("The baseline object is not available locally.")
    }

    private static func blobSize(_ header: Data, object: String, maximumBytes: Int) throws -> Int {
        let prefix = Data("\(object) blob ".utf8)
        guard header.starts(with: prefix) else { throw unavailableBlob }
        let digits = header.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.allSatisfy({ (48...57).contains($0) }) else { throw unavailableBlob }
        guard let size = Int(String(decoding: digits, as: UTF8.self)), size <= maximumBytes else {
            throw WorkspaceFailure.tooLarge
        }
        return size
    }

    private static let comparisonAttributes = [
        "text", "eol", "filter", "working-tree-encoding", "ident", "diff",
    ]

    func validateAttributes(at root: URL, path: String, source: [String]) async throws {
        // stdin is NUL-delimited and preserves the exact bytes even on macOS.
        let attributes = try await run(
            ["check-attr", "-z", "--stdin"] + source + Self.comparisonAttributes, at: root,
            limit: 256 * 1024, input: GitProcessInput(request: Data((path + "\0").utf8)))
        try Self.requireComparableAttributes(attributes, path: path)
    }

    static func requireComparableAttributes(_ attributes: CommandOutput, path: String) throws {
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
            guard fields[index * 3].elementsEqual(path.utf8) else {
                throw WorkspaceFailure.unavailable("Git returned incomplete comparison attributes.")
            }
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
