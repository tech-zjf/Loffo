import Foundation
import LoffoDomain

enum MermaidComputedLayout: Sendable {
    case flowchart(MermaidFlowLayout)
    case sequence(MermaidSequenceLayout)

    static func compute(source: String) -> Self? {
        guard let diagram = MermaidDiagramParser.parse(source) else { return nil }
        switch diagram {
        case .flowchart(let graph):
            return .flowchart(MermaidFlowLayout.compute(graph))
        case .sequence(let sequence):
            return .sequence(MermaidSequenceLayout.compute(sequence))
        }
    }
}

// MARK: - Layered Flowchart Layout

struct MermaidFlowLayout: Sendable {
    struct PositionedNode: Sendable {
        let node: MermaidFlowNode
        let frame: CGRect
        var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    }

    struct PositionedSubgraph: Sendable {
        let title: String
        let frame: CGRect
    }

    struct RoutedEdge: Sendable {
        let edge: MermaidFlowEdge
        let start: CGPoint
        let control1: CGPoint
        let control2: CGPoint
        let end: CGPoint
        let labelCenter: CGPoint
        let isSelfLoop: Bool
    }

    let direction: MermaidFlowDirection
    let nodes: [PositionedNode]
    let subgraphs: [PositionedSubgraph]
    let edges: [RoutedEdge]
    let canvasSize: CGSize

