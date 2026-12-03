import Foundation
import LoffoDomain
import LoffoProcessing

/// Immutable directory and membership indices held by windows displaying this capture.
final class FileTreeSnapshot: Sendable {
    let listing: FileListing
    let sortLocale: String
    let treeID: UUID
    let nodes: FileTreeNode.Children
    let completePaths: Set<String>?

    init(_ listing: FileListing, previous: FileTreeSnapshot?, locale: String = Locale.current.identifier)
        throws
    {
        self.listing = listing
        self.sortLocale = locale
        let sameFiles = try previous.flatMap {
            try listing.containsSameFiles(as: $0.listing.files) ? $0 : nil
        }
        treeID = sameFiles?.treeID ?? UUID()
        nodes = try sameFiles?.nodes ?? FileTreeNode.build(listing.files)
        if !listing.usesGitIgnore || listing.isLimited {
            completePaths = nil
        } else if let paths = sameFiles?.completePaths {
            completePaths = paths
        } else {
            var paths: Set<String> = []
            paths.reserveCapacity(listing.files.count)
            for (index, file) in listing.files.enumerated() {
                if index.isMultiple(of: 64) { try Task.checkCancellation() }
                paths.insert(file.path)
            }
            completePaths = paths
        }
    }
}

/// Concurrent consumers share one build. Closing the last window releases its tree.
public final class NavigationIndexStore: Sendable {
    private struct Key: Hashable, Sendable {
        let capture: UUID
        let locale: String
    }
    private let trees: SharedProjectionCache<Key, FileTreeSnapshot>
    private let searchIndices: SharedProjectionCache<UUID, QuickOpenIndex>

    public init(admission: WorkAdmission) {
        searchIndices = SharedProjectionCache(admission: admission, maximumWeakEntries: 64)
        trees = SharedProjectionCache(admission: admission, maximumWeakEntries: 64)
    }

    func snapshot(for listing: FileListing, previous: FileTreeSnapshot?) async throws -> FileTreeSnapshot {
        let locale = Locale.current.identifier
        let memory = Self.estimatedTreeWorkingBytes(for: listing)
        return try await trees.value(for: Key(capture: listing.id, locale: locale), memory: .estimate(memory))
        {
            try FileTreeSnapshot(
                listing, previous: previous?.sortLocale == locale ? previous : nil, locale: locale)
        }
    }

    func quickOpenIndex(for listing: FileListing) async throws -> QuickOpenIndex {
        let memory = Self.estimatedQuickOpenWorkingBytes(for: listing)
        return try await searchIndices.value(for: listing.id, memory: .estimate(memory)) {
            QuickOpenIndex(files: listing.files)
        }
    }

    static func estimatedTreeWorkingBytes(for listing: FileListing) -> Int {
        // Two packed nodes per path at most, plus the child ordering, membership set and
        // transient lookups. Charge path bytes for temporary component names and sorting.
        64 * 1_024 + 512 * listing.files.count + 2 * listing.pathUTF8Bytes
    }

    static func estimatedQuickOpenWorkingBytes(for listing: FileListing) -> Int {
        // Candidate metadata and folded buffers, allowing wider grapheme symbols, dictionary
        // entries and growth of temporary storage for long paths.
        64 * 1_024 + 128 * listing.files.count + 12 * listing.pathUTF8Bytes
    }

    var treeBuildCount: Int { get async { await trees.buildCount } }
    var searchIndexBuildCount: Int { get async { await searchIndices.buildCount } }
}
