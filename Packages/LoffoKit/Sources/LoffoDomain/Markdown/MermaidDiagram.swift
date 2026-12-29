import Foundation

public enum MermaidDiagram: Sendable, Equatable {
    case flowchart(MermaidFlowGraph)
    case sequence(MermaidSequenceDiagram)
}

public enum MermaidFlowDirection: Sendable, Equatable {
    case topToBottom
    case bottomToTop
    case leftToRight
    case rightToLeft
}

public enum MermaidNodeShape: Sendable, Equatable {
    case rectangle
    case rounded
    case stadium
    case diamond
    case circle
    case cylinder
    case hexagon
    case stateTerminal
}

public struct MermaidFlowNode: Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let shape: MermaidNodeShape
    public let subgraphID: String?

    public init(id: String, label: String, shape: MermaidNodeShape, subgraphID: String? = nil) {
        self.id = id
        self.label = label
        self.shape = shape
        self.subgraphID = subgraphID
    }
}

public enum MermaidEdgeLineStyle: Sendable, Equatable {
    case solid
    case dotted
    case thick
}

public enum MermaidEdgeArrow: Sendable, Equatable {
    case arrow
    case none
    case bidirectional
}

public struct MermaidFlowEdge: Sendable, Equatable {
    public let fromID: String
    public let toID: String
    public let label: String?
    public let lineStyle: MermaidEdgeLineStyle
    public let arrow: MermaidEdgeArrow

    public init(
        fromID: String,
        toID: String,
        label: String? = nil,
        lineStyle: MermaidEdgeLineStyle = .solid,
        arrow: MermaidEdgeArrow = .arrow
    ) {
        self.fromID = fromID
        self.toID = toID
        self.label = label
        self.lineStyle = lineStyle
        self.arrow = arrow
    }
}

public struct MermaidSubgraph: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let nodeIDs: [String]

    public init(id: String, title: String, nodeIDs: [String]) {
        self.id = id
        self.title = title
        self.nodeIDs = nodeIDs
    }
}

public struct MermaidFlowGraph: Sendable, Equatable {
    public let direction: MermaidFlowDirection
    public let nodes: [MermaidFlowNode]
    public let edges: [MermaidFlowEdge]
    public let subgraphs: [MermaidSubgraph]

    public init(
        direction: MermaidFlowDirection,
        nodes: [MermaidFlowNode],
        edges: [MermaidFlowEdge],
        subgraphs: [MermaidSubgraph] = []
    ) {
        self.direction = direction
        self.nodes = nodes
        self.edges = edges
        self.subgraphs = subgraphs
    }
}

public struct MermaidParticipant: Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let isActor: Bool

    public init(id: String, label: String, isActor: Bool = false) {
        self.id = id
        self.label = label
        self.isActor = isActor
    }
}

public enum MermaidSequenceEvent: Sendable, Equatable {
    case message(fromID: String, toID: String, label: String, dotted: Bool, openArrow: Bool)
    case note(participantIDs: [String], text: String)
    case blockStart(kind: String, label: String)
    case blockElse(label: String)
    case blockEnd
}

public struct MermaidSequenceDiagram: Sendable, Equatable {
    public let participants: [MermaidParticipant]
    public let events: [MermaidSequenceEvent]

    public init(participants: [MermaidParticipant], events: [MermaidSequenceEvent]) {
        self.participants = participants
        self.events = events
    }
}

/// Pure, bounded parser converting Mermaid flowchart, state, and sequence source into native ASTs.
public enum MermaidDiagramParser {
    public static let maximumSourceBytes = 32 * 1_024
    public static let maximumNodes = 120
    public static let maximumEdges = 240
    public static let maximumSequenceEvents = 160

    public static func isMermaidLanguage(_ language: String?) -> Bool {
        guard let key = language?.split(whereSeparator: \.isWhitespace).first?.lowercased() else {
            return false
        }
        return key == "mermaid"
    }

