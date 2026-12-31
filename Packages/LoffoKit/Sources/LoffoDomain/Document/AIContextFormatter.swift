import Foundation

public struct ReviewNote: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let path: String
    public let startLine: Int
    public let endLine: Int
    /// Whether `codeExcerpt` uses unified diff `+`/`-` prefixes (` ```diff ` fence).
    public let isDiff: Bool
    /// Whether this note was created from a comparison view (unified or side-by-side).
    public let opensInComparison: Bool
    /// Whether `startLine`/`endLine` refer to the baseline (`before`) revision.
    public let preferBefore: Bool
    public let codeExcerpt: String
    public var comment: String
    public let createdAt: Date
    public var isStale: Bool
    public var isResolved: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case startLine
        case endLine
        case isDiff
        case opensInComparison
        case preferBefore
        case codeExcerpt
        case comment
        case createdAt
        case isStale
        case isResolved
    }

    public init(
        id: UUID = UUID(),
        path: String,
        startLine: Int,
        endLine: Int,
        isDiff: Bool,
        opensInComparison: Bool? = nil,
        preferBefore: Bool = false,
        codeExcerpt: String,
        comment: String,
        createdAt: Date = Date(),
        isStale: Bool = false,
        isResolved: Bool = false
    ) {
        self.id = id
        self.path = path
        self.startLine = max(1, min(startLine, endLine))
        self.endLine = max(1, max(startLine, endLine))
        self.isDiff = isDiff
        self.opensInComparison = opensInComparison ?? isDiff
        self.preferBefore = preferBefore
        self.codeExcerpt = Self.boundedExcerpt(codeExcerpt)
        self.comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        self.createdAt = createdAt
        self.isStale = isStale
        self.isResolved = isResolved
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decode(UUID.self, forKey: .id)
        let decodedPath = try container.decode(String.self, forKey: .path)
        let decodedStart = try container.decode(Int.self, forKey: .startLine)
        let decodedEnd = try container.decode(Int.self, forKey: .endLine)
        let decodedIsDiff = try container.decode(Bool.self, forKey: .isDiff)
        let decodedOpensInComparison =
            try container.decodeIfPresent(Bool.self, forKey: .opensInComparison) ?? decodedIsDiff
        let decodedPreferBefore =
            try container.decodeIfPresent(Bool.self, forKey: .preferBefore) ?? false
        let decodedExcerpt = try container.decode(String.self, forKey: .codeExcerpt)
        let decodedComment = try container.decode(String.self, forKey: .comment)
        let decodedCreatedAt = try container.decode(Date.self, forKey: .createdAt)
        let decodedIsStale = try container.decodeIfPresent(Bool.self, forKey: .isStale) ?? false
        let decodedIsResolved =
            try container.decodeIfPresent(Bool.self, forKey: .isResolved) ?? false
        self.init(
            id: decodedID,
            path: decodedPath,
            startLine: decodedStart,
            endLine: decodedEnd,
            isDiff: decodedIsDiff,
            opensInComparison: decodedOpensInComparison,
            preferBefore: decodedPreferBefore,
            codeExcerpt: decodedExcerpt,
            comment: decodedComment,
            createdAt: decodedCreatedAt,
            isStale: decodedIsStale,
            isResolved: decodedIsResolved)
    }

    public var locationLabel: String {
        AIContextFormatter.formatPathWithLines(path: path, startLine: startLine, endLine: endLine)
    }

    private static func boundedExcerpt(_ raw: String) -> String {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        let capped = lines.prefix(28).map { String($0.prefix(240)) }.joined(separator: "\n")
        if lines.count > 28 {
            return capped + "\n…"
        }
        return capped
    }
}

public enum AIContextFormatter {
    public static func formatPathWithLines(path: String, startLine: Int, endLine: Int) -> String {
        let low = max(1, min(startLine, endLine))
        let high = max(low, max(startLine, endLine))
        if low == high {
            return "\(path):L\(low)"
        }
        return "\(path):L\(low)-L\(high)"
    }

    public static func formatSnippetForAI(
        path: String,
        startLine: Int,
        endLine: Int,
        snippet: String,
        isDiff: Bool
    ) -> String {
        let location = formatPathWithLines(path: path, startLine: startLine, endLine: endLine)
        let lang = isDiff ? "diff" : fenceLanguage(forPath: path)
        let fence = snippet.contains("```") ? "````" : "```"
        let trimmed = snippet.hasSuffix("\n") ? String(snippet.dropLast()) : snippet
        if trimmed.isEmpty {
            return "`\(location)`"
        }
        return "`\(location)`\n\(fence)\(lang)\n\(trimmed)\n\(fence)"
    }

