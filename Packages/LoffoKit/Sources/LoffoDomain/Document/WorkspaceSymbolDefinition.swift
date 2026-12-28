import Foundation

public struct WorkspaceSymbolDefinition: Sendable, Equatable, Identifiable {
    public let path: String
    public let line: Int
    public let symbolName: String
    public let kindLabel: String
    public let signaturePreview: String

    public init(
        path: String,
        line: Int,
        symbolName: String,
        kindLabel: String,
        signaturePreview: String
    ) {
        self.path = path
        self.line = max(1, line)
        self.symbolName = symbolName
        self.kindLabel = kindLabel
        self.signaturePreview = signaturePreview
    }

    public var id: String { "\(path):\(line):\(signaturePreview)" }
}

/// Deterministic, zero-LSP declaration matcher across Loffo's supported languages.
/// Pairs with Trigram-accelerated whole-word search to locate symbol definitions in milliseconds.
public enum SymbolDeclarationMatcher {
    private static let ignoredKeywords: Set<String> = [
        "if", "else", "for", "while", "switch", "case", "default", "break", "continue",
        "return", "throw", "throws", "try", "catch", "guard", "defer", "do", "in", "as", "is",
        "let", "var", "const", "func", "function", "fn", "def", "fun", "class", "struct",
        "enum", "protocol", "interface", "trait", "impl", "actor", "extension", "import",
        "export", "from", "package", "module", "mod", "pub", "public", "private", "internal",
        "fileprivate", "open", "static", "final", "override", "mutating", "async", "await",
        "true", "false", "nil", "null", "none", "None", "True", "False", "self", "Self",
        "super", "this", "new", "typeof", "void", "Void", "Int", "String", "Bool", "Double",
        "Float", "Data", "URL", "UUID", "Array", "Dictionary", "Set", "Optional", "Result",
    ]

    public static func extractIdentifier(from lineText: String, columnUTF16: Int) -> String? {
        let ns = lineText as NSString
        let length = ns.length
        guard length > 0 else { return nil }
        let clamped = min(max(0, columnUTF16), length - 1)

        func isIdentUnit(_ unit: unichar) -> Bool {
            (unit >= 0x41 && unit <= 0x5A)  // A-Z
                || (unit >= 0x61 && unit <= 0x7A)  // a-z
                || (unit >= 0x30 && unit <= 0x39)  // 0-9
                || unit == 0x5F  // _
        }

        var probe = clamped
        if !isIdentUnit(ns.character(at: probe)) {
            if probe > 0 && isIdentUnit(ns.character(at: probe - 1)) {
                probe -= 1
            } else {
                return nil
            }
        }

        var start = probe
        while start > 0 && isIdentUnit(ns.character(at: start - 1)) {
            start -= 1
        }
        var end = probe + 1
        while end < length && isIdentUnit(ns.character(at: end)) {
            end += 1
        }

        let first = ns.character(at: start)
        if first >= 0x30 && first <= 0x39 {
            return nil  // Leading digit is a numeric literal, not a symbol.
        }
        let token = ns.substring(with: NSRange(location: start, length: end - start))
        guard token.count >= 2, token.count <= 128, !ignoredKeywords.contains(token) else {
            return nil
        }
        return token
    }