    static func compute(_ graph: MermaidFlowGraph) -> Self {
        let isHorizontal =
            graph.direction == .leftToRight || graph.direction == .rightToLeft
        let reversedRank =
            graph.direction == .bottomToTop || graph.direction == .rightToLeft

        let nodeIndexByID = Dictionary(
            uniqueKeysWithValues: graph.nodes.enumerated().map { ($0.element.id, $0.offset) })
        let count = graph.nodes.count
        guard count > 0 else {
            return Self(
                direction: graph.direction, nodes: [], subgraphs: [], edges: [],
                canvasSize: CGSize(width: 120, height: 60))
        }

        // 1. Measure intrinsic node sizes.
        let sizes: [CGSize] = graph.nodes.map { measureNode($0) }

        // 2. Build acyclic forward adjacency via DFS to handle cyclic flowcharts safely.
        var outgoing = Array(repeating: [Int](), count: count)
        for edge in graph.edges {
            guard let u = nodeIndexByID[edge.fromID],
                let v = nodeIndexByID[edge.toID],
                u != v
            else { continue }
            outgoing[u].append(v)
        }

        var state = Array(repeating: 0, count: count)  // 0 = unvisited, 1 = active, 2 = done
        var backEdges = Set<Int>()
        var edgePairs: [(Int, Int)] = []
        for u in 0..<count {
            for v in outgoing[u] {
                edgePairs.append((u, v))
            }
        }
        var adjPairs = Array(repeating: [(to: Int, pairIdx: Int)](), count: count)
        for (idx, pair) in edgePairs.enumerated() {
            adjPairs[pair.0].append((pair.1, idx))
        }

        func dfs(_ u: Int) {
            state[u] = 1
            for item in adjPairs[u] {
                if state[item.to] == 1 {
                    backEdges.insert(item.pairIdx)
                } else if state[item.to] == 0 {
                    dfs(item.to)
                }
            }
            state[u] = 2
        }
        for u in 0..<count where state[u] == 0 { dfs(u) }

        var dagOut = Array(repeating: [Int](), count: count)
        var dagIn = Array(repeating: [Int](), count: count)
        var indegree = Array(repeating: 0, count: count)
        for (idx, pair) in edgePairs.enumerated() {
            let (u, v) = backEdges.contains(idx) ? (pair.1, pair.0) : pair
            dagOut[u].append(v)
            dagIn[v].append(u)
            indegree[v] += 1
        }

        // 3. Longest-path rank assignment via Kahn topological order.
        var rank = Array(repeating: 0, count: count)
        var queue: [Int] = (0..<count).filter { indegree[$0] == 0 }
        var head = 0
        while head < queue.count {
            let u = queue[head]
            head += 1
            for v in dagOut[u] {
                rank[v] = max(rank[v], rank[u] + 1)
                indegree[v] -= 1
                if indegree[v] == 0 {
                    queue.append(v)
                }
            }
        }
        let maxRank = rank.max() ?? 0
        if reversedRank {
            for i in 0..<count { rank[i] = maxRank - rank[i] }
        }

        var layers = Array(repeating: [Int](), count: maxRank + 1)
        for i in 0..<count {
            layers[rank[i]].append(i)
        }

        // 4. Two-pass barycenter crossing reduction.
        for _ in 0..<2 {
            for r in 1...max(1, maxRank) where r <= maxRank {
                let prevPositions = Dictionary(
                    uniqueKeysWithValues: layers[r - 1].enumerated().map { ($0.element, Double($0.offset)) })
                layers[r].sort { lhs, rhs in
                    let lScore = barycenter(
                        of: lhs, neighbors: reversedRank ? dagOut[lhs] : dagIn[lhs], positions: prevPositions)
                    let rScore = barycenter(
                        of: rhs, neighbors: reversedRank ? dagOut[rhs] : dagIn[rhs], positions: prevPositions)
                    if let lScore, let rScore, abs(lScore - rScore) > 0.001 {
                        return lScore < rScore
                    }
                    return lhs < rhs
                }
            }
        }

        // 5. Assign exact 2D coordinates.
        let margin: CGFloat = 24
        let rankGap: CGFloat = isHorizontal ? 62 : 52
        let siblingGap: CGFloat = isHorizontal ? 22 : 24

        var layerPrimarySpan = Array(repeating: CGFloat(0), count: layers.count)
        var layerCrossSpan = Array(repeating: CGFloat(0), count: layers.count)

        for (r, members) in layers.enumerated() where !members.isEmpty {
            var crossSum: CGFloat = 0
            var maxPrimary: CGFloat = 0
            for idx in members {
                let sz = sizes[idx]
                let primary = isHorizontal ? sz.width : sz.height
                let cross = isHorizontal ? sz.height : sz.width
                maxPrimary = max(maxPrimary, primary)
                crossSum += cross
            }
            crossSum += CGFloat(max(0, members.count - 1)) * siblingGap
            layerPrimarySpan[r] = maxPrimary
            layerCrossSpan[r] = crossSum
        }

        let maxCross = max(160, layerCrossSpan.max() ?? 160)
        var frames = Array(repeating: CGRect.zero, count: count)
        var primaryCursor = margin

        for (r, members) in layers.enumerated() where !members.isEmpty {
            let pSpan = layerPrimarySpan[r]
            let cSpan = layerCrossSpan[r]
            var crossCursor = margin + (maxCross - cSpan) / 2
            for idx in members {
                let sz = sizes[idx]
                if isHorizontal {
                    let x = primaryCursor + (pSpan - sz.width) / 2
                    let y = crossCursor
                    frames[idx] = CGRect(x: x, y: y, width: sz.width, height: sz.height)
                    crossCursor += sz.height + siblingGap
                } else {
                    let x = crossCursor
                    let y = primaryCursor + (pSpan - sz.height) / 2
                    frames[idx] = CGRect(x: x, y: y, width: sz.width, height: sz.height)
                    crossCursor += sz.width + siblingGap
                }
            }
            primaryCursor += pSpan + rankGap
        }

        let positionedNodes: [PositionedNode] = (0..<count).map { idx in
            PositionedNode(node: graph.nodes[idx], frame: frames[idx])
        }

        // 6. Subgraph bounding boxes.
        let positionedSubgraphs: [PositionedSubgraph] = graph.subgraphs.compactMap { sub in
            let memberFrames = sub.nodeIDs.compactMap { nodeIndexByID[$0] }.map { frames[$0] }
            guard let first = memberFrames.first else { return nil }
            let union = memberFrames.dropFirst().reduce(first) { $0.union($1) }
            let padded = CGRect(
                x: max(6, union.minX - 12),
                y: max(6, union.minY - 24),
                width: union.width + 24,
                height: union.height + 34)
            return PositionedSubgraph(title: sub.title, frame: padded)
        }

        // 7. Route cubic Bezier edges cleanly between node border ports.
        let routedEdges: [RoutedEdge] = graph.edges.compactMap { edge in
            guard let u = nodeIndexByID[edge.fromID],
                let v = nodeIndexByID[edge.toID]
            else { return nil }
            let src = frames[u]
            let dst = frames[v]
            if u == v {
                let p = CGPoint(x: src.maxX, y: src.midY - 6)
                let q = CGPoint(x: src.maxX, y: src.midY + 6)
                let c1 = CGPoint(x: src.maxX + 34, y: src.midY - 22)
                let c2 = CGPoint(x: src.maxX + 34, y: src.midY + 22)
                let labelPt = CGPoint(x: src.maxX + 36, y: src.midY)
                return RoutedEdge(
                    edge: edge, start: p, control1: c1, control2: c2, end: q,
                    labelCenter: labelPt, isSelfLoop: true)
            }

            let start: CGPoint
            let end: CGPoint
            let c1: CGPoint
            let c2: CGPoint

            if isHorizontal {
                let goesRight = dst.midX >= src.midX
                start = CGPoint(x: goesRight ? src.maxX : src.minX, y: src.midY)
                end = CGPoint(x: goesRight ? dst.minX : dst.maxX, y: dst.midY)
                let dx = max(24, abs(end.x - start.x) * 0.45)
                c1 = CGPoint(x: start.x + (goesRight ? dx : -dx), y: start.y)
                c2 = CGPoint(x: end.x + (goesRight ? -dx : dx), y: end.y)
            } else {
                let goesDown = dst.midY >= src.midY
                start = CGPoint(x: src.midX, y: goesDown ? src.maxY : src.minY)
                end = CGPoint(x: dst.midX, y: goesDown ? dst.minY : dst.maxY)
                let dy = max(22, abs(end.y - start.y) * 0.45)
                c1 = CGPoint(x: start.x, y: start.y + (goesDown ? dy : -dy))
                c2 = CGPoint(x: end.x, y: end.y + (goesDown ? -dy : dy))
            }
            let mid = cubicMidpoint(start, c1, c2, end)
            return RoutedEdge(
                edge: edge, start: start, control1: c1, control2: c2, end: end,
                labelCenter: mid, isSelfLoop: false)
        }

        var maxX: CGFloat = 160
        var maxY: CGFloat = 80
        for item in positionedNodes {
            maxX = max(maxX, item.frame.maxX + margin)
            maxY = max(maxY, item.frame.maxY + margin)
        }
        for sub in positionedSubgraphs {
            maxX = max(maxX, sub.frame.maxX + 14)
            maxY = max(maxY, sub.frame.maxY + 14)
        }
        for e in routedEdges where e.isSelfLoop {
            maxX = max(maxX, e.labelCenter.x + 48)
        }

        return Self(
            direction: graph.direction,
            nodes: positionedNodes,
            subgraphs: positionedSubgraphs,
            edges: routedEdges,
            canvasSize: CGSize(width: ceil(maxX), height: ceil(maxY)))
    }

