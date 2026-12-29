import Dispatch
import Foundation
import LoffoDomain

/// Zero-bloat bounded lexical syntax scanner for high-frequency languages whose generated C
/// parser tables would otherwise add 5+ MiB to the app binary. Emits UTF-8 byte spans that
/// pass through `TreeSyntax.utf16Spans` for scalar-accurate UTF-16 editor projection.
enum LexicalSyntax {
    enum Language: Sendable, Equatable {
        case shell
        case dockerfile
        case sql
        case cFamily
        case kotlin

        static func forFile(_ url: URL) -> Self? {
            let base = url.lastPathComponent.lowercased()
            if base == "dockerfile" || base == "containerfile"
                || base.hasPrefix("dockerfile.") || base.hasPrefix("containerfile.")
            {
                return .dockerfile
            }
            if [
                ".bashrc", ".zshrc", ".zprofile", ".bash_profile", ".profile", ".zshenv",
                ".env", ".env.local", ".env.example", ".env.development", ".env.production",
            ].contains(base) {
                return .shell
            }
            switch url.pathExtension.lowercased() {
            case "sh", "bash", "zsh", "ksh", "env":
                return .shell
            case "dockerfile":
                return .dockerfile
            case "sql", "psql", "ddl":
                return .sql
            case "c", "h", "cc", "cpp", "cxx", "c++", "hpp", "hh", "hxx", "h++", "ipp", "inl", "m", "mm":
                return .cFamily
            case "kt", "kts":
                return .kotlin
            default:
                return nil
            }
        }
    }