    public static func parse(_ rawSource: String) -> MermaidDiagram? {
        guard rawSource.utf8.count <= maximumSourceBytes else { return nil }
        var lines =
            rawSource
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }

        // Strip optional YAML frontmatter (`--- ... ---`) at the top of Mermaid blocks.
        if lines.first == "---", let closing = lines.dropFirst().firstIndex(of: "---") {
            lines = Array(lines[(closing + 1)...])
        }
        guard let header = lines.first else { return nil }
        let headerTokens = header.split(whereSeparator: \.isWhitespace)
        guard let keyword = headerTokens.first?.lowercased() else { return nil }
        let body = Array(lines.dropFirst())

        switch keyword {
        case "graph", "flowchart":
            let dirToken = headerTokens.count >= 2 ? headerTokens[1].uppercased() : "TD"
            let direction: MermaidFlowDirection =
                switch dirToken {
                case "LR": .leftToRight
                case "RL": .rightToLeft
                case "BT": .bottomToTop
                default: .topToBottom
                }
            return parseFlowchart(body, direction: direction)
        case "sequencediagram":
            return parseSequence(body)
        case "statediagram", "statediagram-v2":
            return parseStateDiagram(body)
        default:
            return nil
        }
    }

    // MARK: - Flowchart Parser

    private static func parseFlowchart(
        _ rawLines: [String], direction: MermaidFlowDirection
    ) -> MermaidDiagram? {
        let statements = expandSemicolonStatements(rawLines)
        var nodeOrder: [String] = []
        var nodesByID: [String: MermaidFlowNode] = [:]
        var edges: [MermaidFlowEdge] = []
        var subgraphs: [(id: String, title: String, nodes: [String])] = []
        var activeSubgraphStack: [Int] = []

        func registerNode(id: String, label: String?, shape: MermaidNodeShape?) {
            let cleanID = id.trimmingCharacters(in: .whitespaces)
            guard !cleanID.isEmpty else { return }
            let currentSubgraphID = activeSubgraphStack.last.map { subgraphs[$0].id }
            if let existing = nodesByID[cleanID] {
                let updatedLabel = label ?? existing.label
                let updatedShape = shape ?? existing.shape
                let updatedSub = existing.subgraphID ?? currentSubgraphID
                nodesByID[cleanID] = MermaidFlowNode(
                    id: cleanID, label: updatedLabel, shape: updatedShape, subgraphID: updatedSub)
            } else {
                guard nodeOrder.count < maximumNodes else { return }
                nodeOrder.append(cleanID)
                nodesByID[cleanID] = MermaidFlowNode(
                    id: cleanID,
                    label: label ?? cleanID,
                    shape: shape ?? .rectangle,
                    subgraphID: currentSubgraphID)
            }
            if let subIdx = activeSubgraphStack.last,
                !subgraphs[subIdx].nodes.contains(cleanID)
            {
                subgraphs[subIdx].nodes.append(cleanID)
            }
        }

        for rawStmt in statements {
            let stmt = stripInlineComment(rawStmt).trimmingCharacters(in: .whitespaces)
            guard !stmt.isEmpty else { continue }
            let lower = stmt.lowercased()

            if lower.hasPrefix("classdef ") || lower.hasPrefix("class ")
                || lower.hasPrefix("style ") || lower.hasPrefix("linkstyle ")
                || lower.hasPrefix("click ") || lower.hasPrefix("direction ")
            {
                continue
            }

            if lower.hasPrefix("subgraph ") || lower == "subgraph" {
                let rest = String(stmt.dropFirst("subgraph".count)).trimmingCharacters(in: .whitespaces)
                let (subID, subTitle) = parseSubgraphHeader(rest, index: subgraphs.count + 1)
                subgraphs.append((id: subID, title: subTitle, nodes: []))
                activeSubgraphStack.append(subgraphs.count - 1)
                continue
            }

            if lower == "end" {
                if !activeSubgraphStack.isEmpty { _ = activeSubgraphStack.removeLast() }
                continue
            }

            let segments = splitFlowEdges(stmt)
            if segments.edges.isEmpty {
                for group in splitAmpersandNodes(stmt) {
                    if let parsed = parseNodeToken(group) {
                        registerNode(id: parsed.id, label: parsed.label, shape: parsed.shape)
                    }
                }
            } else {
                var groupIDs: [[String]] = []
                for rawGroup in segments.nodeGroups {
                    var ids: [String] = []
                    for item in splitAmpersandNodes(rawGroup) {
                        if let parsed = parseNodeToken(item) {
                            registerNode(id: parsed.id, label: parsed.label, shape: parsed.shape)
                            if nodesByID[parsed.id] != nil {
                                ids.append(parsed.id)
                            }
                        }
                    }
                    groupIDs.append(ids)
                }
                for edgeIdx in segments.edges.indices where edgeIdx + 1 < groupIDs.count {
                    let op = segments.edges[edgeIdx]
                    for lhs in groupIDs[edgeIdx] {
                        for rhs in groupIDs[edgeIdx + 1] {
                            guard edges.count < maximumEdges else { break }
                            edges.append(
                                MermaidFlowEdge(
                                    fromID: lhs, toID: rhs, label: op.label,
                                    lineStyle: op.style, arrow: op.arrow))
                        }
                    }
                }
            }
        }

        let orderedNodes = nodeOrder.compactMap { nodesByID[$0] }
        guard !orderedNodes.isEmpty else { return nil }
        let finalizedSubgraphs = subgraphs.compactMap { item -> MermaidSubgraph? in
            guard !item.nodes.isEmpty else { return nil }
            return MermaidSubgraph(id: item.id, title: item.title, nodeIDs: item.nodes)
        }
        return .flowchart(
            MermaidFlowGraph(
                direction: direction,
                nodes: orderedNodes,
                edges: edges,
                subgraphs: finalizedSubgraphs))
    }

    private struct EdgeOp {
        let label: String?
        let style: MermaidEdgeLineStyle
        let arrow: MermaidEdgeArrow
    }

    private static func splitFlowEdges(
        _ line: String
    ) -> (nodeGroups: [String], edges: [EdgeOp]) {
        let chars = Array(line)
        let count = chars.count
        var i = 0
        var quote: Character?
        var bracketDepth = 0
        var parenDepth = 0
        var braceDepth = 0
        var groupStart = 0
        var groups: [String] = []
        var edges: [EdgeOp] = []

        while i < count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
                i += 1
                continue
            }
            if c == "\"" {
                quote = c
                i += 1
                continue
            }
            if c == "[" {
                bracketDepth += 1
                i += 1
                continue
            }
            if c == "]" {
                bracketDepth = max(0, bracketDepth - 1)
                i += 1
                continue
            }
            if c == "(" {
                parenDepth += 1
                i += 1
                continue
            }
            if c == ")" {
                parenDepth = max(0, parenDepth - 1)
                i += 1
                continue
            }
            if c == "{" {
                braceDepth += 1
                i += 1
                continue
            }
            if c == "}" {
                braceDepth = max(0, braceDepth - 1)
                i += 1
                continue
            }

            if bracketDepth == 0, parenDepth == 0, braceDepth == 0,
                let matched = matchEdgeOperator(chars, at: i)
            {
                let lhs = String(chars[groupStart..<i]).trimmingCharacters(in: .whitespaces)
                groups.append(lhs)
                edges.append(matched.op)
                i = matched.nextIndex
                groupStart = i
                continue
            }
            i += 1
        }
        if !edges.isEmpty {
            let tail = String(chars[groupStart..<count]).trimmingCharacters(in: .whitespaces)
            groups.append(tail)
        }
        return (groups, edges)
    }

    private static func matchEdgeOperator(
        _ chars: [Character], at start: Int
    ) -> (op: EdgeOp, nextIndex: Int)? {
        let rem = chars.count - start
        guard rem >= 3 else { return nil }
        let slice = String(chars[start..<min(chars.count, start + 64)])

        // 1. Direct operators optionally followed by `|label|`
        let directPatterns: [(token: String, style: MermaidEdgeLineStyle, arrow: MermaidEdgeArrow)] = [
            ("<-->", .solid, .bidirectional),
            ("-.->", .dotted, .arrow),
            ("-.-", .dotted, .none),
            ("==>", .thick, .arrow),
            ("===", .thick, .none),
            ("-->", .solid, .arrow),
            ("---", .solid, .none),
        ]
        for pat in directPatterns where slice.hasPrefix(pat.token) {
            var idx = start + pat.token.count
            while idx < chars.count, chars[idx] == " " { idx += 1 }
            var pipeLabel: String?
            if idx < chars.count, chars[idx] == "|" {
                var endPipe = idx + 1
                while endPipe < chars.count, chars[endPipe] != "|" { endPipe += 1 }
                if endPipe < chars.count {
                    pipeLabel = cleanLabel(String(chars[(idx + 1)..<endPipe]))
                    idx = endPipe + 1
                }
            }
            return (EdgeOp(label: pipeLabel, style: pat.style, arrow: pat.arrow), idx)
        }

        // 2. Inline-labeled edges: `-- label -->`, `-. label .->`, `== label ==>`
        let inlinePatterns:
            [(open: String, close: String, style: MermaidEdgeLineStyle, arrow: MermaidEdgeArrow)] = [
                ("--", "-->", .solid, .arrow),
                ("--", "---", .solid, .none),
                ("-.", ".->", .dotted, .arrow),
                ("==", "==>", .thick, .arrow),
            ]
        for pat in inlinePatterns where slice.hasPrefix(pat.open) {
            let afterOpen = slice.dropFirst(pat.open.count)
            if let closeRange = afterOpen.range(of: pat.close) {
                let rawMiddle = String(afterOpen[..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                if !rawMiddle.isEmpty, !rawMiddle.contains("["), !rawMiddle.contains("\n") {
                    let consumed =
                        pat.open.count
                        + afterOpen.distance(from: afterOpen.startIndex, to: closeRange.upperBound)
                    return (
                        EdgeOp(label: cleanLabel(rawMiddle), style: pat.style, arrow: pat.arrow),
                        start + consumed
                    )
                }
            }
        }
        return nil
    }

    private static func splitAmpersandNodes(_ raw: String) -> [String] {
        var out: [String] = []
        let chars = Array(raw)
        var quote: Character?
        var depth = 0
        var start = 0
        for i in chars.indices {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
                continue
            }
            if c == "\"" {
                quote = c
                continue
            }
            if c == "[" || c == "(" || c == "{" {
                depth += 1
                continue
            }
            if c == "]" || c == ")" || c == "}" {
                depth = max(0, depth - 1)
                continue
            }
            if c == "&", depth == 0 {
                let piece = String(chars[start..<i]).trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { out.append(piece) }
                start = i + 1
            }
        }
        let tail = String(chars[start..<chars.count]).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    private static func parseNodeToken(
        _ raw: String
    ) -> (id: String, label: String?, shape: MermaidNodeShape?)? {
        var token = raw.trimmingCharacters(in: .whitespaces)
        // Strip Mermaid `:::className` suffix if present.
        if let classRange = token.range(of: ":::") {
            token = String(token[..<classRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard !token.isEmpty else { return nil }

        let delimiters: [(open: String, close: String, shape: MermaidNodeShape)] = [
            ("([", "])", .stadium),
            ("[(", ")]", .cylinder),
            ("((", "))", .circle),
            ("{{", "}}", .hexagon),
            ("[[", "]]", .rectangle),
            ("[", "]", .rectangle),
            ("(", ")", .rounded),
            ("{", "}", .diamond),
        ]

        for delim in delimiters {
            if let openRange = token.range(of: delim.open),
                token.hasSuffix(delim.close),
                openRange.lowerBound > token.startIndex
            {
                let idPart = String(token[..<openRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                guard isValidNodeID(idPart) else { continue }
                let contentStart = openRange.upperBound
                let contentEnd = token.index(token.endIndex, offsetBy: -delim.close.count)
                guard contentStart <= contentEnd else { continue }
                let inner = cleanLabel(String(token[contentStart..<contentEnd]))
                return (idPart, inner.isEmpty ? idPart : inner, delim.shape)
            }
        }

        guard isValidNodeID(token) else { return nil }
        return (token, nil, nil)
    }

    private static func parseSubgraphHeader(
        _ rest: String, index: Int
    ) -> (id: String, title: String) {
        if rest.isEmpty { return ("subgraph_\(index)", "Group \(index)") }
        if rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 {
            let title = cleanLabel(rest)
            return ("subgraph_\(index)", title)
        }
        if let openBracket = rest.firstIndex(of: "["), rest.hasSuffix("]") {
            let id = String(rest[..<openBracket]).trimmingCharacters(in: .whitespaces)
            let title = cleanLabel(
                String(rest[rest.index(after: openBracket)..<rest.index(before: rest.endIndex)]))
            return (id.isEmpty ? "subgraph_\(index)" : id, title.isEmpty ? id : title)
        }
        return (rest, cleanLabel(rest))
    }

    // MARK: - State Diagram Parser

    private static func parseStateDiagram(_ rawLines: [String]) -> MermaidDiagram? {
        var nodeOrder: [String] = []
        var nodesByID: [String: MermaidFlowNode] = [:]
        var edges: [MermaidFlowEdge] = []
        var terminalCounter = 0

        func ensureState(_ rawToken: String, isSource: Bool) -> String? {
            let trimmed = rawToken.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            if trimmed == "[*]" {
                terminalCounter += 1
                let id = isSource ? "__start_\(terminalCounter)" : "__end_\(terminalCounter)"
                if nodeOrder.count < maximumNodes {
                    nodeOrder.append(id)
                    nodesByID[id] = MermaidFlowNode(id: id, label: "", shape: .stateTerminal)
                }
                return id
            }
            let cleaned = cleanLabel(trimmed)
            if nodesByID[cleaned] == nil, nodeOrder.count < maximumNodes {
                nodeOrder.append(cleaned)
                nodesByID[cleaned] = MermaidFlowNode(id: cleaned, label: cleaned, shape: .rounded)
            }
            return nodesByID[cleaned] != nil ? cleaned : nil
        }

        for rawLine in rawLines {
            let line = stripInlineComment(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line != "{", line != "}", line.lowercased() != "end" else { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("direction ") || lower.hasPrefix("note ") { continue }

            // `state "Display Name" as StateID`
            if lower.hasPrefix("state ") {
                let rest = String(line.dropFirst("state ".count)).trimmingCharacters(in: .whitespaces)
                if let asRange = rest.range(of: " as ", options: .caseInsensitive) {
                    let display = cleanLabel(String(rest[..<asRange.lowerBound]))
                    let stateID = String(rest[asRange.upperBound...])
                        .trimmingCharacters(
                            in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "{")))
                    if !stateID.isEmpty, nodeOrder.count < maximumNodes {
                        if nodesByID[stateID] == nil { nodeOrder.append(stateID) }
                        nodesByID[stateID] = MermaidFlowNode(
                            id: stateID, label: display.isEmpty ? stateID : display, shape: .rounded)
                    }
                }
                continue
            }

            if let arrowRange = line.range(of: "-->") {
                let lhs = String(line[..<arrowRange.lowerBound])
                let rhsAndLabel = String(line[arrowRange.upperBound...])
                let rhs: String
                let label: String?
                if let colon = rhsAndLabel.firstIndex(of: ":") {
                    rhs = String(rhsAndLabel[..<colon])
                    let l = cleanLabel(String(rhsAndLabel[rhsAndLabel.index(after: colon)...]))
                    label = l.isEmpty ? nil : l
                } else {
                    rhs = rhsAndLabel
                    label = nil
                }
                if let fromID = ensureState(lhs, isSource: true),
                    let toID = ensureState(rhs, isSource: false),
                    edges.count < maximumEdges
                {
                    edges.append(MermaidFlowEdge(fromID: fromID, toID: toID, label: label))
                }
            } else if let colon = line.firstIndex(of: ":") {
                let stateID = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let desc = cleanLabel(String(line[line.index(after: colon)...]))
                if isValidNodeID(stateID), !desc.isEmpty, nodeOrder.count < maximumNodes {
                    if nodesByID[stateID] == nil { nodeOrder.append(stateID) }
                    nodesByID[stateID] = MermaidFlowNode(
                        id: stateID, label: "\(stateID)\n\(desc)", shape: .rounded)
                }
            }
        }

        let nodes = nodeOrder.compactMap { nodesByID[$0] }
        guard !nodes.isEmpty else { return nil }
        return .flowchart(MermaidFlowGraph(direction: .topToBottom, nodes: nodes, edges: edges))
    }

    // MARK: - Sequence Diagram Parser

    private static func parseSequence(_ rawLines: [String]) -> MermaidDiagram? {
        var participantOrder: [String] = []
        var participantsByID: [String: MermaidParticipant] = [:]
        var events: [MermaidSequenceEvent] = []

        func ensureParticipant(_ id: String, label: String? = nil, isActor: Bool = false) {
            let cleanID = id.trimmingCharacters(in: .whitespaces)
            guard !cleanID.isEmpty else { return }
            if let existing = participantsByID[cleanID] {
                if let label, !label.isEmpty {
                    participantsByID[cleanID] = MermaidParticipant(
                        id: cleanID, label: cleanLabel(label), isActor: existing.isActor || isActor)
                }
            } else if participantOrder.count < maximumNodes {
                participantOrder.append(cleanID)
                participantsByID[cleanID] = MermaidParticipant(
                    id: cleanID, label: cleanLabel(label ?? cleanID), isActor: isActor)
            }
        }

        let arrows: [(token: String, dotted: Bool, open: Bool)] = [
            ("-->>", true, false),
            ("->>", false, false),
            ("--)", true, true),
            ("-)", false, true),
            ("-->", true, true),
            ("->", false, true),
            ("--x", true, false),
            ("-x", false, false),
        ]

        for rawLine in rawLines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("autonumber") || lower.hasPrefix("activate ")
                || lower.hasPrefix("deactivate ")
            {
                continue
            }

            if lower.hasPrefix("participant ") || lower.hasPrefix("actor ") {
                let isActor = lower.hasPrefix("actor ")
                let rest = String(line.dropFirst(isActor ? 6 : 12)).trimmingCharacters(in: .whitespaces)
                if let asRange = rest.range(of: " as ", options: .caseInsensitive) {
                    let id = String(rest[..<asRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let alias = String(rest[asRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    ensureParticipant(id, label: alias, isActor: isActor)
                } else {
                    ensureParticipant(rest, isActor: isActor)
                }
                continue
            }

            if lower.hasPrefix("note ") {
                let rest = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if let colon = rest.firstIndex(of: ":") {
                    let placement = String(rest[..<colon]).trimmingCharacters(in: .whitespaces)
                    let noteText = cleanLabel(String(rest[rest.index(after: colon)...]))
                    let targetsRaw: String
                    if let overRange = placement.range(of: "over ", options: .caseInsensitive) {
                        targetsRaw = String(placement[overRange.upperBound...])
                    } else if let ofRange = placement.range(of: "of ", options: .caseInsensitive) {
                        targetsRaw = String(placement[ofRange.upperBound...])
                    } else {
                        targetsRaw = placement
                    }
                    let ids = targetsRaw.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    for id in ids { ensureParticipant(id) }
                    if !ids.isEmpty, events.count < maximumSequenceEvents {
                        events.append(.note(participantIDs: ids, text: noteText))
                    }
                }
                continue
            }

            for blockKeyword in ["loop ", "alt ", "opt ", "par ", "critical "]
            where lower.hasPrefix(blockKeyword) {
                let kind = blockKeyword.trimmingCharacters(in: .whitespaces).uppercased()
                let label = cleanLabel(String(line.dropFirst(blockKeyword.count)))
                if events.count < maximumSequenceEvents {
                    events.append(.blockStart(kind: kind, label: label))
                }
            }
            if ["loop ", "alt ", "opt ", "par ", "critical "].contains(where: { lower.hasPrefix($0) }) {
                continue
            }
            if lower == "else" || lower.hasPrefix("else ") || lower.hasPrefix("and ") {
                let prefixLen = lower.hasPrefix("and ") ? 4 : min(line.count, 4)
                let label = cleanLabel(String(line.dropFirst(prefixLen)))
                if events.count < maximumSequenceEvents {
                    events.append(.blockElse(label: label))
                }
                continue
            }
            if lower == "end" {
                if events.count < maximumSequenceEvents {
                    events.append(.blockEnd)
                }
                continue
            }

            // Message line `A->>B: Text`
            for arrow in arrows {
                if let range = line.range(of: arrow.token) {
                    let fromRaw = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    var afterArrow = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    let toRaw: String
                    let msgLabel: String
                    if let colon = afterArrow.firstIndex(of: ":") {
                        var recipient = String(afterArrow[..<colon]).trimmingCharacters(in: .whitespaces)
                        if recipient.hasSuffix("+") || recipient.hasSuffix("-") {
                            recipient.removeLast()
                        }
                        toRaw = recipient.trimmingCharacters(in: .whitespaces)
                        msgLabel = cleanLabel(String(afterArrow[afterArrow.index(after: colon)...]))
                    } else {
                        if afterArrow.hasSuffix("+") || afterArrow.hasSuffix("-") {
                            afterArrow.removeLast()
                        }
                        toRaw = afterArrow.trimmingCharacters(in: .whitespaces)
                        msgLabel = ""
                    }
                    if !fromRaw.isEmpty, !toRaw.isEmpty, events.count < maximumSequenceEvents {
                        ensureParticipant(fromRaw)
                        ensureParticipant(toRaw)
                        events.append(
                            .message(
                                fromID: fromRaw, toID: toRaw, label: msgLabel,
                                dotted: arrow.dotted, openArrow: arrow.open))
                    }
                    break
                }
            }
        }

        let ordered = participantOrder.compactMap { participantsByID[$0] }
        guard !ordered.isEmpty, !events.isEmpty else { return nil }
        return .sequence(MermaidSequenceDiagram(participants: ordered, events: events))
    }

    // MARK: - Helpers

    private static func expandSemicolonStatements(_ lines: [String]) -> [String] {
        var out: [String] = []
        for line in lines {
            var quote: Character?
            var start = line.startIndex
            var idx = line.startIndex
            while idx < line.endIndex {
                let c = line[idx]
                if let q = quote {
                    if c == q { quote = nil }
                } else if c == "\"" {
                    quote = c
                } else if c == ";" {
                    let part = String(line[start..<idx]).trimmingCharacters(in: .whitespaces)
                    if !part.isEmpty { out.append(part) }
                    start = line.index(after: idx)
                }
                idx = line.index(after: idx)
            }
            let tail = String(line[start..<line.endIndex]).trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { out.append(tail) }
        }
        return out
    }

    private static func stripInlineComment(_ line: String) -> String {
        var quote: Character?
        let chars = Array(line)
        for i in 0..<chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" {
                quote = c
            } else if c == "%", i + 1 < chars.count, chars[i + 1] == "%" {
                return String(chars[..<i])
            }
        }
        return line
    }

    private static func isValidNodeID(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 80 else { return false }
        let forbidden: Set<Character> = ["[", "]", "(", ")", "{", "}", "\"", "|", ";"]
        return !token.contains(where: { $0.isWhitespace || forbidden.contains($0) })
    }

    private static func cleanLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
            s = String(s.dropFirst().dropLast())
        }
        return
            s
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "#quot;", with: "\"")
            .trimmingCharacters(in: .whitespaces)
    }
}