    public static func sanitizedIdentifier(_ rawSelection: String) -> String? {
        let trimmed = rawSelection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), trimmed.utf16.count <= 128 else {
            return nil
        }
        return extractIdentifier(from: trimmed, columnUTF16: 0)
            .flatMap { $0 == trimmed ? $0 : nil }
    }

    /// Classifies whether `linePreview` declares `symbol` and returns `(kindLabel, priorityScore)`.
    /// Higher score means stronger declaration confidence (type/function > property/const).
    public static func classifyDeclaration(
        linePreview: String, symbol: String, filePath: String
    ) -> (kindLabel: String, score: Int)? {
        let trimmed = linePreview.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        // Skip pure line comments.
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("# ") || trimmed.hasPrefix("-- ")
            || trimmed.hasPrefix("* ") || trimmed.hasPrefix("/*")
        {
            return nil
        }

        let typeKeywords: [(keyword: String, label: String)] = [
            ("struct", "struct"),
            ("class", "class"),
            ("enum", "enum"),
            ("protocol", "protocol"),
            ("actor", "actor"),
            ("interface", "interface"),
            ("trait", "trait"),
            ("typealias", "type"),
            ("type", "type"),
            ("object", "object"),
            ("mod", "module"),
        ]
        for item in typeKeywords {
            if containsKeywordFollowedBySymbol(trimmed, keyword: item.keyword, symbol: symbol) {
                return (item.label, 100)
            }
        }

        // SQL `CREATE [OR REPLACE] TABLE/VIEW/FUNCTION/INDEX [IF NOT EXISTS] <symbol>`
        let upper = trimmed.uppercased()
        if upper.hasPrefix("CREATE ") {
            if containsWholeWord(trimmed, word: symbol) {
                return ("sql", 95)
            }
        }

        // C / C++ `#define SYMBOL`
        if trimmed.hasPrefix("#define ") {
            let afterDefine = trimmed.dropFirst("#define ".count).trimmingCharacters(in: .whitespaces)
            if hasLeadingSymbol(afterDefine, symbol: symbol) {
                return ("macro", 95)
            }
        }

        let funcKeywords: [(keyword: String, label: String)] = [
            ("func", "func"),
            ("function", "function"),
            ("fn", "fn"),
            ("def", "def"),
            ("fun", "fun"),
        ]
        for item in funcKeywords {
            if containsKeywordFollowedBySymbol(trimmed, keyword: item.keyword, symbol: symbol) {
                return (item.label, 90)
            }
        }

        // Shell `symbol() {` or C/C++/Java/Kotlin method `ReturnType symbol(`
        if let callIdx = findSymbolBeforeOpenParen(trimmed, symbol: symbol) {
            let prefix = String(trimmed[..<callIdx]).trimmingCharacters(in: .whitespaces)
            if prefix.isEmpty {
                let ext = (filePath as NSString).pathExtension.lowercased()
                if ["sh", "bash", "zsh"].contains(ext), trimmed.contains("()") {
                    return ("function", 88)
                }
            } else if isLikelyTypedFunctionPrefix(prefix) {
                return ("func", 82)
            }
        }

        // Swift / TS / Rust / Kotlin top-level or member property/constant declaration (`let/var/const/val symbol`)
        let valueKeywords: [(keyword: String, label: String)] = [
            ("case", "case"),
            ("const", "const"),
            ("val", "val"),
            ("let", "let"),
            ("var", "var"),
        ]
        for item in valueKeywords {
            if containsKeywordFollowedBySymbol(trimmed, keyword: item.keyword, symbol: symbol) {
                // Distinguish `case .foo:` pattern match from `case foo` enum declaration.
                if item.keyword == "case" && trimmed.hasSuffix(":") {
                    continue
                }
                return (item.label, 65)
            }
        }

        return nil
    }

    private static func containsKeywordFollowedBySymbol(
        _ line: String, keyword: String, symbol: String
    ) -> Bool {
        let tokens = tokenizeWordsAndPunctuation(line)
        guard tokens.count >= 2 else { return false }
        for i in 0..<(tokens.count - 1) where tokens[i] == keyword {
            // Allow Rust/TS generic or receiver annotations like `fn <T>` or Swift `func`
            let next = tokens[i + 1]
            if next == symbol { return true }
            // Go method with receiver: `func (r *Receiver) Symbol(`
            if keyword == "func", next == "(",
                let closeIdx = tokens[(i + 1)...].firstIndex(of: ")"),
                closeIdx + 1 < tokens.count,
                tokens[closeIdx + 1] == symbol
            {
                return true
            }
        }
        return false
    }

    private static func hasLeadingSymbol(_ text: String, symbol: String) -> Bool {
        guard text.hasPrefix(symbol) else { return false }
        let after = text.dropFirst(symbol.count)
        guard let next = after.first else { return true }
        return !(next.isLetter || next.isNumber || next == "_")
    }

    private static func containsWholeWord(_ text: String, word: String) -> Bool {
        tokenizeWordsAndPunctuation(text).contains(word)
    }

    private static func findSymbolBeforeOpenParen(_ line: String, symbol: String) -> String.Index? {
        var searchRange = line.startIndex..<line.endIndex
        while let found = line.range(of: symbol, range: searchRange) {
            let beforeOK: Bool =
                if found.lowerBound == line.startIndex {
                    true
                } else {
                    !isIdentChar(line[line.index(before: found.lowerBound)])
                        && line[line.index(before: found.lowerBound)] != "."
                }
            if beforeOK {
                let rest = line[found.upperBound...].trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("(") {
                    return found.lowerBound
                }
            }
            searchRange = found.upperBound..<line.endIndex
        }
        return nil
    }

    private static func isLikelyTypedFunctionPrefix(_ prefix: String) -> Bool {
        let disallowed = ["return", "if", "while", "switch", "for", "catch", "else", "=", "&&", "||"]
        for bad in disallowed {
            if prefix == bad || prefix.hasSuffix(" " + bad) || prefix.hasSuffix(bad) {
                return false
            }
        }
        guard let last = prefix.last else { return false }
        return last.isLetter || last.isNumber || last == "_" || last == "*" || last == "&" || last == ">"
    }

    private static func isIdentChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func tokenizeWordsAndPunctuation(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in line {
            if isIdentChar(ch) {
                current.append(ch)
            } else {
                if !current.isEmpty {
                    result.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                if !ch.isWhitespace {
                    result.append(String(ch))
                }
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}
