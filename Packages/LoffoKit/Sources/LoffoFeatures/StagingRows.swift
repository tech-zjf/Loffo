import Foundation
import LoffoDomain

enum StagingGroup: String, CaseIterable, Sendable {
    case staged = "Staged"
    case unstaged = "Unstaged"
    case untracked = "Untracked"
    case conflicts = "Conflicts"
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

struct StagingRows: Sendable {
    var sections: [StagingGroup: [StagingRow]] = [:]
    var ordered: [StagingRow.ID] = []
    var positions: [StagingRow.ID: Int] = [:]
    var byID: [StagingRow.ID: StagingRow] = [:]
    var filtered = false
    var searchableFiles = FileListing(files: [], isLimited: false, usesGitIgnore: true)
    private var prefix = Data()

    func preferredRow(path: Data, group: StagingGroup?) -> StagingRow.ID? {
        if let group, let row = byID[.init(group: group, path: path)] { return row.id }
        for candidate in StagingGroup.allCases {
            if let row = byID[.init(group: candidate, path: path)] { return row.id }
        }
        return nil
    }

    /// Preserve the path across section moves. If it vanished, open the next file in that
    /// section, or its last remaining predecessor. Raw Git bytes also distinguish equivalent Unicode.
    func selection(afterReplacing previous: StagingRow.ID?) -> StagingRow.ID? {
        guard let previous else { return ordered.first }
        if let samePath = preferredRow(path: previous.path, group: previous.group) { return samePath }
        if let section = sections[previous.group], !section.isEmpty {
            var lower = 0
            var upper = section.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if section[middle].id.path.lexicographicallyPrecedes(previous.path) {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return section[min(lower, section.count - 1)].id
        }
        let groups = StagingGroup.allCases
        if let index = groups.firstIndex(of: previous.group) {
            for group in groups.suffix(from: index + 1) {
                if let next = sections[group]?.first { return next.id }
            }
        }
        return ordered.last
    }

    func searchResult(_ path: String, group: StagingGroup?) -> StagingRow.ID? {
        preferredRow(path: prefix + Data(path.utf8), group: group)
    }

    init() {}

    init(_ snapshot: StagingSnapshot) throws {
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
            switch record {
            case .tracked(let raw, _, let staged, let unstaged, _, _, _, _):
                if let kind = Self.kind(staged) { append(.staged, raw, kind) }
                if let kind = Self.kind(unstaged) { append(.unstaged, raw, kind) }
            case .untracked(let raw): append(.untracked, raw, .untracked)
            case .conflict(let raw, _, _, _, _, _, _): append(.conflicts, raw, .conflicted)
            }
        }
        for group in StagingGroup.allCases {
            try Task.checkCancellation()
            sections[group]?.sort { $0.id.path.lexicographicallyPrecedes($1.id.path) }
            for row in sections[group] ?? [] {
                positions[row.id] = ordered.count
                ordered.append(row.id)
            }
        }
        searchableFiles = FileListing(files: searchFiles, isLimited: filtered, usesGitIgnore: true)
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
