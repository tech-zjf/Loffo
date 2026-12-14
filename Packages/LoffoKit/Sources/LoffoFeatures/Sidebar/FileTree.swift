import Foundation
import LoffoDomain

struct FileTreePathID: Hashable, Sendable {
    let value: Substring

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.utf8.elementsEqual(rhs.value.utf8)
    }

    func hash(into hasher: inout Hasher) {
        for byte in value.utf8 { hasher.combine(byte) }
    }
}

struct FileTreeNode: Identifiable, Sendable {
    enum ScrollBoundary: Equatable {
        case top
        case bottom
    }

    fileprivate let storage: FileTreeStorage
    fileprivate let index: Int
    // The current component can be anywhere along the entry's unbranched path.
    fileprivate let component: Range<UInt32>

    var path: String {
        let source = storage.paths[Int(storage.entries[index].source)]
        return component.upperBound == source.utf8.count
            ? source : String(source[..<source.utf8.treeIndex(at: component.upperBound)])
    }

    var name: Substring {
        let source = storage.paths[Int(storage.entries[index].source)]
        return source[source.utf8.treeIndices(for: component)]
    }

    var id: FileTreePathID {
        let source = storage.paths[Int(storage.entries[index].source)]
        return FileTreePathID(value: source[..<source.utf8.treeIndex(at: component.upperBound)])
    }

    var isDirectory: Bool {
        let entry = storage.entries[index]
        return component.upperBound != entry.lastEnd || !entry.children.isEmpty
    }

    var children: Children? {
        let entry = storage.entries[index]
        if component.upperBound != entry.lastEnd {
            let source = storage.paths[Int(entry.source)]
            let bytes = source.utf8
            let next = nextComponent(
                in: source, after: bytes.treeIndex(at: component.upperBound),
                through: bytes.treeIndex(at: entry.lastEnd))
            let offsets = bytes.treeOffset(of: next.lowerBound)..<bytes.treeOffset(of: next.upperBound)
            return .continuation(FileTreeNode(storage: storage, index: index, component: offsets))
        }
        return entry.children.isEmpty ? nil : .siblings(storage, entry.childrenAsIndices)
    }

    enum Children: RandomAccessCollection, Sendable {
        case continuation(FileTreeNode)
        case siblings(FileTreeStorage, Range<Int>)

        static let empty = Children.siblings(
            FileTreeStorage(paths: FileTreePaths([]), entries: [], childIndices: []), 0..<0)

        var startIndex: Int {
            switch self {
            case .continuation: 0
            case .siblings(_, let range): range.lowerBound
            }
        }

        var endIndex: Int {
            switch self {
            case .continuation: 1
            case .siblings(_, let range): range.upperBound
            }
        }

        subscript(position: Int) -> FileTreeNode {
            switch self {
            case .continuation(let node): node
            case .siblings(let storage, _): storage.node(at: Int(storage.childIndices[position]))
            }
        }
    }

    static func visibleRows(_ nodes: Children, expanded: ExpandedFileTreePaths) -> [FileTreeRow] {
        var rows: [FileTreeRow] = []
        appendVisibleRows(nodes, depth: 0, parentIndex: nil, indexOffset: 0, expanded: expanded, to: &rows)
        return rows
    }

    private static func appendVisibleRows(
        _ nodes: some Collection<FileTreeNode>, depth: Int, parentIndex: Int?, indexOffset: Int,
        expanded: ExpandedFileTreePaths,
        to rows: inout [FileTreeRow]
    ) {
        for node in nodes {
            let isExpanded = node.isDirectory && expanded.contains(node.id.value)
            let index = indexOffset + rows.count
            rows.append(
                FileTreeRow(
                    node: node, depth: depth, isExpanded: isExpanded,
                    visibleIndex: index, parentIndex: parentIndex))
            if isExpanded, let children = node.children {
                appendVisibleRows(
                    children, depth: depth + 1, parentIndex: index, indexOffset: indexOffset,
                    expanded: expanded, to: &rows)
            }
        }
    }