    private static func barycenter(
        of node: Int, neighbors: [Int], positions: [Int: Double]
    ) -> Double? {
        let vals = neighbors.compactMap { positions[$0] }
        guard !vals.isEmpty else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }

    private static func cubicMidpoint(
        _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint
    ) -> CGPoint {
        CGPoint(
            x: 0.125 * (p0.x + 3 * p1.x + 3 * p2.x + p3.x),
            y: 0.125 * (p0.y + 3 * p1.y + 3 * p2.y + p3.y))
    }

    private static func measureNode(_ node: MermaidFlowNode) -> CGSize {
        if node.shape == .stateTerminal {
            return CGSize(width: 18, height: 18)
        }
        let lines = node.label.split(separator: "\n", omittingEmptySubsequences: false)
        let maxVisualCols = lines.map { visualWidth(of: $0) }.max() ?? 4
        let rawWidth = max(72, min(280, CGFloat(maxVisualCols) * 7.2 + 28))
        let rawHeight = max(34, CGFloat(max(1, lines.count)) * 16 + 16)
        switch node.shape {
        case .diamond:
            return CGSize(width: rawWidth * 1.28, height: rawHeight * 1.38)
        case .circle:
            let side = max(rawWidth, rawHeight)
            return CGSize(width: min(140, side), height: min(140, side))
        case .cylinder:
            return CGSize(width: rawWidth, height: rawHeight + 10)
        case .hexagon:
            return CGSize(width: rawWidth + 18, height: rawHeight)
        default:
            return CGSize(width: rawWidth, height: rawHeight)
        }
    }

    fileprivate static func visualWidth(of text: Substring) -> Double {
        text.unicodeScalars.reduce(0.0) { acc, scalar in
            acc + (scalar.value > 0x2E7F ? 1.85 : 1.0)
        }
    }
}

// MARK: - Sequence Diagram Layout

struct MermaidSequenceLayout: Sendable {
    struct Column: Sendable {
        let participant: MermaidParticipant
        let centerX: CGFloat
        let headerFrame: CGRect
        let footerFrame: CGRect
    }

    struct MessageRow: Sendable {
        let fromX: CGFloat
        let toX: CGFloat
        let y: CGFloat
        let label: String
        let dotted: Bool
        let openArrow: Bool
    }

    struct NoteBox: Sendable {
        let frame: CGRect
        let text: String
    }

    struct GroupFrame: Sendable {
        let kind: String
        let label: String
        let frame: CGRect
        let dividers: [(y: CGFloat, label: String)]
    }

    let columns: [Column]
    let messages: [MessageRow]
    let notes: [NoteBox]
    let groups: [GroupFrame]
    let lifelineTop: CGFloat
    let lifelineBottom: CGFloat
    let canvasSize: CGSize

