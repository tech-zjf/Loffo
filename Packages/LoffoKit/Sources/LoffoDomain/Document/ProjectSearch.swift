import Foundation

public struct ProjectSearchQuery: Sendable, Hashable {
    public let text: String
    public let isCaseSensitive: Bool
    public let isWholeWord: Bool
    public let isRegex: Bool
    public let pathFilter: String

    public init(
        text: String,
        isCaseSensitive: Bool = false,
        isWholeWord: Bool = false,
        isRegex: Bool = false,
        pathFilter: String = ""
    ) {
        self.text = text
        self.isCaseSensitive = isCaseSensitive
        self.isWholeWord = isWholeWord
        self.isRegex = isRegex
        self.pathFilter = pathFilter
    }
}

public struct ProjectSearchMatch: Sendable, Hashable, Identifiable {
    public var id: String { "\(line):\(column):\(matchRange.location)" }
    /// 1-based logical line number in the file.
    public let line: Int
    /// 1-based UTF-16 column offset on the original line.
    public let column: Int
    /// Trimmed single-line preview snippet around the match.
    public let preview: String
    /// UTF-16 range of the matched text inside `preview`.
    public let matchRange: NSRange

    public init(line: Int, column: Int, preview: String, matchRange: NSRange) {
        self.line = line
        self.column = column
        self.preview = preview
        self.matchRange = matchRange
    }
}

public struct ProjectSearchFileResult: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let matches: [ProjectSearchMatch]
    public let hasMoreInFile: Bool

    public init(path: String, matches: [ProjectSearchMatch], hasMoreInFile: Bool = false) {
        self.path = path
        self.matches = matches
        self.hasMoreInFile = hasMoreInFile
    }
}

public struct ProjectSearchResults: Sendable, Equatable {
    public static let maximumTotalMatches = 2_000
    public static let maximumMatchesPerFile = 40

    public let files: [ProjectSearchFileResult]
    public let totalMatches: Int
    public let searchedFileCount: Int
    public let skippedFileCount: Int
    public let isLimited: Bool

    public init(
        files: [ProjectSearchFileResult],
        totalMatches: Int,
        searchedFileCount: Int,
        skippedFileCount: Int,
        isLimited: Bool
    ) {
        self.files = files
        self.totalMatches = totalMatches
        self.searchedFileCount = searchedFileCount
        self.skippedFileCount = skippedFileCount
        self.isLimited = isLimited
    }

    public static let empty = Self(
        files: [], totalMatches: 0, searchedFileCount: 0, skippedFileCount: 0, isLimited: false)
}

/// Bounded read-only text search across a workspace's cataloged paths.
public protocol WorkspaceTextSearching: Sendable {
    func searchText(
        _ query: ProjectSearchQuery,
        in root: URL,
        paths: [String],
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ProjectSearchResults

    func releaseSearchCache(for root: URL) async
}
