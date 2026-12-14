import Foundation

/// Paths are repository-relative Git bytes. Swift String equality folds some distinct Git paths.
package enum StagingRecord: Sendable, Equatable {
    package enum Change: String, Sendable {
        case unchanged = "."
        case modified = "M"
        case added = "A"
        case deleted = "D"
        case typeChanged = "T"
        case renamed = "R"
        case copied = "C"
    }

    package struct Object: Equatable, Sendable {
        package let mode: UInt32
        package let id: String

        package init(mode: UInt32, id: String) {
            self.mode = mode
            self.id = id
        }
    }

    case tracked(
        path: Data, originalPath: Data?, staged: Change, unstaged: Change,
        head: Object?, index: Object?, worktreeMode: UInt32, submodule: String)
    case conflict(
        path: Data, kind: String, ancestor: Object?, ours: Object?, theirs: Object?,
        worktreeMode: UInt32, submodule: String)
    case untracked(path: Data)
}

/// One read of a private HEAD/index pair. Nested submodule contents are outside this listing.
package struct StagingListing: Sendable, Equatable {
    package let records: [StagingRecord]
    /// Paths governed by a filter exist in the opened scope and were excluded from comparison.
    package let hasFilteredPaths: Bool

    package init(records: [StagingRecord], hasFilteredPaths: Bool) {
        self.records = records
        self.hasFilteredPaths = hasFilteredPaths
    }
}
