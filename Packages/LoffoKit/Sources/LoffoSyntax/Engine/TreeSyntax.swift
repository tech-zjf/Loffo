import Dispatch
import Foundation
import LoffoDomain
import LoffoProcessing
import OSLog
import TreeSitter

/// One actor owns the parser and its editable tree. No C objects escape this boundary.
public actor TreeSyntax: SyntaxProviding {
    nonisolated private let syntaxExecutor: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        syntaxExecutor.asUnownedSerialExecutor()
    }

    private struct ParseInput {
        let bytes: UnsafePointer<CChar>?
        let count: Int
        let deadline: UInt64
    }

    struct PendingSpan {
        let startByte: Int
        let endByte: Int
        let kind: SyntaxKind
    }

    private let storage = ParserStorage()
    private var previous: TextSnapshot?
    var retainedSnapshot: TextSnapshot? { previous }
    var retainedQueryCount: Int { storage.queryCount }
    private var previousGrammar: SyntaxGrammar?
    private var cacheGeneration: UInt64 = 0
    private let admission: WorkAdmission
    fileprivate static let spanLimit = 120_000
    public init(admission: WorkAdmission = WorkAdmission()) {
        self.admission = admission
        syntaxExecutor = DispatchSerialQueue(
            label: "app.loffo.syntax.\(UUID().uuidString)", qos: .userInitiated)
    }

    public func discardCachedTree() {
        cacheGeneration &+= 1
        discardTree()
    }

    #if DEBUG
        public var diagnosticHasCachedTree: Bool { previous != nil }
        public var diagnosticRunsOnDedicatedExecutor: Bool {
            dispatchPrecondition(condition: .onQueue(syntaxExecutor))
            return !Thread.isMainThread
        }
    #endif

    public func highlights(for snapshot: TextSnapshot) async -> [SyntaxSpan] {
        await highlightsWithStatus(for: snapshot).spans
    }

    public func highlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights {
        await highlightsWithStatus(for: snapshot, retainingTree: true)
    }

    public func transientHighlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights {
        await highlightsWithStatus(for: snapshot, retainingTree: false)
    }

    private func highlightsWithStatus(for snapshot: TextSnapshot, retainingTree: Bool) async
        -> SyntaxHighlights
    {
        let generation = cacheGeneration
        let cost = snapshot.byteCount * 12 + Self.spanLimit * 48
        let permit: WorkPermit
        do { permit = try await admission.acquire(bytes: cost) } catch {
            if !retainingTree { discardTree() }
            return SyntaxHighlights(spans: [], isLimited: true)
        }
        let spans = compute(snapshot, retainingTree: retainingTree && generation == cacheGeneration)
        await permit.release()
        return spans
    }

    private func compute(_ snapshot: TextSnapshot, retainingTree: Bool) -> SyntaxHighlights {
        let signposter = OSSignposter(subsystem: "app.loffo", category: "Syntax")
        let interval = signposter.beginInterval("syntaxComputed")
        defer { signposter.endInterval("syntaxComputed", interval) }
        defer { if !retainingTree { discardTree() } }
        guard !Task.isCancelled else { return SyntaxHighlights(spans: [], isLimited: true) }
        if let lexical = LexicalSyntax.Language.forFile(snapshot.url) {
            discardTree()
            let bytes = Array(snapshot.text.utf8)
            let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
            let scanned = LexicalSyntax.scan(
                bytes: bytes, language: lexical, spanLimit: Self.spanLimit, deadline: deadline)
            guard let spans = Self.utf16Spans(in: snapshot.text, pending: scanned.spans) else {
                return SyntaxHighlights(spans: [], isLimited: true)
            }
            return SyntaxHighlights(spans: spans, isLimited: scanned.isLimited)
        }
        guard let grammar = SyntaxGrammar.forFile(snapshot.url) else {
            discardTree()
            return SyntaxHighlights(spans: [], isLimited: false)
        }
        guard let parser = storage.parser else { return SyntaxHighlights(spans: [], isLimited: true) }
        ts_parser_reset(parser)
        let language = grammar.language
        guard ts_parser_set_language(parser, language) else {
            return SyntaxHighlights(spans: [], isLimited: true)
        }
        let bytes = Array(snapshot.text.utf8)
        let priorTree = storage.tree
        let canReuseTrees = previous?.url == snapshot.url && previousGrammar == grammar && priorTree != nil
        if let previous, previous.url == snapshot.url, previousGrammar == grammar,
            let tree = priorTree
        {
            var edit = Self.edit(from: Array(previous.text.utf8), to: bytes)
            ts_tree_edit(tree, &edit)
        } else {
            storage.clearTree()
        }
        let reusableTree = canReuseTrees ? priorTree : nil
        let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        let tree = Self.parse(bytes, with: parser, oldTree: reusableTree, deadline: deadline)
        TreeOwnership.finishParse(
            tree, replacing: reusableTree, storedTree: &storage.tree)
        guard let tree else {
            previous = nil
            storage.clearTree()
            ts_parser_reset(parser)
            return SyntaxHighlights(spans: [], isLimited: true)
        }
        storage.tree = tree
        previous = snapshot
        previousGrammar = grammar
        guard let query = storage.query(for: grammar) else {
            return SyntaxHighlights(spans: [], isLimited: true)
        }
        let cursor = storage.queryCursor
        guard let cursor else { return SyntaxHighlights(spans: [], isLimited: true) }
        var pending: [PendingSpan] = []
        var capturedCount = 0
        var isLimited = Self.appendCaptures(
            query: query, cursor: cursor, tree: tree, grammar: grammar, bytes: bytes,
            pending: &pending, capturedCount: &capturedCount, deadline: grammar == .vue ? deadline : nil)
        if grammar == .vue && !isLimited {
            isLimited = Self.appendVueCaptures(
                bytes: bytes, tree: tree, parser: parser, cursor: cursor, deadline: deadline,
                pending: &pending, capturedCount: &capturedCount)
        }
        pending.sort(by: Self.pendingSpanComesBefore)
        var nonOverlapping: [PendingSpan] = []
        nonOverlapping.reserveCapacity(pending.count)
        for span in pending where nonOverlapping.last.map({ span.startByte >= $0.endByte }) ?? true {
            nonOverlapping.append(span)
        }
        guard let spans = Self.utf16Spans(in: snapshot.text, pending: nonOverlapping) else {
            return SyntaxHighlights(spans: [], isLimited: true)
        }
        return SyntaxHighlights(spans: spans, isLimited: isLimited)
    }

    static func pendingSpanComesBefore(_ lhs: PendingSpan, _ rhs: PendingSpan) -> Bool {
        if lhs.startByte != rhs.startByte { return lhs.startByte < rhs.startByte }
        if lhs.endByte != rhs.endByte { return lhs.endByte > rhs.endByte }
        if lhs.kind == .property, rhs.kind != .property { return true }
        if rhs.kind == .property { return false }
        return false
    }

    private func discardTree() {
        storage.clearTree()
        storage.clearQuery()
        previous = nil
        previousGrammar = nil
    }

    private static func kind(capture: String, node: TSNode, grammar: SyntaxGrammar) -> SyntaxKind? {
        if capture == "property" || capture == "string.special.key" {
            switch grammar {
            case .json, .go, .yaml, .toml, .html, .css, .scss, .less, .vue, .tsx: return .property
            default: return nil
            }
        }
        if capture == "constant" || capture.hasPrefix("constant.") {
            // Older upstream queries include predicates the raw C cursor does not evaluate.
            switch grammar {
            case .json, .go, .yaml, .toml, .html, .php: return .constant
            default: return nil
            }
        }
        switch capture {
        case "heading": return .heading
        case "markup": return .markup
        case "link": return .link
        case "code": return .code
        default: break
        }
        if capture == "identifier", grammar == .typescript || grammar == .tsx {
            if isParameterBinding(node) { return .parameter }
            let parent = ts_node_parent(node)
            guard !ts_node_is_null(parent) else { return nil }
            switch String(cString: ts_node_type(parent)) {
            case "call_expression"
            where ts_node_eq(
                node, ts_node_child_by_field_name(parent, "function", 8)):
                return .functionCall
            case "new_expression"
            where ts_node_eq(
                node, ts_node_child_by_field_name(parent, "constructor", 11)):
                return .constructor
            default:
                return nil
            }
        }
        if capture == "keyword" || capture.hasPrefix("keyword.") { return .keyword }
        if capture == "type" || capture.hasPrefix("type.") { return .type }
        if capture == "string" || capture.hasPrefix("string.") { return .string }
        if capture == "comment" || capture.hasPrefix("comment.") { return .comment }
        if capture == "number" || capture.hasPrefix("number.") { return .number }
        if capture == "function.call" || capture == "function.method" { return .functionCall }
        if capture == "constructor" { return .constructor }
        if capture == "variable.parameter" { return .parameter }
        return nil
    }

    /// Follow binding fields only; defaults, computed keys and local destructuring are expressions.
    private static func isParameterBinding(_ node: TSNode) -> Bool {
        var child = node
        while true {
            let parent = ts_node_parent(child)
            guard !ts_node_is_null(parent) else { return false }
            switch String(cString: ts_node_type(parent)) {
            case "required_parameter", "optional_parameter":
                return ts_node_eq(child, ts_node_child_by_field_name(parent, "pattern", 7))
                    || ts_node_eq(child, ts_node_child_by_field_name(parent, "name", 4))
            case "arrow_function":
                return ts_node_eq(child, ts_node_child_by_field_name(parent, "parameter", 9))
            case "pair_pattern":
                guard ts_node_eq(child, ts_node_child_by_field_name(parent, "value", 5)) else { return false }
            case "assignment_pattern", "object_assignment_pattern":
                guard ts_node_eq(child, ts_node_child_by_field_name(parent, "left", 4)) else { return false }
            case "array_pattern", "object_pattern", "rest_pattern":
                break
            default:
                return false
            }
            child = parent
        }
    }

    private static func isImportPath(_ node: TSNode) -> Bool {
        let parent = ts_node_parent(node)
        return !ts_node_is_null(parent) && String(cString: ts_node_type(parent)) == "import_statement"
    }

    static func parse(
        _ bytes: [UInt8], with parser: OpaquePointer, oldTree: OpaquePointer?, deadline: UInt64
    ) -> OpaquePointer? {
        bytes.withUnsafeBytes { raw in
            var input = ParseInput(
                bytes: raw.baseAddress?.assumingMemoryBound(to: CChar.self), count: bytes.count,
                deadline: deadline)
            return withUnsafeMutablePointer(to: &input) { context in
                let source = TSInput(
                    payload: context,
                    read: { payload, offset, _, length in
                        guard let payload, let length else { return nil }
                        let input = payload.assumingMemoryBound(to: ParseInput.self).pointee
                        let index = Int(offset)
                        guard index < input.count, let bytes = input.bytes else {
                            length.pointee = 0
                            return nil
                        }
                        length.pointee = UInt32(input.count - index)
                        return bytes.advanced(by: index)
                    },
                    encoding: TSInputEncodingUTF8, decode: nil)
                let options = TSParseOptions(
                    payload: context,
                    progress_callback: { state in
                        guard let payload = state?.pointee.payload else { return true }
                        let deadline = payload.assumingMemoryBound(to: ParseInput.self).pointee.deadline
                        return Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadline
                    })
                return ts_parser_parse_with_options(parser, oldTree, source, options)
            }
        }
    }

    private static func appendCaptures(
        query: OpaquePointer, cursor: OpaquePointer, tree: OpaquePointer,
        grammar: SyntaxGrammar, bytes: [UInt8], pending: inout [PendingSpan],
        capturedCount: inout Int, deadline: UInt64? = nil, within range: Range<Int>? = nil
    ) -> Bool {
        ts_query_cursor_exec(cursor, query, ts_tree_root_node(tree))
        var match = TSQueryMatch()
        var captureIndex: UInt32 = 0
        var limited = false
        while ts_query_cursor_next_capture(cursor, &match, &captureIndex) {
            guard !Task.isCancelled else { return true }
            capturedCount += 1
            if let deadline, capturedCount.isMultiple(of: 256),
                DispatchTime.now().uptimeNanoseconds >= deadline
            {
                return true
            }
            guard capturedCount <= spanLimit else {
                limited = true
                break
            }
            guard let captures = match.captures else { return true }
            let capture = captures[Int(captureIndex)]
            var captureNameLength: UInt32 = 0
            guard
                let captureName = ts_query_capture_name_for_id(
                    query, capture.index, &captureNameLength)
            else { continue }
            let nameBytes = UnsafeBufferPointer(
                start: UnsafeRawPointer(captureName).assumingMemoryBound(to: UInt8.self),
                count: Int(captureNameLength))
            let name = String(decoding: nameBytes, as: UTF8.self)
            guard let kind = Self.kind(capture: name, node: capture.node, grammar: grammar) else {
                continue
            }
            let start = Int(ts_node_start_byte(capture.node))
            let end = Int(ts_node_end_byte(capture.node))
            guard start < end, end <= bytes.count,
                range.map({ start >= $0.lowerBound && end <= $0.upperBound }) ?? true
            else { continue }
            if kind == .string, Self.isImportPath(capture.node) {
                pending.append(PendingSpan(startByte: start, endByte: end, kind: .importPath))
            } else {
                pending.append(PendingSpan(startByte: start, endByte: end, kind: kind))
            }
        }
        return limited || ts_query_cursor_did_exceed_match_limit(cursor)
    }

    private static func appendVueCaptures(
        bytes: [UInt8], tree: OpaquePointer, parser: OpaquePointer, cursor: OpaquePointer, deadline: UInt64,
        pending: inout [PendingSpan], capturedCount: inout Int
    ) -> Bool {
        let result = VueSyntax.regions(in: tree, bytes: bytes, deadline: deadline)
        var isLimited = result.isLimited
        // Child ranges parse the original buffer. Only the outer tree and query remain cached.
        defer {
            _ = ts_parser_set_included_ranges(parser, nil, 0)
            ts_parser_reset(parser)
        }
        let byGrammar = Dictionary(grouping: result.regions, by: \.grammar)
        var handled: Set<SyntaxGrammar> = []
        for outer in result.regions where handled.insert(outer.grammar).inserted {
            guard let regions = byGrammar[outer.grammar],
                let query = ParserStorage.makeQuery(for: outer.grammar)
            else {
                isLimited = true
                continue
            }
            defer { ts_query_delete(query) }
            guard ts_parser_set_language(parser, outer.grammar.language) else {
                isLimited = true
                continue
            }
            for region in regions {
                guard !Task.isCancelled, DispatchTime.now().uptimeNanoseconds < deadline else { return true }
                ts_parser_reset(parser)
                var range = region.range
                guard ts_parser_set_included_ranges(parser, &range, 1),
                    let child = Self.parse(bytes, with: parser, oldTree: nil, deadline: deadline)
                else {
                    isLimited = true
                    continue
                }
                defer { ts_tree_delete(child) }
                let bounds = Int(range.start_byte)..<Int(range.end_byte)
                if Self.appendCaptures(
                    query: query, cursor: cursor, tree: child, grammar: region.grammar, bytes: bytes,
                    pending: &pending, capturedCount: &capturedCount, deadline: deadline, within: bounds)
                {
                    return true
                }
            }
        }
        return isLimited
    }

    /// Convert only the syntax ranges Tree-sitter emitted. A byte-sized offset table costs 4× the
    /// source size even for ASCII; walking scalar boundaries once keeps this temporary O(spans).
    private static func utf16Spans(in text: String, pending: [PendingSpan]) -> [SyntaxSpan]? {
        var scalars = text.unicodeScalars.makeIterator()
        var byteOffset = 0
        var utf16Offset = 0
        var scalarCount = 0
        var result: [SyntaxSpan] = []
        result.reserveCapacity(pending.count)
        for span in pending {
            guard span.startByte >= byteOffset, span.endByte >= span.startByte else { return nil }
            while byteOffset < span.startByte {
                guard let scalar = scalars.next() else { return nil }
                scalarCount += 1
                if scalarCount.isMultiple(of: 4_096), Task.isCancelled { return nil }
                byteOffset += scalar.utf8.count
                utf16Offset += scalar.utf16.count
            }
            let start = utf16Offset
            while byteOffset < span.endByte {
                guard let scalar = scalars.next() else { return nil }
                scalarCount += 1
                if scalarCount.isMultiple(of: 4_096), Task.isCancelled { return nil }
                byteOffset += scalar.utf8.count
                utf16Offset += scalar.utf16.count
            }
            guard byteOffset == span.endByte else { return nil }
            result.append(
                SyntaxSpan(range: NSRange(location: start, length: utf16Offset - start), kind: span.kind))
        }
        return result
    }

    static func edit(from old: [UInt8], to new: [UInt8]) -> TSInputEdit {
        var prefix = 0
        var suffix = 0
        var startPoint = TSPoint(row: 0, column: 0)
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] {
            if old[prefix] == 10 {
                startPoint.row += 1
                startPoint.column = 0
            } else {
                startPoint.column += 1
            }
            prefix += 1
        }
        // A tree edit must start/end on UTF-8 scalar boundaries, including emoji.
        while prefix > 0, prefix < old.count, old[prefix] & 0xC0 == 0x80 {
            prefix -= 1
            startPoint.column -= 1
        }
        while suffix < min(old.count, new.count) - prefix,
            old[old.count - suffix - 1] == new[new.count - suffix - 1]
        { suffix += 1 }
        while suffix > 0, old[old.count - suffix] & 0xC0 == 0x80 { suffix -= 1 }
        func advanced(_ initial: TSPoint, through bytes: ArraySlice<UInt8>) -> TSPoint {
            var point = initial
            for byte in bytes {
                if byte == 10 {
                    point.row += 1
                    point.column = 0
                } else {
                    point.column += 1
                }
            }
            return point
        }
        let oldEnd = old.count - suffix
        let newEnd = new.count - suffix
        return TSInputEdit(
            start_byte: UInt32(prefix), old_end_byte: UInt32(old.count - suffix),
            new_end_byte: UInt32(newEnd), start_point: startPoint,
            old_end_point: advanced(startPoint, through: old[prefix..<oldEnd]),
            new_end_point: advanced(startPoint, through: new[prefix..<newEnd]))
    }
}