    static func scan(
        bytes: [UInt8], language: Language, spanLimit: Int, deadline: UInt64
    ) -> (spans: [TreeSyntax.PendingSpan], isLimited: Bool) {
        var spans: [TreeSyntax.PendingSpan] = []
        let count = bytes.count
        var i = 0
        var step = 0
        var atLineStart = true
        var sawDockerfileInstructionOnLine = false

        func append(_ start: Int, _ end: Int, _ kind: SyntaxKind) -> Bool {
            guard start < end, end <= count else { return true }
            if spans.count >= spanLimit { return false }
            spans.append(TreeSyntax.PendingSpan(startByte: start, endByte: end, kind: kind))
            return true
        }

        while i < count {
            step += 1
            if step.isMultiple(of: 1024) {
                if Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadline {
                    return (spans, true)
                }
            }
            let b = bytes[i]

            if b == 0x0A || b == 0x0D {
                atLineStart = true
                sawDockerfileInstructionOnLine = false
                i += 1
                continue
            }
            if b == 0x20 || b == 0x09 {
                i += 1
                continue
            }

            // 1. Line & block comments
            if language == .shell || language == .dockerfile, b == 0x23 {  // '#'
                // In shell, `#` starts a comment when at line start or preceded by whitespace/delimiter.
                let prev = i > 0 ? bytes[i - 1] : 0x0A
                if atLineStart || prev == 0x20 || prev == 0x09 || prev == 0x3B || prev == 0x28 {
                    let start = i
                    while i < count, bytes[i] != 0x0A, bytes[i] != 0x0D { i += 1 }
                    if !append(start, i, .comment) { return (spans, true) }
                    continue
                }
            }

            if language == .sql, b == 0x2D, i + 1 < count, bytes[i + 1] == 0x2D {  // '--'
                let start = i
                i += 2
                while i < count, bytes[i] != 0x0A, bytes[i] != 0x0D { i += 1 }
                if !append(start, i, .comment) { return (spans, true) }
                continue
            }

            if language == .cFamily || language == .kotlin, b == 0x2F, i + 1 < count,
                bytes[i + 1] == 0x2F
            {  // '//'
                let start = i
                i += 2
                while i < count, bytes[i] != 0x0A, bytes[i] != 0x0D { i += 1 }
                if !append(start, i, .comment) { return (spans, true) }
                continue
            }

            if language == .cFamily || language == .kotlin || language == .sql,
                b == 0x2F, i + 1 < count, bytes[i + 1] == 0x2A
            {  // '/* ... */'
                let start = i
                i += 2
                var depth = 1
                while i < count, depth > 0 {
                    if language == .kotlin, bytes[i] == 0x2F, i + 1 < count, bytes[i + 1] == 0x2A {
                        depth += 1
                        i += 2
                    } else if bytes[i] == 0x2A, i + 1 < count, bytes[i + 1] == 0x2F {
                        depth -= 1
                        i += 2
                    } else {
                        i += 1
                    }
                }
                if !append(start, i, .comment) { return (spans, true) }
                atLineStart = false
                continue
            }

            // 2. C/C++ preprocessor directives at line start (`#include <foo>`, `#define`, etc.)
            if language == .cFamily, atLineStart, b == 0x23 {
                let start = i
                i += 1
                while i < count, bytes[i] == 0x20 || bytes[i] == 0x09 { i += 1 }
                let wordStart = i
                while i < count, isIdentContinue(bytes[i]) { i += 1 }
                let directive = asciiLower(bytes, wordStart..<i)
                if !append(start, i, .keyword) { return (spans, true) }
                atLineStart = false
                if directive == "include" || directive == "import" {
                    while i < count, bytes[i] == 0x20 || bytes[i] == 0x09 { i += 1 }
                    if i < count, bytes[i] == 0x3C || bytes[i] == 0x22 {  // '<' or '"'
                        let close: UInt8 = bytes[i] == 0x3C ? 0x3E : 0x22
                        let pathStart = i
                        i += 1
                        while i < count, bytes[i] != close, bytes[i] != 0x0A, bytes[i] != 0x0D {
                            i += 1
                        }
                        if i < count, bytes[i] == close { i += 1 }
                        if !append(pathStart, i, .importPath) { return (spans, true) }
                    }
                }
                continue
            }

            // 3. Kotlin triple-quoted raw strings `"""..."""`
            if language == .kotlin, b == 0x22, i + 2 < count,
                bytes[i + 1] == 0x22, bytes[i + 2] == 0x22
            {
                let start = i
                i += 3
                while i < count {
                    if bytes[i] == 0x22, i + 2 < count, bytes[i + 1] == 0x22, bytes[i + 2] == 0x22 {
                        i += 3
                        break
                    }
                    i += 1
                }
                if !append(start, i, .string) { return (spans, true) }
                atLineStart = false
                continue
            }

            // 4. Quoted strings & char literals
            if b == 0x22 || b == 0x27 || (b == 0x60 && (language == .shell || language == .sql)) {
                let quote = b
                let start = i
                i += 1
                let allowEscape =
                    !(language == .shell && quote == 0x27) && !(language == .sql && quote == 0x27)
                while i < count {
                    let ch = bytes[i]
                    if language == .cFamily || language == .kotlin,
                        ch == 0x0A || ch == 0x0D
                    {
                        break
                    }
                    if allowEscape, ch == 0x5C {  // '\'
                        i = min(count, i + 2)
                        continue
                    }
                    if language == .sql, quote == 0x27, ch == 0x27, i + 1 < count, bytes[i + 1] == 0x27 {
                        i += 2
                        continue
                    }
                    i += 1
                    if ch == quote { break }
                }
                let kind: SyntaxKind =
                    (language == .sql && (quote == 0x22 || quote == 0x60)) ? .property : .string
                if !append(start, i, kind) { return (spans, true) }
                atLineStart = false
                continue
            }

            // 5. Shell / Dockerfile / SQL variable expansions `$VAR` / `${VAR}` / `$1`
            if language == .shell || language == .dockerfile || language == .sql, b == 0x24 {  // '$'
                let start = i
                i += 1
                if i < count, bytes[i] == 0x7B {  // '${...}'
                    i += 1
                    while i < count, bytes[i] != 0x7D, bytes[i] != 0x0A { i += 1 }
                    if i < count, bytes[i] == 0x7D { i += 1 }
                    if !append(start, i, .parameter) { return (spans, true) }
                    atLineStart = false
                    continue
                } else if i < count,
                    isIdentStart(bytes[i]) || isDigit(bytes[i])
                        || bytes[i] == 0x40 || bytes[i] == 0x3F || bytes[i] == 0x23
                {
                    if isDigit(bytes[i]) || bytes[i] == 0x40 || bytes[i] == 0x3F || bytes[i] == 0x23 {
                        while i < count,
                            isDigit(bytes[i]) || bytes[i] == 0x40 || bytes[i] == 0x3F || bytes[i] == 0x23
                        {
                            i += 1
                            break
                        }
                    } else {
                        while i < count, isIdentContinue(bytes[i]) { i += 1 }
                    }
                    if !append(start, i, .parameter) { return (spans, true) }
                    atLineStart = false
                    continue
                }
            }

            // 6. Annotations `@Override`, `@Composable`, `@objc`
            if language == .kotlin || language == .cFamily, b == 0x40,
                i + 1 < count, isIdentStart(bytes[i + 1])
            {
                let start = i
                i += 1
                while i < count, isIdentContinue(bytes[i]) { i += 1 }
                if !append(start, i, .constructor) { return (spans, true) }
                atLineStart = false
                continue
            }

            // 7. Numeric literals
            if isDigit(b) {
                let start = i
                i += 1
                if b == 0x30, i < count,
                    bytes[i] == 0x78 || bytes[i] == 0x58 || bytes[i] == 0x62 || bytes[i] == 0x42
                {
                    i += 1
                    while i < count, isHexOrUnderscore(bytes[i]) { i += 1 }
                } else {
                    while i < count, isDigit(bytes[i]) || bytes[i] == 0x5F || bytes[i] == 0x2E { i += 1 }
                    if i < count, bytes[i] == 0x65 || bytes[i] == 0x45 {
                        i += 1
                        if i < count, bytes[i] == 0x2B || bytes[i] == 0x2D { i += 1 }
                        while i < count, isDigit(bytes[i]) { i += 1 }
                    }
                }
                while i < count, isAlpha(bytes[i]) { i += 1 }
                if !append(start, i, .number) { return (spans, true) }
                atLineStart = false
                continue
            }

            // 8. Shell CLI flags `--flag` / `-f`
            if language == .shell || language == .dockerfile, b == 0x2D,
                i > 0, bytes[i - 1] == 0x20 || bytes[i - 1] == 0x09,
                i + 1 < count, isAlpha(bytes[i + 1]) || bytes[i + 1] == 0x2D
            {
                let start = i
                i += 1
                while i < count, isIdentContinue(bytes[i]) || bytes[i] == 0x2D { i += 1 }
                if !append(start, i, .parameter) { return (spans, true) }
                atLineStart = false
                continue
            }

            // 9. Identifiers, keywords, types, and function calls
            if isIdentStart(b) {
                let start = i
                i += 1
                while i < count, isIdentContinue(bytes[i]) || ((language == .shell) && bytes[i] == 0x2D) {
                    i += 1
                }
                let wasLineStart = atLineStart
                atLineStart = false

                if let kind = classifyWord(
                    bytes: bytes, range: start..<i, language: language,
                    wasLineStart: wasLineStart,
                    sawDockerfileInstruction: &sawDockerfileInstructionOnLine)
                {
                    if !append(start, i, kind) { return (spans, true) }
                }
                continue
            }

            atLineStart = false
            i += 1
        }
        return (spans, false)
    }