    /// Descendants occupy one contiguous range in the unfiltered depth-first projection.
    static func updateExpansion(
        at index: Int, expanded: ExpandedFileTreePaths, rows: inout [FileTreeRow]
    ) {
        let folder = rows[index]
        let showChildren = expanded.contains(folder.id.value)
        guard let children = folder.node.children, showChildren != folder.isExpanded else { return }
        let start = index + 1
        if showChildren {
            var inserted: [FileTreeRow] = []
            appendVisibleRows(
                children, depth: folder.depth + 1, parentIndex: index, indexOffset: start,
                expanded: expanded, to: &inserted)
            let insertionCount = inserted.count
            rows.insert(contentsOf: inserted, at: start)
            for rowIndex in (start + insertionCount)..<rows.endIndex {
                if let parentIndex = rows[rowIndex].parentIndex, parentIndex >= start {
                    rows[rowIndex].parentIndex = parentIndex + insertionCount
                }
            }
        } else {
            var end = start
            while end < rows.endIndex && rows[end].depth > folder.depth { end += 1 }
            let removalCount = end - start
            rows.removeSubrange(start..<end)
            for rowIndex in start..<rows.endIndex {
                if let parentIndex = rows[rowIndex].parentIndex, parentIndex >= end {
                    rows[rowIndex].parentIndex = parentIndex - removalCount
                }
            }
        }
        for visibleIndex in start..<rows.endIndex {
            rows[visibleIndex].visibleIndex = visibleIndex
        }
        rows[index] = FileTreeRow(
            node: folder.node, depth: folder.depth, isExpanded: showChildren,
            visibleIndex: index, parentIndex: folder.parentIndex)
    }

    static func preservedScrollOffset(
        currentOffset: CGFloat, changedRowIndex: Int, oldRowCount: Int, newRowCount: Int,
        rowHeight: CGFloat
    ) -> CGFloat {
        let changedRowBottom = CGFloat(changedRowIndex + 1) * rowHeight
        guard changedRowBottom <= currentOffset else { return currentOffset }
        let rowDelta = newRowCount - oldRowCount
        return max(0, currentOffset + CGFloat(rowDelta) * rowHeight)
    }

    static func scrollBoundary(
        rowTop: CGFloat, rowHeight: CGFloat, visibleTop: CGFloat, visibleHeight: CGFloat
    ) -> ScrollBoundary? {
        if rowTop < visibleTop { return .top }
        if rowTop + rowHeight > visibleTop + visibleHeight { return .bottom }
        return nil
    }

    static func ancestors(of path: String?) -> ExpandedFileTreePaths {
        guard let path else { return [] }
        let (parts, normalized) = pathComponents(normalizing: path)
        let source = normalized ?? path
        var ancestors = ExpandedFileTreePaths()
        for part in parts.dropLast() { _ = ancestors.insert(source[..<part.endIndex]) }
        return ancestors
    }

    static func filteredRows(_ nodes: Children, query: String) throws -> [FileTreeRow] {
        var rows: [FileTreeRow] = []
        var visited = 0
        func visit(
            _ nodes: some Collection<FileTreeNode>, depth: Int, parentMatched: Bool, parentIndex: Int?
        ) throws {
            for node in nodes {
                if visited.isMultiple(of: 64) { try Task.checkCancellation() }
                visited += 1
                let matched = parentMatched || node.id.value.localizedCaseInsensitiveContains(query)
                if let children = node.children {
                    let index = rows.count
                    rows.append(
                        FileTreeRow(
                            node: node, depth: depth, isExpanded: true,
                            visibleIndex: index, parentIndex: parentIndex))
                    try visit(children, depth: depth + 1, parentMatched: matched, parentIndex: index)
                    // An ancestor survives only if it or a descendant matched.
                    if !matched && rows.count == index + 1 { rows.removeLast() }
                } else if matched {
                    rows.append(
                        FileTreeRow(
                            node: node, depth: depth, isExpanded: false,
                            visibleIndex: rows.count, parentIndex: parentIndex))
                }
            }
        }
        try visit(nodes, depth: 0, parentMatched: false, parentIndex: nil)
        return rows
    }

    static func matching(_ files: [ProjectFile], query: String) throws -> [ProjectFile] {
        guard !query.isEmpty else { return files }
        var matches: [ProjectFile] = []
        for (index, file) in files.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            if file.path.localizedCaseInsensitiveContains(query) { matches.append(file) }
        }
        return matches
    }

    /// Bounds tree construction, membership lookup and filtered-row projection for one listing.
    static func estimatedProjectionWorkingBytes(for listing: FileListing) -> Int {
        64 * 1_024 + 512 * listing.files.count + 2 * listing.pathUTF8Bytes
    }

    static func build(_ files: [ProjectFile]) throws -> Children {
        try Task.checkCancellation()
        // Each path can add at most two entries. The root occupies the remaining index.
        guard files.count <= (Int(UInt32.max) - 1) / 2 else { throw WorkspaceFailure.tooLarge }
        var builder = FileTreeBuilder(files: files)
        for index in files.indices {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            try builder.insert(pathAt: index)
        }
        return try builder.finish()
    }
}

