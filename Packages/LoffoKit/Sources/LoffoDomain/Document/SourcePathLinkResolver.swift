import Foundation

public struct ResolvedWorkspaceLink: Sendable, Equatable {
    public let path: String
    public let line: Int?

    public init(path: String, line: Int? = nil) {
        self.path = path
        self.line = line
    }
}

/// Pure, deterministic LSP-free resolver for `⌘+Click` file paths, relative imports, and
/// internal Markdown document links against an in-memory workspace file catalog.
public enum SourcePathLinkResolver {
    private static let probeExtensions = [
        ".swift", ".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs", ".vue",
        ".rs", ".py", ".go", ".java", ".kt", ".h", ".hpp", ".c", ".cpp",
        ".json", ".yaml", ".yml", ".toml", ".md", ".css", ".scss", ".less",
    ]

    private static let indexProbes = [
        "/index.ts", "/index.tsx", "/index.js", "/index.jsx", "/mod.rs", "/__init__.py", "/README.md",
    ]

    public static func resolveCommandClick(
        lineText: String,
        columnUTF16: Int,
        currentFilePath: String?,
        catalogPaths: [String]
    ) -> ResolvedWorkspaceLink? {
        guard !lineText.isEmpty, !catalogPaths.isEmpty else { return nil }
        guard let rawToken = extractCandidateToken(from: lineText, columnUTF16: columnUTF16) else {
            return nil
        }
        return resolve(
            rawReference: rawToken,
            currentFilePath: currentFilePath,
            catalogPaths: catalogPaths)
    }

    public static func resolve(
        rawReference: String,
        currentFilePath: String?,
        catalogPaths: [String]
    ) -> ResolvedWorkspaceLink? {
        var cleaned = rawReference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 512 else { return nil }

        // Ignore external web/mail schemes.
        let lower = cleaned.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") {
            return nil
        }
        if lower.hasPrefix("file://"), let url = URL(string: cleaned) {
            cleaned = url.path
        }

        let (strippedPath, extractedLine) = splitPathAndLineAnchor(cleaned)
        let decodedPath = strippedPath.removingPercentEncoding ?? strippedPath
        let trimmedPath = decodedPath.trimmingCharacters(
            in: CharacterSet(charactersIn: "\"'`<>()[]{},;"))
        guard !trimmedPath.isEmpty else { return nil }

        let catalogSet = Set(catalogPaths)
        let parentDir = currentFilePath.map { ($0 as NSString).deletingLastPathComponent } ?? ""

        // 1. Try relative to current file's directory first, then relative to workspace root.
        var baseCandidates: [String] = []
        if trimmedPath.hasPrefix("./") || trimmedPath.hasPrefix("../") {
            if let norm = normalizeRelativePath(trimmedPath, baseDirectory: parentDir) {
                baseCandidates.append(norm)
            }
        } else {
            let withoutLeadingSlash =
                trimmedPath.hasPrefix("/") ? String(trimmedPath.dropFirst()) : trimmedPath
            if !parentDir.isEmpty,
                let siblingNorm = normalizeRelativePath(withoutLeadingSlash, baseDirectory: parentDir)
            {
                baseCandidates.append(siblingNorm)
            }
            if let rootNorm = normalizeRelativePath(withoutLeadingSlash, baseDirectory: "") {
                if !baseCandidates.contains(rootNorm) {
                    baseCandidates.append(rootNorm)
                }
            }
        }

        for candidate in baseCandidates {
            if let hit = matchInCatalog(candidate, catalogSet: catalogSet) {
                return ResolvedWorkspaceLink(path: hit, line: extractedLine)
            }
        }

        // 2. Alias prefix `@/foo/bar` or `~/foo/bar` common in TS/Vue/Next.js repos.
        if trimmedPath.hasPrefix("@/") || trimmedPath.hasPrefix("~/") {
            let sub = String(trimmedPath.dropFirst(2))
            for prefix in ["src", "app", ""] {
                if let norm = normalizeRelativePath(sub, baseDirectory: prefix),
                    let hit = matchInCatalog(norm, catalogSet: catalogSet)
                {
                    return ResolvedWorkspaceLink(path: hit, line: extractedLine)
                }
            }
        }