    /// Lightweight declaration extraction for `SyntaxOutline` on lexically highlighted files.
    static func extractOutline(_ text: String, language: Language) throws -> DocumentOutline {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var symbols: [OutlineSymbol] = []
        for (lineIdx, rawLine) in lines.enumerated() {
            if lineIdx.isMultiple(of: 256) { try Task.checkCancellation() }
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let name = matchOutlineName(in: trimmed, language: language) {
                symbols.append(
                    OutlineSymbol(
                        id: symbols.count,
                        line: lineIdx,
                        name: name,
                        displayText: String(trimmed.prefix(160))))
                if symbols.count >= 256 {
                    return .declarations(symbols, isPartial: true)
                }
            }
        }
        return .declarations(symbols, isPartial: false)
    }

    private static func matchOutlineName(in line: String, language: Language) -> String? {
        switch language {
        case .shell:
            if line.hasPrefix("function ") {
                let rest = line.dropFirst("function ".count).trimmingCharacters(in: .whitespaces)
                let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                return name.isEmpty ? nil : String(name)
            }
            if let paren = line.firstIndex(of: "("), line[paren...].hasPrefix("()"),
                !line.contains(" ")
                    || line[..<paren].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
            {
                let name = line[..<paren]
                return name.isEmpty ? nil : String(name)
            }
            return nil
        case .dockerfile:
            let upper = line.uppercased()
            if upper.hasPrefix("FROM ") {
                return line
            }
            return nil
        case .sql:
            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard tokens.count >= 3 else { return nil }
            let t0 = tokens[0].uppercased()
            if t0 == "CREATE" {
                let idx = (tokens[1].uppercased() == "OR" && tokens.count >= 5) ? 3 : 1
                let kindWord = tokens[min(idx, tokens.count - 1)].uppercased()
                if ["TABLE", "VIEW", "FUNCTION", "INDEX", "TYPE", "TRIGGER", "PROCEDURE"].contains(kindWord),
                    let target = tokens.dropFirst(idx + 1).first(where: {
                        !["IF", "NOT", "EXISTS", "UNIQUE"].contains($0.uppercased())
                    })
                {
                    return String(target.prefix { $0 != "(" && $0 != ";" })
                }
            }
            return nil
        case .kotlin:
            let tokens = line.split(whereSeparator: \.isWhitespace)
            for (idx, tok) in tokens.enumerated()
            where ["fun", "class", "interface", "object"].contains(tok) && idx + 1 < tokens.count {
                let candidate = tokens[idx + 1].prefix { $0 != "(" && $0 != ":" && $0 != "<" && $0 != "{" }
                if !candidate.isEmpty { return String(candidate) }
            }
            return nil
        case .cFamily:
            if line.hasPrefix("#") || line.hasPrefix("//") || line.hasPrefix("/*") { return nil }
            let tokens = line.split(whereSeparator: \.isWhitespace)
            if tokens.count >= 2, ["struct", "class", "enum", "namespace", "interface"].contains(tokens[0]) {
                let name = tokens[1].prefix { $0 != "{" && $0 != ":" && $0 != ";" }
                if !name.isEmpty, !line.hasSuffix(";") { return String(name) }
            }
            if !line.hasPrefix("if"), !line.hasPrefix("for"), !line.hasPrefix("while"),
                !line.hasPrefix("switch"), !line.hasPrefix("return"),
                line.hasSuffix("{"), let paren = line.firstIndex(of: "(")
            {
                let prefix = line[..<paren].trimmingCharacters(in: .whitespaces)
                if let lastWord = prefix.split(whereSeparator: { $0.isWhitespace || $0 == "*" || $0 == "&" })
                    .last,
                    !lastWord.isEmpty
                {
                    return String(lastWord)
                }
            }
            return nil
        }
    }

