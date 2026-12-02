import Foundation
import LoffoDomain

/// Reuses equal results after a fresh scan. Comparing path buffers must not occupy the workspace actor.
actor LiveFileListings {
    private struct Location: Hashable {
        let root: String
        let changes: Bool
    }

    private struct Entry {
        weak var listing: FileListing?
    }

    private var captures: [Location: Entry] = [:]

    func capture(_ listing: FileListing, root: String, changes: Bool) throws -> FileListing {
        try Task.checkCancellation()
        let key = Location(root: root, changes: changes)
        if let previous = captures[key]?.listing, previous.isLimited == listing.isLimited,
            previous.usesGitIgnore == listing.usesGitIgnore, previous.revision == listing.revision,
            previous.issue == listing.issue, try listing.containsSameFiles(as: previous.files)
        {
            return previous
        }
        if captures.count >= 64, captures[key] == nil {
            captures = captures.filter { $0.value.listing != nil }
            if captures.count >= 64, let evicted = captures.keys.first {
                captures.removeValue(forKey: evicted)
            }
        }
        captures[key] = Entry(listing: listing)
        return listing
    }
}