    public static func formatReviewNotesPrompt(
        _ notes: [ReviewNote],
        projectName: String? = nil,
        branch: String? = nil
    ) -> String {
        let actionable = notes.filter { !$0.isResolved }
        guard !actionable.isEmpty else { return "" }
        var sections: [String] = []
        var header = "Please address the following code review notes"
        if let projectName, !projectName.isEmpty {
            header += " in `\(projectName)`"
            if let branch, !branch.isEmpty, branch != "Local folder" {
                header += " (branch `\(branch)`)"
            }
        }
        sections.append(header + ":")

        for (idx, note) in actionable.enumerated() {
            var block = "\(idx + 1). `\(note.locationLabel)`"
            if note.isStale {
                block += " *(file updated since note was recorded)*"
            }
            if !note.codeExcerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lang = note.isDiff ? "diff" : fenceLanguage(forPath: note.path)
                let fence = note.codeExcerpt.contains("```") ? "````" : "```"
                block += "\n\(fence)\(lang)\n\(note.codeExcerpt)\n\(fence)"
            }
            let commentLines = note.comment
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { "> \($0)" }
                .joined(separator: "\n")
            block += "\n\(commentLines)"
            sections.append(block)
        }
        return sections.joined(separator: "\n\n")
    }

    public static func truncateUTF8(_ text: String, maxBytes: Int, suffix: String = "\n… (truncated)")
        -> String
    {
        guard maxBytes > 0 else { return "" }
        guard text.utf8.count > maxBytes else { return text }
        let suffixBytes = suffix.utf8.count
        let budget = max(0, maxBytes - suffixBytes)
        var cut = text.startIndex
        var used = 0
        for idx in text.indices {
            let next = text.index(after: idx)
            let charBytes = text.utf8.distance(from: idx, to: next)
            if used + charBytes > budget { break }
            used += charBytes
            cut = next
        }
        return String(text[..<cut]) + suffix
    }

    public static func formatUnreviewedDiffsPrompt(
        entries: [(path: String, changeKind: FileChangeKind?, patch: String)],
        omittedPaths: [String] = [],
        skippedUnsupportedPaths: [String] = [],
        projectName: String? = nil,
        branch: String? = nil,
        scopeLabel: String? = nil
    ) -> String {
        guard !entries.isEmpty else { return "" }
        var sections: [String] = []
        var header = "Please review the following unreviewed changes"
        if let projectName, !projectName.isEmpty {
            header += " in `\(projectName)`"
            if let branch, !branch.isEmpty, branch != "Local folder" {
                header += " (branch `\(branch)`)"
            }
        }
        if let scopeLabel, !scopeLabel.isEmpty {
            header += " [scope: \(scopeLabel)]"
        }
        sections.append(header + ":")

        for (idx, item) in entries.enumerated() {
            let marker = item.changeKind.map { " (\($0.marker))" } ?? ""
            let fence = item.patch.contains("```") ? "````" : "```"
            sections.append(
                "\(idx + 1). `\(item.path)`\(marker)\n\(fence)diff\n\(item.patch)\n\(fence)")
        }

        if !omittedPaths.isEmpty {
            let listed = omittedPaths.prefix(15).map { "`\($0)`" }.joined(separator: ", ")
            let more = omittedPaths.count > 15 ? " (+\(omittedPaths.count - 15) more)" : ""
            sections.append(
                "*(Omitted \(omittedPaths.count) additional unreviewed file(s) to stay within the 128 KB prompt budget: \(listed)\(more))*"
            )
        }
        if !skippedUnsupportedPaths.isEmpty {
            let listed = skippedUnsupportedPaths.prefix(15).map { "`\($0)`" }.joined(separator: ", ")
            let more =
                skippedUnsupportedPaths.count > 15 ? " (+\(skippedUnsupportedPaths.count - 15) more)" : ""
            sections.append(
                "*(Skipped \(skippedUnsupportedPaths.count) non-text, CRLF, oversized, or unreadable file(s): \(listed)\(more))*"
            )
        }
        return sections.joined(separator: "\n\n")
    }

    public static func fenceLanguage(forPath path: String) -> String {
        let base = (path as NSString).lastPathComponent.lowercased()
        if base == "dockerfile" || base.hasPrefix("dockerfile.") { return "dockerfile" }
        if base == "makefile" { return "makefile" }
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return "swift"
        case "ts", "mts", "cts": return "ts"
        case "tsx": return "tsx"
        case "js", "mjs", "cjs": return "js"
        case "jsx": return "jsx"
        case "py", "pyi": return "python"
        case "rs": return "rust"
        case "go": return "go"
        case "java": return "java"
        case "kt", "kts": return "kotlin"
        case "c", "h": return "c"
        case "cc", "cpp", "cxx", "hpp", "hh", "hxx", "mm": return "cpp"
        case "sh", "bash", "zsh": return "sh"
        case "sql": return "sql"
        case "json", "jsonc": return "json"
        case "yaml", "yml": return "yaml"
        case "toml": return "toml"
        case "html", "htm": return "html"
        case "css": return "css"
        case "scss": return "scss"
        case "less": return "less"
        case "vue": return "vue"
        case "php", "phtml": return "php"
        case "md", "markdown": return "markdown"
        case "dockerfile": return "dockerfile"
        default: return ext
        }
    }
}