/// Transfers parser-tree ownership after an incremental parse. The old tree stays stored while
/// Tree-sitter reads it; detach it before deletion so a cancelled parse cannot make clearTree free
/// the same pointer again.
enum TreeOwnership {
    static func finishParse(
        _ parsedTree: OpaquePointer?, replacing oldTree: OpaquePointer?,
        storedTree: inout OpaquePointer?,
        deleteTree: (OpaquePointer) -> Void = {
            ts_tree_delete($0)
        }
    ) {
        if let oldTree {
            if storedTree == oldTree { storedTree = nil }
            deleteTree(oldTree)
        }
        storedTree = parsedTree
    }
}

private final class ParserStorage {
    private static let resources = LoffoPackageResources.bundle(
        named: "LoffoKit_LoffoSyntax", swiftPM: .module)
    let parser = ts_parser_new()
    let queryCursor = ts_query_cursor_new()
    var tree: OpaquePointer?
    private var queryGrammar: SyntaxGrammar?
    private var query: OpaquePointer?

    init() {
        if let queryCursor { ts_query_cursor_set_match_limit(queryCursor, UInt32(TreeSyntax.spanLimit)) }
    }

    func query(for grammar: SyntaxGrammar) -> OpaquePointer? {
        if queryGrammar == grammar { return query }
        clearQuery()
        query = Self.makeQuery(for: grammar)
        queryGrammar = query == nil ? nil : grammar
        return query
    }