private func pathComponents(
    normalizing path: String
) -> (parts: [String.UTF8View.SubSequence], normalized: String?) {
    // The slash byte can only occur as U+002F, even inside a combined grapheme.
    let slash = UInt8(ascii: "/")
    let parts = path.utf8.split(separator: slash, omittingEmptySubsequences: false)
    guard parts.contains(where: \.isEmpty) else { return (parts, nil) }
    // Match component splitting for providers that include redundant separators.
    let normalized = parts.lazy.filter { !$0.isEmpty }.map { String(decoding: $0, as: UTF8.self) }.joined(
        separator: "/")
    return (normalized.utf8.split(separator: slash), normalized)
}

// From a component's closing slash, find the next name within an already validated path.
private func nextComponent(
    in path: String, after separator: String.Index, through end: String.Index
) -> Range<String.Index> {
    let bytes = path.utf8
    let start = bytes.index(after: separator)
    return start..<(bytes[start..<end].firstIndex(of: UInt8(ascii: "/")) ?? end)
}

extension String.UTF8View {
    fileprivate func treeIndex(at offset: UInt32) -> Index { index(startIndex, offsetBy: Int(offset)) }

    fileprivate func treeIndices(for offsets: Range<UInt32>) -> Range<Index> {
        treeIndex(at: offsets.lowerBound)..<treeIndex(at: offsets.upperBound)
    }

    fileprivate func treeOffset(of index: Index) -> UInt32 { UInt32(distance(from: startIndex, to: index)) }
}

/// Unbranched path segments share an entry. Each displayed node still exposes one component.
final class FileTreeStorage: Sendable {
    fileprivate struct Entry {
        let source: UInt32
        var first: Range<UInt32>
        let lastEnd: UInt32
        var children: Range<UInt32> = 0..<0

        var isDirectory: Bool { first.upperBound != lastEnd || !children.isEmpty }
        var childrenAsIndices: Range<Int> { Int(children.lowerBound)..<Int(children.upperBound) }

    }

    fileprivate let paths: FileTreePaths
    fileprivate let entries: [Entry]
    fileprivate let childIndices: [UInt32]

    fileprivate init(paths: FileTreePaths, entries: [Entry], childIndices: [UInt32]) {
        self.paths = paths
        self.entries = entries
        self.childIndices = childIndices
    }

    fileprivate func node(at index: Int) -> FileTreeNode {
        FileTreeNode(storage: self, index: index, component: entries[index].first)
    }
}

private struct FileTreePaths: Sendable {
    private let files: [ProjectFile]
    var normalized: [Int: String] = [:]

    init(_ files: [ProjectFile]) { self.files = files }

    subscript(source: Int) -> String { normalized[source] ?? files[source].path }
}

private struct FileTreeBuilder {
    private struct Edge: Hashable {
        let parent: Int
        let name: FileTreePathID
    }

    // Entry zero is the synthetic root. Parents and the lookup table are build-only.
    private var entries = [FileTreeStorage.Entry(source: 0, first: 0..<0, lastEnd: 0)]
    private var parents = [0]
    private var positions: [Edge: Int] = [:]
    private var paths: FileTreePaths

    init(files: [ProjectFile]) {
        paths = FileTreePaths(files)
        // Each file adds a suffix entry and can split one existing entry.
        entries.reserveCapacity(files.count * 2 + 1)
        parents.reserveCapacity(files.count * 2 + 1)
        positions.reserveCapacity(files.count)
    }

