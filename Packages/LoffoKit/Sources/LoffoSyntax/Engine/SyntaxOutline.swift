import Foundation
import LoffoDomain
import TreeSitter

/// Runs only on demand under the outline cache's work admission. No parser or tree escapes the call.
public enum SyntaxOutline {
    private static let symbolLimit = 256

    public static func extract(_ text: String, _ url: URL) throws -> DocumentOutline {
        if let lexical = LexicalSyntax.Language.forFile(url) {
            try Task.checkCancellation()
            return try LexicalSyntax.extractOutline(text, language: lexical)
        }
        guard let grammar = SyntaxGrammar.forFile(url), let kinds = declarationKinds[grammar],
            let language = grammar.language
        else { return .unsupported }
        try Task.checkCancellation()
        guard let parser = ts_parser_new() else {
            throw WorkspaceFailure.unavailable("Outline parser unavailable.")
        }
        defer { ts_parser_delete(parser) }
        guard ts_parser_set_language(parser, language) else {
            throw WorkspaceFailure.unavailable("Outline grammar unavailable.")
        }
        let bytes = Array(text.utf8)
        let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        guard let tree = TreeSyntax.parse(bytes, with: parser, oldTree: nil, deadline: deadline) else {
            try Task.checkCancellation()
            return .declarations([], isPartial: true)
        }
        defer { ts_tree_delete(tree) }
        let types = Set(kinds.map { ts_language_symbol_for_name(language, $0, UInt32($0.utf8.count), true) })
        let root = ts_tree_root_node(tree)
        var cursor = ts_tree_cursor_new(root)
        defer { ts_tree_cursor_delete(&cursor) }
        var symbols: [OutlineSymbol] = []
        var source = SourceLines(bytes: bytes)
        var visited = 0
        while true {
            let node = ts_tree_cursor_current_node(&cursor)
            if types.contains(ts_node_symbol(node)) {
                let name = ts_node_child_by_field_name(node, "name", 4)
                if !ts_node_is_null(name) {
                    if symbols.count == symbolLimit { return .declarations(symbols, isPartial: true) }
                    let offset = Int(ts_node_start_byte(name))
                    let line = source.line(containing: offset)
                    let nameEnd = min(offset + 512, Int(ts_node_end_byte(name)))
                    let nameText = String(decoding: bytes[offset..<nameEnd], as: UTF8.self)
                    symbols.append(
                        OutlineSymbol(
                            id: symbols.count, line: line.number, name: nameText,
                            displayText: line.text))
                }
            }
            visited += 1
            if visited.isMultiple(of: 256) {
                try Task.checkCancellation()
                if DispatchTime.now().uptimeNanoseconds >= deadline {
                    return .declarations(symbols, isPartial: true)
                }
            }
            if ts_tree_cursor_goto_first_child(&cursor) { continue }
            while !ts_tree_cursor_goto_next_sibling(&cursor) {
                guard ts_tree_cursor_goto_parent(&cursor) else {
                    return .declarations(symbols, isPartial: ts_node_has_error(root))
                }
            }
        }
    }

    /// Matches the reader's logical CR/LF/CRLF rows; Tree-sitter's row counter only advances on LF.
    private struct SourceLines {
        let bytes: [UInt8]
        var lineStart = 0
        var index = 0
        var number = 0

        mutating func line(containing offset: Int) -> (number: Int, text: String) {
            while index < offset {
                let byte = bytes[index]
                index += 1
                if byte == 13, index < offset, bytes[index] == 10 { index += 1 }
                if byte == 13 || byte == 10 {
                    number += 1
                    lineStart = index
                }
            }
            var end = lineStart
            while end < bytes.count && bytes[end] != 10 && bytes[end] != 13 { end += 1 }
            let line = String(decoding: bytes[lineStart..<end], as: UTF8.self)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return (number, String(trimmed.prefix(180)))
        }
    }

    private static let declarationKinds: [SyntaxGrammar: [String]] = [
        .swift: [
            "class_declaration", "protocol_declaration", "function_declaration",
            "protocol_function_declaration", "typealias_declaration",
        ],
        .rust: [
            "function_item", "function_signature_item", "struct_item", "enum_item", "trait_item", "type_item",
            "mod_item",
        ],
        .python: ["class_definition", "function_definition"],
        .go: ["function_declaration", "method_declaration", "type_spec", "type_alias"],
        .java: [
            "class_declaration", "interface_declaration", "enum_declaration", "record_declaration",
            "method_declaration", "constructor_declaration",
        ],
        .typescript: javascriptKinds, .tsx: javascriptKinds,
        .php: [
            "class_declaration", "interface_declaration", "trait_declaration", "enum_declaration",
            "method_declaration", "function_definition",
        ],
    ]

    private static let javascriptKinds = [
        "class_declaration", "abstract_class_declaration", "interface_declaration", "enum_declaration",
        "function_declaration", "generator_function_declaration", "method_definition",
        "type_alias_declaration",
    ]
}
