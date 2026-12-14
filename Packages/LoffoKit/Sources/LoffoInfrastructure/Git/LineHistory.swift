import Foundation
import LoffoDomain

extension LocalWorkspace: LineHistoryReading {
    package func lineHistory(in root: URL, path: String, line: Int, content: SnapshotText)
        async throws -> FileCommit?
    {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        _ = try WorkspaceRelativePath.components(of: path)
        try content.validateComparisonLineEndings()
        guard content.text.utf8.count <= TextLimits.bytes else { throw WorkspaceFailure.tooLarge }
        guard (1...TextLimits.lines).contains(line) else { throw LineBlame.unavailable }
        let opened = try await openRoot(at: root)
        let generation = scanGeneration(for: opened.url.standardizedFileURL.path)
        try await validateLineContent(in: opened, path: path, content: content)
        let revision = try await Self.headRevision(git, in: opened.url)
        let request = try await io.run { try LineBlame(content: content, line: line) }
        let result: FileCommit?
        if revision.hasPrefix("unborn:") {
            result = nil
        } else {
            try await git.validateAttributes(at: opened.url, path: path, source: [])
            result = try await request.lookup(git: git, root: opened.url, path: path, revision: revision)
            try await git.validateAttributes(at: opened.url, path: path, source: [])
        }
        guard try await Self.headRevision(git, in: opened.url) == revision else {
            throw WorkspaceFailure.unavailable("HEAD changed during the scan. Reload to retry.")
        }
        try await validateLineContent(in: opened, path: path, content: content)
        try Task.checkCancellation()
        guard generation == scanGeneration(for: opened.url.standardizedFileURL.path) else {
            throw LineBlame.unavailable
        }
        return result
    }

    private func validateLineContent(in opened: OpenedWorkspaceRoot, path: String, content: SnapshotText)
        async throws
    {
        let current = try await documents.read(
            in: opened.url, path: path, allowMissing: false, expectedRootIdentity: opened.identity)
        if current.content.id == content.id { return }
        guard try await io.run({ current.text.utf8.elementsEqual(content.text.utf8) }) else {
            throw LineBlame.unavailable
        }
    }
}

private struct LineBlame: Sendable {
    static let unavailable = WorkspaceFailure.unavailable("File history is unavailable.")
    private static let invalid = WorkspaceFailure.unavailable("Git returned an invalid history record.")
    let line: Int
    let bytes: Data
    let expected: Data

    init(content: SnapshotText, line: Int) throws {
        // AppKit counts more line separators than Git. Never silently ask for another source line.
        guard
            !content.text.unicodeScalars.contains(where: {
                switch $0.value {
                case 0, 0x0b, 0x0c, 0x85, 0x2028, 0x2029: true
                default: false
                }
            })
        else { throw Self.unavailable }
        self.line = line
        bytes = Data(content.text.utf8)
        var remaining = bytes[...]
        for _ in 1..<line {
            guard let newline = remaining.firstIndex(of: 10) else { throw Self.unavailable }
            remaining = remaining[(newline + 1)...]
        }
        guard !remaining.isEmpty else { throw Self.unavailable }
        expected = remaining[..<(remaining.firstIndex(of: 10) ?? remaining.endIndex)]
    }

    func lookup(git: GitRunner, root: URL, path: String, revision: String) async throws -> FileCommit? {
        // Blame rejects new files before consuming stdin. Resolve absence separately from failures.
        let (tree, fullPath) = try await git.treeEntry(
            at: root, revision: revision, path: path, fullName: true)
        guard tree.status == 0 else { throw Self.unavailable }
        if tree.data.isEmpty { return nil }
        guard tree.data.last == 0, let tab = tree.data.firstIndex(of: 9),
            tree.data[(tab + 1)...].dropLast().elementsEqual(fullPath.utf8),
            tree.data.starts(with: "100644 blob ".utf8) || tree.data.starts(with: "100755 blob ".utf8)
        else { throw Self.unavailable }
        let context = try await git.changeContext(at: root, capturedCommit: revision)
        let boundary = try await git.metadataStamp(at: context.shallowFile)
        let output = try await git.blameLine(
            context: context, path: fullPath, line: line, bytes: bytes)
        guard output.status == 0 else { throw Self.unavailable }
        let result = try await commit(from: output.data, git: git, root: root, revision: revision)
        guard try await git.metadataStamp(at: context.shallowFile) == boundary else {
            throw WorkspaceFailure.unavailable("Repository history changed during the scan. Reload to retry.")
        }
        return result
    }

    private func commit(from data: Data, git: GitRunner, root: URL, revision: String) async throws
        -> FileCommit?
    {
        let rows = data.split(separator: 10, omittingEmptySubsequences: false)
        guard rows.count >= 4, rows.last?.isEmpty == true else { throw Self.invalid }
        let header = rows[0].split(separator: 32)
        let source = rows[rows.count - 2]
        guard header.count == 4, header[0].count == revision.utf8.count,
            header[0].allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            header[2].elementsEqual(String(line).utf8), header[3].elementsEqual("1".utf8),
            source.first == 9, source.dropFirst().elementsEqual(expected)
        else { throw Self.invalid }
        if header[0].allSatisfy({ $0 == 48 }) { return nil }
        let id = String(decoding: header[0], as: UTF8.self)
        let filename = rows[rows.count - 3]
        guard filename.starts(with: "filename ".utf8) else { throw Self.invalid }
        let originalPath = try Self.filename(filename.dropFirst("filename ".utf8.count))
        // Porcelain's 'previous' is a path-history hint, not the parent list of a merge.
        let log = try await git.run(
            ["log", "-1", "--no-show-signature", "--format=%H%x00%ct%x00%s%x00%an%x00%P%x00", id, "--"],
            at: root, limit: 64 * 1024)
        guard log.status == 0, let commit = try LocalWorkspace.parseLog(log.data, path: originalPath).first,
            commit.id == id
        else { throw Self.invalid }
        return commit
    }

    /// With quotePath off Git still C-quotes control bytes, backslashes and double quotes.
    private static func filename(_ raw: Data) throws -> String {
        var bytes = raw
        if raw.first == 34 {
            guard raw.count >= 2, raw.last == 34 else { throw invalid }
            bytes = Data()
            var tail = raw.dropFirst().dropLast()
            while let byte = tail.popFirst() {
                if byte != 92 {
                    bytes.append(byte)
                    continue
                }
                guard let escaped = tail.popFirst() else { throw invalid }
                switch escaped {
                case 34, 92: bytes.append(escaped)
                case 97: bytes.append(7)
                case 98: bytes.append(8)
                case 116: bytes.append(9)
                case 110: bytes.append(10)
                case 118: bytes.append(11)
                case 102: bytes.append(12)
                case 114: bytes.append(13)
                case 48...51:
                    guard let b = tail.popFirst(), let c = tail.popFirst(),
                        (48...55).contains(b), (48...55).contains(c)
                    else { throw invalid }
                    bytes.append((escaped - 48) * 64 + (b - 48) * 8 + (c - 48))
                default: throw invalid
                }
            }
        }
        guard let path = String(data: bytes, encoding: .utf8) else { throw invalid }
        _ = try WorkspaceRelativePath.components(of: path)
        return path
    }
}
