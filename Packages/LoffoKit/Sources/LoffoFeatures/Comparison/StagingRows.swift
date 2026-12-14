import Foundation
import LoffoDomain

enum StagingGroup: String, CaseIterable, Sendable {
    case staged = "Staged"
    case unstaged = "Unstaged"
    case untracked = "Untracked"
    case conflicts = "Conflicts"

    var scope: StagingScope { self == .staged ? .staged : .unstaged }
}

struct StagingRow: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let group: StagingGroup
        let path: Data
    }

    let id: ID
    let path: String
    let kind: FileChangeKind
    let record: StagingRecord
    var accessibilityName: String { "\(L10n.text(id.group.rawValue)), \(path)" }
}

struct StagingFileRow: Identifiable, Sendable {
    let id: Data
    let path: String
    let kind: FileChangeKind
    let rowsByGroup: [StagingGroup: StagingRow.ID]

    var statusLabel: String {
        if rowsByGroup[.conflicts] != nil { return "" }
        if rowsByGroup[.untracked] != nil { return rowsByGroup[.staged] == nil ? "" : "S+U" }
        return switch (rowsByGroup[.staged] != nil, rowsByGroup[.unstaged] != nil) {
        case (true, true): "S+U"
        case (true, false): "S"
        case (false, true): "U"
        case (false, false): ""
        }
    }

    var statusDescription: String {
        if rowsByGroup[.conflicts] != nil { return L10n.text("Conflicts") }
        let states = [
            rowsByGroup[.staged] == nil ? nil : L10n.text("Staged"),
            rowsByGroup[.unstaged] == nil ? nil : L10n.text("Unstaged"),
            rowsByGroup[.untracked] == nil ? nil : L10n.text("Untracked"),
        ].compactMap { $0 }
        return states.joined(separator: ", ")
    }

    var accessibilityName: String { "\(statusDescription), \(path)" }
}

struct StagingRows: Sendable {
    var sections: [StagingGroup: [StagingRow]] = [:]
    var ordered: [StagingRow.ID] = []
    var positions: [StagingRow.ID: Int] = [:]
    var byID: [StagingRow.ID: StagingRow] = [:]
    var files: [StagingFileRow] = []
    var filePositions: [Data: Int] = [:]
    var filtered = false
    var searchableFiles = FileListing(files: [], isLimited: false, usesGitIgnore: true)
    private var prefix = Data()

    func preferredRow(path: Data, group: StagingGroup?) -> StagingRow.ID? {
        if let group, let row = byID[.init(group: group, path: path)] { return row.id }
        // Untracked files and conflicts are also on the working-tree side of the index.
        var fallback: StagingRow.ID?
        for candidate in StagingGroup.allCases {
            guard let row = byID[.init(group: candidate, path: path)] else { continue }
            if candidate.scope == group?.scope { return row.id }
            if fallback == nil { fallback = row.id }
        }
        // A deliberate open of a path with just one version can select that version.
        return fallback
    }

    /// Preserve the path across section moves. If it vanished, open the next file in that
    /// section, or its last remaining predecessor. Raw Git bytes also distinguish equivalent Unicode.
    func selection(
        afterReplacing previous: StagingRow.ID?, preferredGroup: StagingGroup? = nil
    ) -> StagingRow.ID? {
        guard let previous else {
            return preferredGroup.flatMap { sections[$0]?.first?.id } ?? ordered.first
        }
        if let preferredGroup, let section = sections[preferredGroup], !section.isEmpty {
            if let samePath = byID[.init(group: preferredGroup, path: previous.path)] {
                return samePath.id
            }
            return nearest(in: section, to: previous.path)
        }
        if let samePath = preferredRow(path: previous.path, group: previous.group) { return samePath }
        if let section = sections[previous.group], !section.isEmpty {
            return nearest(in: section, to: previous.path)
        }
        let groups = StagingGroup.allCases
        if let index = groups.firstIndex(of: previous.group) {
            for group in groups.suffix(from: index + 1) {
                if let next = sections[group]?.first { return next.id }
            }
        }
        return ordered.last
    }

    /// A refresh must stay on the requested side of the index, even for an empty scope.
    func selection(in scope: StagingScope, near path: Data?, previousGroup: StagingGroup?) -> StagingRow.ID? {
        let groups = StagingGroup.allCases.filter { $0.scope == scope }
        if let path {
            for group in groups {
                if let row = byID[.init(group: group, path: path)] { return row.id }
            }
            if let previousGroup, previousGroup.scope == scope, let section = sections[previousGroup],
                !section.isEmpty
            {
                return nearest(in: section, to: path)
            }
        }
        for group in groups {
            if let section = sections[group], let first = section.first {
                return path.map { nearest(in: section, to: $0) } ?? first.id
            }
        }
        return nil
    }