    static func compute(_ diagram: MermaidSequenceDiagram) -> Self {
        let margin: CGFloat = 24
        let headerHeight: CGFloat = 34
        var columnsTemp: [(participant: MermaidParticipant, width: CGFloat, centerX: CGFloat)] = []
        var cursorX = margin

        let baseMinSpacing: CGFloat = 156
        for p in diagram.participants {
            let w = max(92, min(210, CGFloat(MermaidFlowLayout.visualWidth(of: p.label[...])) * 7.4 + 28))
            let center = cursorX + max(w, baseMinSpacing - 20) / 2
            columnsTemp.append((p, w, center))
            cursorX = center + max(w / 2 + 28, baseMinSpacing / 2 + 12)
        }

        let xByID = Dictionary(
            uniqueKeysWithValues: columnsTemp.map { ($0.participant.id, $0.centerX) })
        let lifelineTop = margin + headerHeight
        var cursorY = lifelineTop + 26

        var messages: [MessageRow] = []
        var notes: [NoteBox] = []
        var openGroups: [(kind: String, label: String, startY: CGFloat, dividers: [(CGFloat, String)])] = []
        var groups: [GroupFrame] = []

        let minColX = columnsTemp.first?.centerX ?? margin
        let maxColX = columnsTemp.last?.centerX ?? (margin + 120)

        for event in diagram.events {
            switch event {
            case .message(let fromID, let toID, let label, let dotted, let openArrow):
                guard let fx = xByID[fromID], let tx = xByID[toID] else { continue }
                cursorY += (fx == tx ? 18 : 14)
                messages.append(
                    MessageRow(
                        fromX: fx, toX: tx, y: cursorY, label: label,
                        dotted: dotted, openArrow: openArrow))
                cursorY += (fx == tx ? 34 : 26)

            case .note(let ids, let text):
                let xs = ids.compactMap { xByID[$0] }
                let leftX = (xs.min() ?? minColX) - 56
                let rightX = (xs.max() ?? minColX) + 56
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                let textW = CGFloat(lines.map { MermaidFlowLayout.visualWidth(of: $0) }.max() ?? 8) * 7.0 + 24
                let boxW = max(rightX - leftX, min(260, textW))
                let midX = ((xs.min() ?? minColX) + (xs.max() ?? minColX)) / 2
                let boxH = max(28, CGFloat(max(1, lines.count)) * 15 + 12)
                let rect = CGRect(x: max(12, midX - boxW / 2), y: cursorY, width: boxW, height: boxH)
                notes.append(NoteBox(frame: rect, text: text))
                cursorY += boxH + 16

            case .blockStart(let kind, let label):
                openGroups.append((kind: kind, label: label, startY: cursorY, dividers: []))
                cursorY += 26

            case .blockElse(let label):
                if !openGroups.isEmpty {
                    openGroups[openGroups.count - 1].dividers.append((cursorY, label))
                    cursorY += 22
                }

            case .blockEnd:
                if let last = openGroups.popLast() {
                    let frame = CGRect(
                        x: max(10, minColX - 66),
                        y: last.startY,
                        width: (maxColX - minColX) + 132,
                        height: max(36, cursorY - last.startY + 6))
                    groups.append(
                        GroupFrame(
                            kind: last.kind, label: last.label,
                            frame: frame, dividers: last.dividers))
                    cursorY += 14
                }
            }
        }

        while let last = openGroups.popLast() {
            let frame = CGRect(
                x: max(10, minColX - 66),
                y: last.startY,
                width: (maxColX - minColX) + 132,
                height: max(36, cursorY - last.startY + 6))
            groups.append(
                GroupFrame(kind: last.kind, label: last.label, frame: frame, dividers: last.dividers))
        }

        let lifelineBottom = cursorY + 12
        let columns: [Column] = columnsTemp.map { item in
            let header = CGRect(
                x: item.centerX - item.width / 2, y: margin,
                width: item.width, height: headerHeight)
            let footer = CGRect(
                x: item.centerX - item.width / 2, y: lifelineBottom,
                width: item.width, height: headerHeight)
            return Column(
                participant: item.participant, centerX: item.centerX,
                headerFrame: header, footerFrame: footer)
        }

        let totalWidth = max(
            240,
            (columns.map(\.headerFrame.maxX).max() ?? 200) + margin + 32,
            (groups.map(\.frame.maxX).max() ?? 0) + margin)
        let totalHeight = lifelineBottom + headerHeight + margin

        return Self(
            columns: columns,
            messages: messages,
            notes: notes,
            groups: groups,
            lifelineTop: lifelineTop,
            lifelineBottom: lifelineBottom,
            canvasSize: CGSize(width: ceil(totalWidth), height: ceil(totalHeight)))
    }
}