        // 3. Unique suffix match when token contains a path separator or known file extension.
        let cleanNoSlash =
            trimmedPath.hasPrefix("/") ? String(trimmedPath.dropFirst()) : trimmedPath
        if cleanNoSlash.contains("/") || (cleanNoSlash as NSString).pathExtension.count >= 2 {
            let suffix = "/" + cleanNoSlash
            let matches = catalogPaths.filter { $0 == cleanNoSlash || $0.hasSuffix(suffix) }
            if matches.count == 1, let unique = matches.first {
                return ResolvedWorkspaceLink(path: unique, line: extractedLine)
            }
        }

        return nil
    }

    private static func matchInCatalog(_ normalized: String, catalogSet: Set<String>) -> String? {
        guard !normalized.isEmpty else { return nil }
        if catalogSet.contains(normalized) { return normalized }
        for ext in probeExtensions {
            let candidate = normalized + ext
            if catalogSet.contains(candidate) { return candidate }
        }
        for idxProbe in indexProbes {
            let candidate = normalized + idxProbe
            if catalogSet.contains(candidate) { return candidate }
        }
        return nil
    }

    private static func normalizeRelativePath(_ raw: String, baseDirectory: String) -> String? {
        let combined = baseDirectory.isEmpty ? raw : "\(baseDirectory)/\(raw)"
        var stack: [String] = []
        for part in combined.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                // Never resolve outside the workspace root.
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            } else {
                stack.append(String(part))
            }
        }
        guard !stack.isEmpty else { return nil }
        return stack.joined(separator: "/")
    }

    private static func splitPathAndLineAnchor(_ raw: String) -> (path: String, line: Int?) {
        // Markdown `#L123` or `#L123-L145` anchor
        if let hashIdx = raw.lastIndex(of: "#") {
            let fragment = String(raw[raw.index(after: hashIdx)...])
            let pathPart = String(raw[..<hashIdx])
            let firstAnchor = fragment.split(separator: "-").first.map(String.init) ?? fragment
            if firstAnchor.hasPrefix("L") || firstAnchor.hasPrefix("l"),
                let num = Int(firstAnchor.dropFirst()), num >= 1
            {
                return (pathPart, num)
            }
            return (pathPart, nil)
        }
        return CLIInvocationParser.splitPathAndLine(raw)
    }

    private static func extractCandidateToken(
        from lineText: String, columnUTF16: Int
    ) -> String? {
        let ns = lineText as NSString
        let len = ns.length
        guard len > 0 else { return nil }
        let clampedCol = min(max(0, columnUTF16), len - 1)

        // 1. Check quoted literals (`"..."`, `'...'`, `` `...` ``) or Markdown link targets `](...)`.
        let pairs: [(unichar, unichar)] = [
            (0x22, 0x22),  // " ... "
            (0x27, 0x27),  // ' ... '
            (0x60, 0x60),  // ` ... `
            (0x28, 0x29),  // ( ... )
            (0x3C, 0x3E),  // < ... >
        ]
        for (openU, closeU) in pairs {
            var left = clampedCol
            var foundLeft: Int?
            while left >= 0 {
                let u = ns.character(at: left)
                if u == openU {
                    foundLeft = left
                    break
                }
                if left < clampedCol && u == closeU { break }
                left -= 1
            }
            if let l = foundLeft {
                var right = max(l + 1, clampedCol)
                while right < len {
                    if ns.character(at: right) == closeU {
                        let innerLen = right - (l + 1)
                        if innerLen > 0, innerLen <= 300 {
                            let inner = ns.substring(with: NSRange(location: l + 1, length: innerLen))
                            if looksLikePathCandidate(inner) {
                                return inner
                            }
                        }
                        break
                    }
                    right += 1
                }
            }
        }

        // 2. Fallback to contiguous unquoted path token around `clampedCol`.
        func isTokenUnit(_ u: unichar) -> Bool {
            if u <= 0x20 { return false }
            let delimiters: Set<unichar> = [
                0x22, 0x27, 0x60, 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x3C, 0x3E, 0x2C, 0x3B,
            ]
            return !delimiters.contains(u)
        }
        var start = clampedCol
        while start > 0, isTokenUnit(ns.character(at: start - 1)) { start -= 1 }
        var end = clampedCol
        while end < len, isTokenUnit(ns.character(at: end)) { end += 1 }
        guard end > start else { return nil }
        let token = ns.substring(with: NSRange(location: start, length: end - start))
        return looksLikePathCandidate(token) ? token : nil
    }

    private static func looksLikePathCandidate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        return trimmed.contains("/") || trimmed.contains(".")
    }
}