    private static let logger = Logger(subsystem: "app.loffo", category: "Syntax")

    static func makeQuery(for grammar: SyntaxGrammar) -> OpaquePointer? {
        guard let language = grammar.language else { return nil }
        var source = ""
        for resource in grammar.queryResources {
            guard let url = Self.resources.url(forResource: resource, withExtension: "scm") else {
                logger.warning("Missing bundled syntax query resource: \(resource, privacy: .public)")
                return nil
            }
            do {
                source += try String(contentsOf: url, encoding: .utf8) + "\n"
            } catch {
                logger.warning(
                    "Failed to load syntax query \(resource, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                return nil
            }
        }
        guard source.utf8.count <= Int(UInt32.max) else { return nil }
        var errorOffset: UInt32 = 0
        var errorType = TSQueryErrorNone
        return source.withCString {
            ts_query_new(language, $0, UInt32(source.utf8.count), &errorOffset, &errorType)
        }
    }

    var queryCount: Int { query == nil ? 0 : 1 }

    func clearQuery() {
        if let query { ts_query_delete(query) }
        query = nil
        queryGrammar = nil
    }

    func clearTree() {
        if let tree { ts_tree_delete(tree) }
        tree = nil
    }
    deinit {
        clearTree()
        clearQuery()
        if let queryCursor { ts_query_cursor_delete(queryCursor) }
        if let parser { ts_parser_delete(parser) }
    }
}
