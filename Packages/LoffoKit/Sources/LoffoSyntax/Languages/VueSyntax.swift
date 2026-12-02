import Dispatch
import TreeSitter

struct EmbeddedSyntaxRegion {
    let range: TSRange
    let grammar: SyntaxGrammar
}

/// Walk Vue's outer tree once before parsing any embedded language. Ranges retain the original
/// byte positions and points so child parsers can read the same immutable source buffer.
enum VueSyntax {
    static let maximumRegions = 256

    static func regions(in tree: OpaquePointer, bytes: [UInt8], deadline: UInt64)
        -> (regions: [EmbeddedSyntaxRegion], isLimited: Bool)
    {
        var collector = Collector(bytes: bytes, deadline: deadline)
        collector.collect(ts_tree_root_node(tree))
        return (collector.regions, collector.isLimited)
    }

    private struct Collector {
        let bytes: [UInt8]
        let deadline: UInt64
        var regions: [EmbeddedSyntaxRegion] = []
        var isLimited = false
        private var visited = 0
        private var shouldStop = false

        init(bytes: [UInt8], deadline: UInt64) {
            self.bytes = bytes
            self.deadline = deadline
        }

        mutating func collect(_ component: TSNode) {
            var cursor = ts_tree_cursor_new(component)
            defer { ts_tree_cursor_delete(&cursor) }
            guard ts_tree_cursor_goto_first_child(&cursor) else { return }
            var template: TSNode?
            repeat {
                guard canContinue() else { return }
                let node = ts_tree_cursor_current_node(&cursor)
                switch Self.kind(node) {
                case "script_element":
                    collectBlock(node, defaultLanguage: "js", grammar: Self.scriptGrammar)
                case "style_element":
                    collectBlock(node, defaultLanguage: "css", grammar: Self.styleGrammar)
                case "template_element":
                    let start = Self.child("start_tag", in: node)
                    if template == nil, blockLanguage(start, defaultLanguage: "html") == "html" {
                        template = node
                    } else {
                        isLimited = true
                    }
                default:
                    break
                }
            } while ts_tree_cursor_goto_next_sibling(&cursor)
            // Give primary script and style blocks room even when a large template has many expressions.
            if let template { collectTemplate(template) }
        }

        private mutating func collectTemplate(_ template: TSNode) {
            var cursor = ts_tree_cursor_new(template)
            defer { ts_tree_cursor_delete(&cursor) }
            while canContinue() {
                let node = ts_tree_cursor_current_node(&cursor)
                let kind = Self.kind(node)
                var traverseChildren = false
                switch kind {
                case "script_element", "style_element":
                    break
                case "interpolation":
                    append(Self.child("raw_text", in: node), grammar: .typescript)
                case "directive_attribute":
                    if let argument = Self.child("dynamic_directive_value", in: node) {
                        append(
                            Self.child("dynamic_directive_inner_value", in: argument), grammar: .typescript
                        )
                    }
                    append(Self.attributeValue(node), grammar: .typescript)
                default:
                    traverseChildren = true
                }
                if traverseChildren, ts_tree_cursor_goto_first_child(&cursor) { continue }
                while !ts_tree_cursor_goto_next_sibling(&cursor) {
                    guard ts_tree_cursor_goto_parent(&cursor) else { return }
                }
            }
        }

        private mutating func collectBlock(
            _ node: TSNode, defaultLanguage: String, grammar: (String) -> SyntaxGrammar?
        ) {
            guard let body = Self.child("raw_text", in: node) else { return }
            let start = Self.child("start_tag", in: node)
            guard let language = blockLanguage(start, defaultLanguage: defaultLanguage),
                let grammar = grammar(language)
            else {
                isLimited = true
                return
            }
            append(body, grammar: grammar)
        }

        private mutating func blockLanguage(_ tag: TSNode?, defaultLanguage: String) -> String? {
            guard let tag else { return nil }
            var language: String?
            var cursor = ts_tree_cursor_new(tag)
            defer { ts_tree_cursor_delete(&cursor) }
            guard ts_tree_cursor_goto_first_child(&cursor) else { return defaultLanguage }
            repeat {
                guard canContinue() else { return nil }
                let node = ts_tree_cursor_current_node(&cursor)
                guard Self.kind(node) == "attribute",
                    let name = Self.child("attribute_name", in: node), smallString(name) == "lang"
                else { continue }
                guard language == nil, let value = Self.attributeValue(node),
                    let requested = smallString(value), !requested.isEmpty
                else { return nil }
                language = requested
            } while ts_tree_cursor_goto_next_sibling(&cursor)
            return language ?? defaultLanguage
        }

        private mutating func append(_ node: TSNode?, grammar: SyntaxGrammar) {
            guard let node else { return }
            let start = ts_node_start_byte(node)
            let end = ts_node_end_byte(node)
            guard start < end, Int(end) <= bytes.count else { return }
            guard regions.count < VueSyntax.maximumRegions else {
                shouldStop = true
                isLimited = true
                return
            }
            let range = TSRange(
                start_point: ts_node_start_point(node), end_point: ts_node_end_point(node),
                start_byte: start, end_byte: end)
            regions.append(EmbeddedSyntaxRegion(range: range, grammar: grammar))
        }

        private mutating func canContinue() -> Bool {
            if shouldStop { return false }
            visited += 1
            if visited == 1 || visited.isMultiple(of: 64),
                Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadline
            {
                shouldStop = true
                isLimited = true
            }
            return !shouldStop
        }

        private func smallString(_ node: TSNode) -> String? {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            guard start <= end, end <= bytes.count, end - start <= 16 else { return nil }
            return String(decoding: bytes[start..<end], as: UTF8.self).lowercased()
        }

        private static func attributeValue(_ attribute: TSNode) -> TSNode? {
            if let quoted = child("quoted_attribute_value", in: attribute) {
                return child("attribute_value", in: quoted)
            }
            return child("attribute_value", in: attribute)
        }

        private static func child(_ name: String, in node: TSNode) -> TSNode? {
            for index in 0..<ts_node_named_child_count(node) {
                let child = ts_node_named_child(node, index)
                if kind(child) == name { return child }
            }
            return nil
        }

        private static func kind(_ node: TSNode) -> String {
            String(cString: ts_node_type(node))
        }

        private static func scriptGrammar(_ language: String) -> SyntaxGrammar? {
            switch language {
            case "ts", "typescript": .typescript
            case "js", "javascript", "jsx", "tsx": .tsx
            default: nil
            }
        }

        private static func styleGrammar(_ language: String) -> SyntaxGrammar? {
            switch language {
            case "css": .css
            case "scss": .scss
            case "less": .less
            default: nil
            }
        }
    }
}