    mutating func insert(pathAt source: Int) throws {
        let raw = paths[source]
        guard raw.utf8.count <= UInt32.max else { throw WorkspaceFailure.tooLarge }
        let (parts, normalized) = pathComponents(normalizing: raw)
        if let normalized { paths.normalized[source] = normalized }
        let path = normalized ?? raw
        guard let end = parts.last?.endIndex else { return }
        var parent = 0
        var partIndex = 0
        while partIndex < parts.count {
            let part = parts[partIndex]
            let first = part.startIndex..<part.endIndex
            let edge = Edge(parent: parent, name: FileTreePathID(value: path[first]))
            guard let existing = positions[edge] else {
                let start = path.utf8.treeOffset(of: first.lowerBound)
                let nameEnd = path.utf8.treeOffset(of: first.upperBound)
                append(
                    .init(
                        source: UInt32(source), first: start..<nameEnd, lastEnd: path.utf8.treeOffset(of: end)
                    ),
                    for: edge)
                return
            }

            let entry = entries[existing]
            let storedPath = paths[Int(entry.source)]
            let lastEnd = storedPath.utf8.treeIndex(at: entry.lastEnd)
            var commonEnd = storedPath.utf8.treeIndex(at: entry.first.upperBound)
            partIndex += 1
            while partIndex < parts.count, commonEnd != lastEnd {
                let next = nextComponent(in: storedPath, after: commonEnd, through: lastEnd)
                let part = parts[partIndex]
                guard storedPath[next].utf8.elementsEqual(path[part.startIndex..<part.endIndex].utf8) else {
                    break
                }
                commonEnd = next.upperBound
                partIndex += 1
            }
            // An existing directory or terminal path already represents a matching input.
            guard partIndex < parts.count else { return }
            if commonEnd != lastEnd {
                // Retain the existing entry's children when moving its unmatched suffix.
                let next = nextComponent(in: storedPath, after: commonEnd, through: lastEnd)
                parent = entries.count
                append(
                    .init(
                        source: entry.source, first: entry.first,
                        lastEnd: storedPath.utf8.treeOffset(of: commonEnd)),
                    for: edge)
                let nameStart = storedPath.utf8.treeOffset(of: next.lowerBound)
                entries[existing].first = nameStart..<storedPath.utf8.treeOffset(of: next.upperBound)
                parents[existing] = parent
                positions[Edge(parent: parent, name: FileTreePathID(value: storedPath[next]))] = existing
            } else {
                parent = existing
            }
        }
    }

    private mutating func append(_ entry: FileTreeStorage.Entry, for edge: Edge) {
        positions[edge] = entries.count
        entries.append(entry)
        parents.append(edge.parent)
    }

    mutating func finish() throws -> FileTreeNode.Children {
        positions.removeAll()
        var offsets = Array(repeating: 0, count: entries.count)
        for parent in parents.dropFirst() { offsets[parent] += 1 }
        var end = 0
        for index in entries.indices {
            let start = end
            end += offsets[index]
            entries[index].children = UInt32(start)..<UInt32(end)
            offsets[index] = start
        }
        var order = Array(repeating: UInt32(0), count: end)
        for index in parents.indices.dropFirst() {
            let parent = parents[index]
            order[offsets[parent]] = UInt32(index)
            offsets[parent] += 1
        }
        parents.removeAll()

        var siblings: [(index: UInt32, name: String)] = []
        var comparisons = 0
        for index in entries.indices {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            let range = entries[index].childrenAsIndices
            guard range.count > 1 else { continue }
            siblings.removeAll(keepingCapacity: true)
            for child in order[range] {
                let entry = entries[Int(child)]
                let path = paths[Int(entry.source)]
                let name = String(path[path.utf8.treeIndices(for: entry.first)])
                siblings.append((child, name))
            }
            try siblings.sort { lhs, rhs in
                if comparisons.isMultiple(of: 128) { try Task.checkCancellation() }
                comparisons += 1
                let left = entries[Int(lhs.index)]
                let right = entries[Int(rhs.index)]
                if left.isDirectory != right.isDirectory { return left.isDirectory }
                let byName = lhs.name.localizedStandardCompare(rhs.name)
                return byName == .orderedSame ? left.source < right.source : byName == .orderedAscending
            }
            for (offset, item) in siblings.enumerated() { order[range.lowerBound + offset] = item.index }
        }
        let storage = FileTreeStorage(paths: paths, entries: entries, childIndices: order)
        return .siblings(storage, entries[0].childrenAsIndices)
    }
}

struct FileTreeRow: Identifiable, Sendable {
    let node: FileTreeNode
    let depth: Int
    let isExpanded: Bool
    var visibleIndex: Int
    var parentIndex: Int?
    var id: FileTreePathID { node.id }

    var parentID: Substring? {
        guard let separator = id.value.utf8.lastIndex(of: 47) else { return nil }
        return id.value[..<separator]
    }
}
