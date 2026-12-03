import LoffoDesignSystem
import LoffoDomain
import SwiftUI

enum ChangedFileTitles {
    /// Neighbors in reverse directory order share the longest possible suffix with each entry.
    static func distinguishingParents(_ files: [ProjectFile]) throws -> [String: String] {
        let groups = Dictionary(grouping: files) { ($0.path as NSString).lastPathComponent }
        var titles: [String: String] = [:]
        for siblings in groups.values where siblings.count > 1 {
            try Task.checkCancellation()
            let ordered = siblings.map { file in
                (path: file.path, parents: Array(file.path.split(separator: "/").dropLast().reversed()))
            }.sorted { $0.parents.lexicographicallyPrecedes($1.parents) }
            for index in ordered.indices {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                let entry = ordered[index]
                var depth = 1
                for neighbor in [index - 1, index + 1] where ordered.indices.contains(neighbor) {
                    let common = zip(entry.parents, ordered[neighbor].parents).prefix(while: ==).count
                    depth = max(depth, common + 1)
                }
                let parent = entry.parents.prefix(depth).reversed().joined(separator: "/")
                titles[entry.path] = parent.isEmpty ? "." : parent
            }
        }
        return titles
    }
}

struct ChangedFileTitle: View {
    let path: String
    let parent: String?

    var body: some View {
        let pieces = path as NSString
        VStack(alignment: .leading, spacing: 1) {
            Text(pieces.lastPathComponent).font(LoffoTypography.listRow)
                .lineLimit(1).truncationMode(.middle)
            let directory = parent ?? pieces.deletingLastPathComponent
            if !directory.isEmpty {
                Text(directory).font(.system(size: 9)).foregroundStyle(LoffoPalette.secondary)
                    .lineLimit(1).truncationMode(parent == nil ? .head : .tail)
            }
        }
    }
}
