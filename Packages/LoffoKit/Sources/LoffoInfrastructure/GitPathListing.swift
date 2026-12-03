import Foundation
import LoffoDomain

/// Git paths are byte strings. Only expose paths the reader can identify unambiguously.
enum GitPathListing {
    /// Split Git's NUL-delimited byte output without relying on `Data.split`, whose
    /// Sequence and Collection overloads are ambiguous with the current Swift toolchain.
    static func nulSeparatedRecords(in data: Data) -> [Data.SubSequence] {
        var records: [Data.SubSequence] = []
        var start = data.startIndex
        for index in data.indices where data[index] == 0 {
            if start < index { records.append(data[start..<index]) }
            start = data.index(after: index)
        }
        if start < data.endIndex { records.append(data[start..<data.endIndex]) }
        return records
    }

    struct IndexEntries {
        var unmerged = Data()
        var gitlinks: [String] = []
        var isLimited = false
    }

    /// `ls-files --format=%(objectmode) %(stage)%x09%(path) -z` avoids loading every object ID.
    static func indexEntries(_ data: Data) -> IndexEntries {
        var result = IndexEntries()
        for record in nulSeparatedRecords(in: data) {
            guard record.count > 9, record[record.startIndex + 8] == 9 else {
                result.isLimited = true
                continue
            }
            let mode = record.prefix(6)
            let stage = record[record.startIndex + 7]
            if stage != 48 {
                result.unmerged.append(contentsOf: record)
                result.unmerged.append(0)
            } else if mode.elementsEqual("160000".utf8) {
                let rawPath = record.dropFirst(9)
                guard let path = String(data: rawPath, encoding: .utf8),
                    path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                        !$0.isEmpty && $0 != "." && $0 != ".."
                    })
                else {
                    result.isLimited = true
                    continue
                }
                result.gitlinks.append(path)
            }
        }
        return result
    }

    private struct Paths {
        var files: [String: ProjectFile] = [:]
        var ambiguous: Set<String> = []
        var isLimited = false

        mutating func record(_ file: ProjectFile) {
            guard !ambiguous.contains(file.path) else { return }
            guard let existing = files[file.path] else {
                files[file.path] = file
                return
            }
            // Selection uses Swift String identity. A canonically equivalent spelling can name a
            // different Git blob, so neither entry can safely stand in for this pair.
            guard existing.path.utf8.elementsEqual(file.path.utf8) else {
                files.removeValue(forKey: file.path)
                ambiguous.insert(file.path)
                isLimited = true
                return
            }
            files[file.path] = ProjectFile(
                path: file.path,
                changeKind: existing.changeKind == .deleted && file.changeKind == .untracked
                    ? .indexDeleted : file.changeKind,
                hasModeChange: existing.hasModeChange || file.hasModeChange,
                hasUnsupportedGitType: existing.hasUnsupportedGitType || file.hasUnsupportedGitType)
        }

        func listing() -> FileListing {
            FileListing(
                files: files.keys.sorted().prefix(20_000).compactMap { files[$0] },
                isLimited: isLimited || files.count > 20_000, usesGitIgnore: true)
        }
    }

    static func decode(_ data: Data) -> FileListing {
        var paths = Paths()
        for record in nulSeparatedRecords(in: data) {
            if let path = String(data: record, encoding: .utf8) {
                paths.record(ProjectFile(path: path))
            } else {
                paths.isLimited = true
            }
        }
        return paths.listing()
    }

    /// Before the first commit, index entries that still exist in the working tree are additions.
    static func initial(cached: Data, missing: Data, untracked: Data, unmerged: Data) -> FileListing {
        let missingPaths = Set(nulSeparatedRecords(in: missing).map(Data.init))
        var tracked = Data()
        var invalid = false
        for record in nulSeparatedRecords(in: cached) {
            guard let tab = record.firstIndex(of: 9) else {
                invalid = true
                continue
            }
            let metadata = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard metadata.count == 3, metadata[0].count == 6 else {
                invalid = true
                continue
            }
            let path = record[record.index(after: tab)...]
            guard !missingPaths.contains(Data(path)) else { continue }
            tracked.append(contentsOf: ":000000 \(metadata[0]) 0 0 A\0".utf8)
            tracked.append(contentsOf: path)
            tracked.append(0)
        }
        let listing = changes(tracked: tracked, untracked: untracked, unmerged: unmerged)
        return FileListing(
            files: listing.files, isLimited: listing.isLimited || invalid, usesGitIgnore: true)
    }

    /// Decode `git diff --raw --no-renames -z` plus the NUL-delimited untracked listing.
    static func changes(tracked: Data, untracked: Data, unmerged: Data = Data()) -> FileListing {
        let untrackedRecords = nulSeparatedRecords(in: untracked)
        var paths = Paths()
        var index = 0
        let trackedRecords = nulSeparatedRecords(in: tracked)
        while index + 1 < trackedRecords.count {
            let metadata = String(decoding: trackedRecords[index], as: UTF8.self).split(separator: " ")
            let pathData = Data(trackedRecords[index + 1])
            guard metadata.count == 5, metadata[0].hasPrefix(":"),
                let path = String(data: pathData, encoding: .utf8)
            else {
                paths.isLimited = true
                index += 2
                continue
            }
            let kind: FileChangeKind
            switch metadata[4].first {
            case "A": kind = .added
            case "D": kind = .deleted
            default: kind = .modified
            }
            let oldMode = metadata[0].dropFirst()
            let hasUnsupportedType =
                ["120000", "160000"].contains(String(oldMode))
                || ["120000", "160000"].contains(String(metadata[1]))
            paths.record(
                ProjectFile(
                    path: path, changeKind: kind, hasModeChange: kind == .modified && oldMode != metadata[1],
                    hasUnsupportedGitType: hasUnsupportedType))
            index += 2
        }
        for record in untrackedRecords {
            guard let path = String(data: Data(record), encoding: .utf8) else {
                paths.isLimited = true
                continue
            }
            paths.record(ProjectFile(path: path, changeKind: .untracked))
        }
        let unmergedRecords = nulSeparatedRecords(in: unmerged)
        for record in unmergedRecords {
            guard let separator = record.firstIndex(of: 9),
                let path = String(data: Data(record[record.index(after: separator)...]), encoding: .utf8)
            else {
                paths.isLimited = true
                continue
            }
            paths.record(ProjectFile(path: path, changeKind: .conflicted))
        }
        if index != trackedRecords.count { paths.isLimited = true }
        return paths.listing()
    }
}