    private static func classifyWord(
        bytes: [UInt8], range: Range<Int>, language: Language,
        wasLineStart: Bool, sawDockerfileInstruction: inout Bool
    ) -> SyntaxKind? {
        let count = bytes.count
        var nextNonSpace = range.upperBound
        while nextNonSpace < count, bytes[nextNonSpace] == 0x20 || bytes[nextNonSpace] == 0x09 {
            nextNonSpace += 1
        }
        let followedByParen = nextNonSpace < count && bytes[nextNonSpace] == 0x28  // '('
        let followedByEquals = range.upperBound < count && bytes[range.upperBound] == 0x3D  // '='

        switch language {
        case .dockerfile:
            let upper = asciiUpper(bytes, range)
            if wasLineStart && !sawDockerfileInstruction && dockerfileInstructions.contains(upper) {
                sawDockerfileInstruction = true
                return .keyword
            }
            if upper == "AS" { return .keyword }
            if followedByEquals { return .property }
            return nil

        case .shell:
            let word = asciiString(bytes, range)
            if followedByEquals && wasLineStart { return .property }
            if shellKeywords.contains(word) { return .keyword }
            if shellBuiltins.contains(word) { return .functionCall }
            if followedByParen { return .functionCall }
            return nil

        case .sql:
            let upper = asciiUpper(bytes, range)
            if sqlConstants.contains(upper) { return .constant }
            if sqlTypes.contains(upper) { return .type }
            if sqlKeywords.contains(upper) { return .keyword }
            if followedByParen { return .functionCall }
            return nil

        case .cFamily:
            let word = asciiString(bytes, range)
            if cConstants.contains(word) { return .constant }
            if cKeywords.contains(word) { return .keyword }
            if cTypes.contains(word) || word.hasSuffix("_t") { return .type }
            if isPascalCase(bytes, range) { return .type }
            if isScreamingSnake(bytes, range) { return .constant }
            if followedByParen { return .functionCall }
            return nil

        case .kotlin:
            let word = asciiString(bytes, range)
            if kotlinConstants.contains(word) { return .constant }
            if kotlinKeywords.contains(word) { return .keyword }
            if kotlinTypes.contains(word) || isPascalCase(bytes, range) { return .type }
            if isScreamingSnake(bytes, range) { return .constant }
            if followedByParen { return .functionCall }
            return nil
        }
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    private static func isAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }
    private static func isIdentStart(_ b: UInt8) -> Bool { isAlpha(b) || b == 0x5F || b >= 0x80 }
    private static func isIdentContinue(_ b: UInt8) -> Bool { isIdentStart(b) || isDigit(b) }
    private static func isHexOrUnderscore(_ b: UInt8) -> Bool {
        isDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66) || b == 0x5F
    }

    private static func isPascalCase(_ bytes: [UInt8], _ range: Range<Int>) -> Bool {
        guard range.count >= 2 else { return false }
        let first = bytes[range.lowerBound]
        guard first >= 0x41 && first <= 0x5A else { return false }
        return bytes[range].contains { $0 >= 0x61 && $0 <= 0x7A }
    }

    private static func isScreamingSnake(_ bytes: [UInt8], _ range: Range<Int>) -> Bool {
        guard range.count >= 3 else { return false }
        var hasUpper = false
        for b in bytes[range] {
            if b >= 0x41 && b <= 0x5A {
                hasUpper = true
            } else if isDigit(b) || b == 0x5F {
                continue
            } else {
                return false
            }
        }
        return hasUpper
    }

    private static func asciiString(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        String(decoding: bytes[range], as: UTF8.self)
    }

    private static func asciiLower(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        String(decoding: bytes[range], as: UTF8.self).lowercased()
    }

    private static func asciiUpper(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        String(decoding: bytes[range], as: UTF8.self).uppercased()
    }

    private static let dockerfileInstructions: Set<String> = [
        "FROM", "RUN", "CMD", "LABEL", "MAINTAINER", "EXPOSE", "ENV", "ADD", "COPY",
        "ENTRYPOINT", "VOLUME", "USER", "WORKDIR", "ARG", "ONBUILD", "STOPSIGNAL",
        "HEALTHCHECK", "SHELL",
    ]

    private static let shellKeywords: Set<String> = [
        "if", "then", "else", "elif", "fi", "case", "esac", "for", "select", "while", "until",
        "do", "done", "in", "function", "time", "coproc", "return", "exit", "break", "continue",
        "local", "export", "readonly", "declare", "typeset", "unset", "shift", "trap", "set",
        "source",
    ]

    private static let shellBuiltins: Set<String> = [
        "echo", "printf", "cd", "pwd", "test", "read", "eval", "exec", "wait", "kill", "true", "false",
    ]

    private static let sqlConstants: Set<String> = ["NULL", "TRUE", "FALSE", "CURRENT_TIMESTAMP", "NOW"]

    private static let sqlTypes: Set<String> = [
        "INT", "INTEGER", "SMALLINT", "BIGINT", "SERIAL", "BIGSERIAL", "DECIMAL", "NUMERIC",
        "REAL", "FLOAT", "DOUBLE", "PRECISION", "BOOLEAN", "BOOL", "CHAR", "VARCHAR", "TEXT",
        "BYTEA", "BLOB", "DATE", "TIME", "TIMESTAMP", "TIMESTAMPTZ", "INTERVAL", "UUID",
        "JSON", "JSONB", "ARRAY",
    ]

    private static let sqlKeywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "AND", "OR", "NOT", "IN", "EXISTS", "BETWEEN", "LIKE", "ILIKE",
        "IS", "AS", "JOIN", "INNER", "LEFT", "RIGHT", "FULL", "OUTER", "CROSS", "ON", "USING",
        "GROUP", "BY", "HAVING", "ORDER", "ASC", "DESC", "NULLS", "FIRST", "LAST", "LIMIT",
        "OFFSET", "FETCH", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "RETURNING",
        "CREATE", "ALTER", "DROP", "TRUNCATE", "TABLE", "VIEW", "MATERIALIZED", "INDEX", "UNIQUE",
        "SCHEMA", "DATABASE", "SEQUENCE", "FUNCTION", "PROCEDURE", "TRIGGER", "PRIMARY", "KEY",
        "FOREIGN", "REFERENCES", "CONSTRAINT", "DEFAULT", "CHECK", "CASCADE", "RESTRICT",
        "CASE", "WHEN", "THEN", "ELSE", "END", "CAST", "COALESCE", "DISTINCT", "ALL", "UNION",
        "INTERSECT", "EXCEPT", "WITH", "RECURSIVE", "OVER", "PARTITION", "ROW_NUMBER", "RANK",
        "BEGIN", "COMMIT", "ROLLBACK", "TRANSACTION", "GRANT", "REVOKE", "EXPLAIN", "ANALYZE",
        "CONFLICT", "DO", "NOTHING", "IF", "REPLACE", "ADD", "COLUMN",
    ]

    private static let cConstants: Set<String> = [
        "true", "false", "nullptr", "NULL", "nil", "YES", "NO",
    ]

    private static let cTypes: Set<String> = [
        "void", "bool", "char", "short", "int", "long", "float", "double", "signed", "unsigned",
        "wchar_t", "char8_t", "char16_t", "char32_t", "auto", "id", "Class", "SEL", "IMP", "BOOL",
        "NSInteger", "NSUInteger", "CGFloat", "std", "string", "string_view", "vector", "map",
        "unordered_map", "set", "unordered_set", "optional", "variant", "unique_ptr", "shared_ptr",
        "weak_ptr", "span", "pair", "tuple",
    ]

    private static let cKeywords: Set<String> = [
        "alignas", "alignof", "asm", "atomic", "break", "case", "catch", "class", "co_await",
        "co_return", "co_yield", "concept", "const", "consteval", "constexpr", "constinit",
        "const_cast", "continue", "decltype", "default", "delete", "do", "dynamic_cast", "else",
        "enum", "explicit", "export", "extern", "final", "for", "friend", "goto", "if", "inline",
        "mutable", "namespace", "new", "noexcept", "operator", "override", "private", "protected",
        "public", "register", "reinterpret_cast", "requires", "return", "sizeof", "static",
        "static_assert", "static_cast", "struct", "switch", "template", "this", "thread_local",
        "throw", "try", "typedef", "typeid", "typename", "union", "using", "virtual", "volatile",
        "while", "self", "super",
    ]

    private static let kotlinConstants: Set<String> = ["true", "false", "null"]

    private static let kotlinTypes: Set<String> = [
        "Any", "Unit", "Nothing", "Boolean", "Byte", "Short", "Int", "Long", "Float", "Double",
        "UByte", "UShort", "UInt", "ULong", "Char", "String", "Array", "List", "MutableList",
        "Set", "MutableSet", "Map", "MutableMap", "Sequence", "Flow", "StateFlow", "Pair", "Triple",
        "Result",
    ]

    private static let kotlinKeywords: Set<String> = [
        "as", "break", "by", "catch", "class", "companion", "const", "constructor", "continue",
        "crossinline", "data", "delegate", "do", "dynamic", "else", "enum", "expect", "actual",
        "external", "field", "file", "final", "finally", "for", "fun", "get", "if", "import",
        "in", "infix", "init", "inline", "inner", "interface", "internal", "is", "it", "lateinit",
        "noinline", "object", "open", "operator", "out", "override", "package", "param", "private",
        "property", "protected", "public", "receiver", "reified", "return", "sealed", "set",
        "setparam", "super", "suspend", "tailrec", "this", "throw", "try", "typealias", "val",
        "var", "vararg", "when", "where", "while", "value",
    ]
}