    func rawPath(_ relative: String) -> Data { prefix + Data(relative.utf8) }

    private func nearest(in section: [StagingRow], to path: Data) -> StagingRow.ID {
        var lower = 0
        var upper = section.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if section[middle].id.path.lexicographicallyPrecedes(path) {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return section[min(lower, section.count - 1)].id
    }

    /// Preserve the focused path as the unified list moves between comparison scopes.
    func file(afterReplacing previous: Data?) -> StagingFileRow? {
        guard let previous else { return files.first }
        guard !files.isEmpty else { return nil }
        var lower = 0
        var upper = files.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if files[middle].id.lexicographicallyPrecedes(previous) {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        if lower < files.count, files[lower].id == previous { return files[lower] }
        return files[min(lower, files.count - 1)]
    }

    func searchResult(_ path: String, group: StagingGroup?) -> StagingRow.ID? {
        preferredRow(path: rawPath(path), group: group)
    }

    init() {}

    init(_ snapshot: StagingSnapshot, previousSearch: FileListing? = nil) throws {
        prefix = snapshot.version.prefix
        var searchPaths = Set<Data>()
        var searchFiles: [ProjectFile] = []
        filtered = snapshot.listing.hasFilteredPaths
        for record in snapshot.listing.records {
            try Task.checkCancellation()
            func append(_ group: StagingGroup, _ raw: Data, _ kind: FileChangeKind) {
                let suffix = raw.starts(with: prefix) ? raw.dropFirst(prefix.count) : raw[...]
                let spelling = String(data: suffix, encoding: .utf8)
                if let spelling, searchPaths.insert(raw).inserted {
                    searchFiles.append(ProjectFile(path: spelling))
                }
                let path = spelling ?? suffix.map { String(format: "%%%02X", $0) }.joined()
                let id = StagingRow.ID(group: group, path: raw)
                let row = StagingRow(id: id, path: path, kind: kind, record: record)
                sections[group, default: []].append(row)
                byID[id] = row
            }
            Self.visitRows(of: record, append)
        }
        for group in StagingGroup.allCases {
            try Task.checkCancellation()
            sections[group]?.sort { $0.id.path.lexicographicallyPrecedes($1.id.path) }
            for row in sections[group] ?? [] {
                positions[row.id] = ordered.count
                ordered.append(row.id)
            }
        }
        var rowsByPath: [Data: [StagingGroup: StagingRow]] = [:]
        for row in byID.values {
            rowsByPath[row.id.path, default: [:]][row.id.group] = row
        }
        files.reserveCapacity(rowsByPath.count)
        for path in rowsByPath.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let rows = rowsByPath[path],
                let primary = [StagingGroup.conflicts, .untracked, .unstaged, .staged]
                    .compactMap({ rows[$0] }).first
            else { continue }
            let rowIDs = rows.mapValues(\.id)
            let file = StagingFileRow(
                id: path, path: primary.path, kind: primary.kind, rowsByGroup: rowIDs)
            filePositions[path] = files.count
            files.append(file)
        }
        // Pending Quick Open submissions and its shared index belong to the path inventory.
        // A new Git content version can leave every searchable filename unchanged.
        if let previousSearch, previousSearch.isLimited == filtered,
            try previousSearch.containsSameFiles(as: searchFiles)
        {
            searchableFiles = previousSearch
        } else {
            searchableFiles = FileListing(files: searchFiles, isLimited: filtered, usesGitIgnore: true)
        }
    }

    /// A staged deletion can coexist with an untracked replacement at the exact same path.
    /// Reuse the sidebar's row mapping without allocating a full projection for one tab.
    static func record(for id: StagingRow.ID, in snapshot: StagingSnapshot) throws -> StagingRecord {
        for record in snapshot.listing.records {
            try Task.checkCancellation()
            var matches = false
            visitRows(of: record) { group, path, _ in
                if group == id.group && path == id.path { matches = true }
            }
            if matches { return record }
        }
        throw WorkspaceFailure.stagingChanged
    }

    private static func visitRows(
        of record: StagingRecord, _ append: (StagingGroup, Data, FileChangeKind) -> Void
    ) {
        switch record {
        case .tracked(let raw, _, let staged, let unstaged, _, _, _, _):
            if let kind = kind(staged) { append(.staged, raw, kind) }
            if let kind = kind(unstaged) { append(.unstaged, raw, kind) }
        case .untracked(let raw): append(.untracked, raw, .untracked)
        case .conflict(let raw, _, _, _, _, _, _): append(.conflicts, raw, .conflicted)
        }
    }

    private static func kind(_ change: StagingRecord.Change) -> FileChangeKind? {
        switch change {
        case .unchanged: nil
        case .modified, .typeChanged: .modified
        case .added, .copied: .added
        case .deleted: .deleted
        case .renamed: .renamed
        }
    }
}
